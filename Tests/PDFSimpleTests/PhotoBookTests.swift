import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import PDFEngine
@testable import PDFSimple

private var place: [CFString: Any] { [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 41.5, kCGImagePropertyGPSLatitudeRef: "N"] as [CFString: Any],
                                      kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secreto"] as [CFString: Any]] }

private func book(_ photos: [Data], _ paper: PhotoPaper = .a4) async throws -> PDFEngine {
    let book = try PhotoBook(paper: paper)
    for photo in photos { try await book.add(photo) }
    return try await book.finish()
}

/// Color de un punto, de 0 a 1 desde arriba a la izquierda: true si el canal está encendido.
private func color(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) throws -> [Bool] {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let dot = try #require(image.cropping(to: CGRect(x: Int(x * CGFloat(image.width)), y: Int(y * CGFloat(image.height)), width: 1, height: 1)))
    context.draw(dot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    return (0..<3).map { bytes[$0] > 128 }
}
private let corners: [(CGFloat, CGFloat)] = [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)]

/// La foto como la enseña el sistema, con su orientación.
private func upright(_ file: Data) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithData(file as CFData, nil))
    // Sin leer antes las propiedades, ImageIO no aplica la orientación de un PNG.
    _ = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
    return try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 200,
    ] as CFDictionary))
}

@Suite struct PhotoBookTests {
    /// Cada foto sale derecha, entera, centrada y sin deformar, en un papel con su misma orientación.
    @Test(arguments: 1...8, PhotoPaper.allCases) func photosFillTheirPage(orientation: Int, paper: PhotoPaper) async throws {
        let file = picture(.jpeg, orientation: orientation, size: (160, 80)), engine = try await book([file], paper), right = try upright(file)
        let page = engine.pageSizes[0], isWide = right.width > right.height
        #expect((page.width > page.height) == isWide)
        let sides = [page.width, page.height].sorted()
        switch paper {
        case .a4: #expect(abs(sides[0] - 595.276) < 0.01 && abs(sides[1] - 841.89) < 0.01)
        case .letter: #expect(sides == [612, 792])
        case .photo: #expect(sides == [80, 160])
        }
        let box = try #require(try await engine.elements(page: 0).items.first { $0.kind == .image }).bounds
        #expect(abs(box.width / box.height - (isWide ? 2 : 0.5)) < 0.01 && abs(box.midX - page.width / 2) < 0.1 && abs(box.midY - page.height / 2) < 0.1)
        #expect(abs(max(box.width / page.width, box.height / page.height) - 1) < 0.001)
        // PDFKit, como verificador independiente, ve los mismos colores que en la foto.
        let copy = try #require(PDFDocument(data: try await engine.export(pages: [0])))
        let shown = try #require(copy.page(at: 0)?.thumbnail(of: CGSize(width: 800, height: 800), for: .mediaBox).pixels)
        for (x, y) in corners {
            let seen = try color(shown, (box.minX + x * box.width) / page.width, (box.minY + y * box.height) / page.height)
            #expect(try seen == color(right, x, y), "\(x) \(y)")
        }
    }

    /// Un JPEG entra byte a byte, sin su lugar ni sus comentarios. Los demás formatos se convierten, también sin ellos.
    @Test(arguments: [UTType.jpeg, .png, .heic, .tiff]) func keepsQualityAndDropsTheLocation(type: UTType) async throws {
        let file = picture(type, orientation: 6, size: (160, 80), extra: place)
        let properties = CGImageSourceCopyPropertiesAtIndex(try #require(CGImageSourceCreateWithData(file as CFData, nil)), 0, nil) as? [CFString: Any]
        #expect(properties?[kCGImagePropertyGPSDictionary] != nil, "la foto de prueba no lleva lugar")
        let engine = try await book([file]), data = try await engine.export(pages: [0])
        for secret in ["Exif", "GPS", "secreto"] { #expect(data.range(of: Data(secret.utf8)) == nil, "\(secret)") }
        if type == .jpeg { #expect(data.range(of: try #require(NewImage.withoutMetadata(file))) != nil) }
        let shown = try await engine.render(page: 0, scale: 1).image
        // Con la foto derecha: azul, rojo, amarillo y verde. La miniatura del sistema no sirve de modelo: la de HEIC sale mal en el simulador.
        let right = [[false, false, true], [true, false, false], [true, true, false], [false, true, false]]
        let box = try #require(try await engine.elements(page: 0).items.first).bounds, page = engine.pageSizes[0]
        for ((x, y), expected) in zip(corners, right) {
            #expect(try color(shown, (box.minX + x * box.width) / page.width, (box.minY + y * box.height) / page.height) == expected, "\(x) \(y)")
        }
    }

    /// Lo transparente se ve blanco, como el papel.
    @Test(arguments: [UTType.png, .tiff]) func transparencyShowsThePaper(type: UTType) async throws {
        let engine = try await book([picture(type, size: (160, 80), clear: true)], .photo), shown = try await engine.render(page: 0, scale: 2).image
        let seen = try corners.map { try color(shown, $0.0, $0.1) }
        #expect(seen.filter { $0 == [true, true, true] }.count == 2 && Set(seen).count == 3)
    }

    /// Los píxeles sueltos se comprimen.
    @Test func screenshotsAreCompressed() async throws {
        let engine = try await book([picture(.png, size: (1200, 800))])
        #expect(engine.byteCount < 1200 * 800 * 3 / 20)
    }

    @Test func extremeSizesAndBadFiles() async throws {
        let engine = try await book([picture(.png, size: (2, 2)), picture(.jpeg, size: (4000, 20)), picture(.jpeg, size: (4000, 3000))], .photo)
        for (size, expected) in zip(engine.pageSizes, [(3, 3), (842, 4.21), (842, 631.5)] as [(CGFloat, CGFloat)]) {
            #expect(abs(size.width - expected.0) < 0.01 && abs(size.height - expected.1) < 0.01)
        }
        let empty = try PhotoBook(paper: .a4)
        for bad in [Data(), Data("no".utf8), picture(.jpeg).prefix(200)] { await #expect(throws: PDFError.unreadableImage) { try await empty.add(Data(bad)) } }
        await #expect(throws: PDFError.noPages) { try await empty.finish() }
    }
}

@MainActor @Suite struct PhotoModelTests {
    private func newFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func request(_ urls: [URL]) throws -> EditorModel.PhotoRequest {
        EditorModel.PhotoRequest(photos: EditorModel.photos(from: urls), folder: try #require(urls.first).deletingLastPathComponent())
    }

    @Test func createsSavesAndReopens() async throws {
        let files = [("foto 10.jpg", picture(.jpeg, size: (80, 160))), ("foto 2.png", picture(.png, size: (160, 80))), ("foto 1.heic", picture(.heic, size: (160, 80)))]
        let urls = try files.map { try tempFile($0.1, $0.0) }, model = EditorModel(fonts: testFonts)
        await model.createPDF(from: try request(urls), paper: .a4)
        // Por orden de nombre, con los números en orden: la vertical es la última.
        #expect(model.errorMessage == nil && model.openNotice == nil && model.photoProgress == nil)
        #expect(model.document?.pageSizes.map { $0.width > $0.height } == [true, true, false])
        #expect(model.document?.name == "Fotos.pdf" && model.hasUnsavedChanges && !model.canUndo)
        #expect(model.unsavedQuestion.title.contains("«Fotos.pdf»?"))
        // Es un PDF como cualquier otro: se puede editar, y sigue siendo nuevo.
        await model.rotatePage(at: 0, clockwise: true)
        model.deletePage(at: 1)
        #expect(model.pageCount == 2 && model.document?.isNew == true)
        let folder = try newFolder()
        #expect(await model.saveCopy(in: folder))
        #expect(!model.hasUnsavedChanges && model.savedCopy?.lastPathComponent == "Fotos.pdf" && model.untouchedNote.contains("fotos"))
        #expect(PDFDocument(url: try #require(model.savedCopy))?.pageCount == 2)
        // No se pisa el anterior.
        #expect(await model.saveCopy(in: folder))
        #expect(model.savedCopy?.lastPathComponent == "Fotos 2.pdf")
        for (url, file) in zip(urls, files) { #expect(try Data(contentsOf: url) == file.1) }
        // Un archivo abierto después vuelve a ser un original con su copia.
        await model.open(try tempFile(makePDF(pages: 1), "otro.pdf"))
        #expect(model.document?.isNew == false && !model.hasUnsavedChanges)
        #expect(await model.saveCopy(in: folder))
        #expect(model.savedCopy?.lastPathComponent == "otro - editado.pdf")
    }

    @Test func tellsWhichPhotosAreMissing() async throws {
        let good = try tempFile(picture(.jpeg), "a.jpg"), bad = try tempFile(Data("no".utf8), "b.jpg"), gone = URL(fileURLWithPath: "/no/existe/c.jpg")
        let model = EditorModel(fonts: testFonts)
        await model.createPDF(from: try request([good, bad, gone]), paper: .photo)
        #expect(model.pageCount == 1 && model.openNotice?.message.hasSuffix("b.jpg, c.jpg") == true)
        // Si no se puede leer ninguna, se queda lo que había.
        let before = model.document?.fileID
        await model.createPDF(from: try request([bad, gone]), paper: .photo)
        #expect(model.errorMessage != nil && model.document?.fileID == before && model.photoProgress == nil)
    }

    @Test func cancellingKeepsTheOpenDocument() async throws {
        let model = EditorModel(fonts: testFonts), file = picture(.jpeg)
        await model.open(try tempFile(makePDF(pages: 2), "abierto.pdf"))
        let photos = (0..<50).map { _ in EditorModel.Photo { try? await Task.sleep(for: .milliseconds(20)); return file } }
        let making = Task { await model.createPDF(from: .init(photos: photos, folder: .temporaryDirectory), paper: .a4) }
        for _ in 0..<500 where (model.photoProgress?.done ?? 0) < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect((model.photoProgress?.done ?? 0) >= 2)
        model.cancelPhotos()
        await making.value
        #expect(model.photoProgress == nil && model.document?.name == "abierto.pdf" && model.errorMessage == nil && !model.hasUnsavedChanges)
    }
}
