import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import PDFEngine
@testable import PDFSimple

/// Una página de 300 × 200 con una imagen de 2 × 2 (rojo y verde arriba, azul y negro abajo).
func imagePDF(_ content: String, rotate: Int = 0) -> Data {
    let pixels = "ff0000 00ff00 0000ff 000000>"
    return rawPDF([
        "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 7 0 R]/Count 2/MediaBox[0 0 300 200]/Resources 6 0 R>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)>>", rawStream(content),
        rawStream(pixels, "/Type/XObject/Subtype/Image/Width 2/Height 2/BitsPerComponent 8/ColorSpace/DeviceRGB/Filter/ASCIIHexDecode"),
        "<<\(helvetica)/XObject<</X 5 0 R>>/ExtGState<</Half<</ca 0.5>>>>>>",
        "<</Type/Page/Parent 2 0 R/Contents 8 0 R>>", rawStream("q 40 0 0 40 10 10 cm /X Do Q"),
    ])
}

/// Imagen de cuatro cuadrantes de colores, con transparencia opcional a la derecha.
func picture(_ type: UTType, orientation: Int = 1, size: (Int, Int) = (80, 40), clear: Bool = false, extra: [CFString: Any] = [:]) -> Data {
    let (w, h) = size
    let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let colors: [(CGFloat, CGFloat, CGFloat)] = [(0, 0, 1), (1, 1, 0), (1, 0, 0), (0, 1, 0)]
    for (i, c) in colors.enumerated() where !clear || i % 2 == 0 {
        context.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
        context.fill(CGRect(x: i % 2 * w / 2, y: i / 2 * h / 2, width: w / 2, height: h / 2))
    }
    let out = NSMutableData(), target = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
    let image = type == .jpeg ? context.makeImage()!.copy(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)! : context.makeImage()!
    CGImageDestinationAddImage(target, image, extra.merging([kCGImagePropertyOrientation: orientation]) { $1 } as CFDictionary)
    CGImageDestinationFinalize(target)
    return out as Data
}

private func imageElement(_ engine: PDFEngine, page: Int = 0) async throws -> PageElement {
    try #require(try await engine.elements(page: page).items.first { $0.kind == .image })
}
private func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 0.3 && abs(a.minY - b.minY) < 0.3 && abs(a.maxX - b.maxX) < 0.3 && abs(a.maxY - b.maxY) < 0.3
}
/// Color del punto, sin importar si la imagen es RGBA o BGRA: se compara siempre con otra hecha igual.
private func color(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> [Int] {
    pixel(image, min(image.width - 1, Int(x * CGFloat(image.width))), min(image.height - 1, Int(y * CGFloat(image.height)))).prefix(3).map(Int.init)
}
private func differ(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).contains { abs($0 - $1) > 12 } }

/// Después de la imagen hay texto y dibujo que dependen del estado gráfico anterior.
private let tail = " 200 150 60 30 re f BT 200 20 Td (sigue) Tj ET"
let imageLayouts: [String: String] = [
    "simple": "/F 12 Tf 1 0 0 rg q 50 0 0 40 20 20 cm /X Do Q" + tail,
    "sin q": "/F 12 Tf 0 0.5 0 rg q 50 0 0 40 20 20 cm /X Do Q" + tail,
    "marco": "/F 12 Tf 1 0 0 rg q 20 20 50 40 re W n q 80 0 0 60 10 10 cm /X Do Q 0 0 1 rg 25 25 5 5 re f Q" + tail,
    "marcos anidados y escala": ".5 0 0 .5 0 0 cm /F 24 Tf 1 0 0 rg q 0 0 400 400 re W n q 40 40 100 80 re W* n 0 0 1 rg q 2 0 0 2 0 0 cm 80 0 0 60 10 10 cm /X Do Q 50 50 10 10 re f Q Q 400 300 120 60 re f",
    "recorte de página": "0 0 300 200 re W n /F 12 Tf 1 0 0 rg q 50 0 0 40 20 20 cm /X Do Q" + tail,
    "recorte pequeño sin q": "q 0 1 0 rg 0 0 5 5 re f Q /F 12 Tf 1 0 0 rg q 20 20 50 40 re W n 80 0 0 60 10 10 cm /X Do Q" + tail,
    "girada dentro": "/F 12 Tf 1 0 0 rg q 0 50 -40 0 60 20 cm /X Do Q" + tail,
    "integrada": "/F 12 Tf 1 0 0 rg q 50 0 0 40 20 20 cm BI /W 2 /H 2 /BPC 8 /CS /G /F /AHx ID 00408020> EI Q" + tail,
]

@Suite struct ImageEditingTests {
    @Test(arguments: imageLayouts.keys.sorted(), [0, 90, 180, 270]) func movesAndResizes(name: String, rotate: Int) async throws {
        let engine = try await PDFEngine(data: imagePDF(imageLayouts[name]!, rotate: rotate)), old = try await imageElement(engine)
        let page = engine.pageSizes[0], a = try await engine.render(page: 0, scale: 2).image
        // Al centro de la página y a la mitad de tamaño; después, ampliada y deformada.
        for target in [CGRect(x: page.width / 2 - 20, y: page.height / 2 - 20, width: old.bounds.width / 2, height: old.bounds.height / 2),
                       CGRect(x: 60, y: 45, width: old.bounds.width * 1.5, height: old.bounds.height * 0.8)] {
            let moved = try await engine.moving(old, page: 0, to: target), new = try await imageElement(moved)
            #expect(isClose(new.bounds, target), "\(new.bounds) \(target)")
            let b = try await moved.render(page: 0, scale: 2).image
            #expect(pixelsChanged(a, b, outside: old.bounds.union(target), scale: 2) == 0)
            // Se ve lo mismo, en el sitio nuevo.
            for (x, y) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] as [(CGFloat, CGFloat)] {
                func at(_ box: CGRect, _ image: CGImage) -> [Int] { color(image, (box.minX + x * box.width) / page.width, (box.minY + y * box.height) / page.height) }
                #expect(!differ(at(old.bounds, a), at(target, b)), "\(at(old.bounds, a)) \(at(target, b))")
            }
            // Se puede volver a mover, y al devolverla queda igual que al principio.
            let back = try await moved.moving(new, page: 0, to: old.bounds)
            let c = try await back.render(page: 0, scale: 2).image
            #expect(pixelsChanged(a, c, outside: old.bounds, scale: 2) == 0)
            // Dentro, como mucho dos líneas de un píxel: bordes de color justo entre dos píxeles, que PDFium redondea.
            #expect(pixelsChanged(a, c, outside: .zero, scale: 2) <= 2 * Int(2 * max(old.bounds.width, old.bounds.height)))
            #expect(isClose(try await imageElement(back).bounds, old.bounds))
            #expect(PDFDocument(data: try await back.export(pages: [0]))?.string?.contains("sigue") == (name != "marcos anidados y escala"))
        }
    }

    /// La nueva se ajusta al hueco, conserva la proporción y no afecta a la otra página que usa la misma imagen.
    @Test(arguments: imageLayouts.keys.sorted(), [UTType.png, .jpeg]) func replaces(name: String, type: UTType) async throws {
        let engine = try await PDFEngine(data: imagePDF(imageLayouts[name]!)), old = try await imageElement(engine)
        let edited = try await engine.replacingImage(old, page: 0, with: NewImage(data: picture(type))), new = try await imageElement(edited)
        #expect(abs(new.bounds.width / new.bounds.height - 2) < 0.05)
        #expect(old.bounds.insetBy(dx: -0.2, dy: -0.2).contains(new.bounds) && abs(new.bounds.midX - old.bounds.midX) < 0.2)
        let a = try await engine.render(page: 0, scale: 2).image, b = try await edited.render(page: 0, scale: 2).image
        #expect(pixelsChanged(a, b, outside: old.bounds, scale: 2) == 0)
        let c = try await engine.render(page: 1, scale: 2).image, d = try await edited.render(page: 1, scale: 2).image
        #expect(pixelsChanged(c, d, outside: .zero, scale: 2) == 0)
        // Y se puede mover después.
        let target = new.bounds.offsetBy(dx: 50, dy: -30)
        #expect(isClose(try await imageElement(edited.moving(new, page: 0, to: target)).bounds, target))
    }

    /// Las fotos del móvil se ven derechas, también en páginas giradas.
    @Test(arguments: 1...8, [0, 90]) func photoOrientation(orientation: Int, rotate: Int) async throws {
        let file = picture(.jpeg, orientation: orientation), engine = try await PDFEngine(data: imagePDF(imageLayouts["simple"]!, rotate: rotate))
        let edited = try await engine.replacingImage(imageElement(engine), page: 0, with: NewImage(data: file))
        let box = try await imageElement(edited).bounds, page = engine.pageSizes[0], shown = try await edited.render(page: 0, scale: 4).image
        let right = try #require(CGImageSourceCreateThumbnailAtIndex(CGImageSourceCreateWithData(file as CFData, nil)!, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 80,
        ] as CFDictionary))
        #expect((right.width > right.height) == (box.width > box.height))
        for (x, y) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] as [(CGFloat, CGFloat)] {
            let seen = named(shown, (box.minX + x * box.width) / page.width, (box.minY + y * box.height) / page.height)
            #expect(seen == named(right, x, y), "\(x) \(y) \(seen) \(named(right, x, y))")
        }
    }

    /// Color dominante de un punto, dibujado siempre en el mismo formato.
    private func named(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> [Bool] {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let dot = image.cropping(to: CGRect(x: Int(x * CGFloat(image.width)), y: Int(y * CGFloat(image.height)), width: 1, height: 1))!
        context.draw(dot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { bytes[$0] > 128 }
    }

    @Test func transparencyIsKept() async throws {
        let engine = try await PDFEngine(data: imagePDF("0 0 1 rg 0 0 300 200 re f q 80 0 0 40 20 20 cm /X Do Q"))
        let edited = try await engine.replacingImage(imageElement(engine), page: 0, with: NewImage(data: picture(.png, clear: true)))
        let image = try await edited.render(page: 0, scale: 1).image, background = pixel(image, 280, 10)
        // La mitad derecha es transparente: se ve el fondo.
        #expect(pixel(image, 80, 150) == background && pixel(image, 80, 170) == background && pixel(image, 40, 150) != background)
        #expect(try NewImage(data: picture(.png)).alpha.isEmpty)
    }

    @Test func jpegIsEmbeddedWithoutPrivateData() async throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 40.5, kCGImagePropertyGPSLatitudeRef: "N"],
                                    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "CAMARASECRETA"]]
        let file = picture(.jpeg, extra: gps), new = try NewImage(data: file)
        #expect(file.range(of: Data("CAMARASECRETA".utf8)) != nil && new.isJPEG && !new.profile.isEmpty)
        #expect(new.data.range(of: Data("CAMARASECRETA".utf8)) == nil && new.data.range(of: Data("Exif".utf8)) == nil)
        // Con otra imagen pegada detrás, como en las fotos HDR.
        #expect(try NewImage(data: file + file).data == new.data)
        let engine = try await PDFEngine(data: imagePDF(imageLayouts["simple"]!))
        let data = try await engine.replacingImage(imageElement(engine), page: 0, with: new).export(pages: [0])
        #expect(data.range(of: new.data) != nil)
        #expect(throws: PDFError.unreadableImage) { try NewImage(data: Data("no es una imagen".utf8)) }
        #expect(throws: PDFError.unreadableImage) { try NewImage(data: picture(.tiff)) }
    }

    /// La imagen anterior y su descripción no quedan en la copia.
    @Test func oldImageIsGone() async throws {
        let engine = try await PDFEngine(data: elementsPDF())
        let data = try await engine.replacingImage(imageElement(engine), page: 0, with: NewImage(data: picture(.png))).export(pages: [0, 1])
        let text = everything(in: data)
        #expect(!text.contains("IMAGENSECRETA") && !text.contains("FOTO") && text.contains("SECRETO"))
        // Al moverla, en cambio, la descripción sigue siendo válida.
        let old = try await imageElement(engine)
        let moved = everything(in: try await engine.moving(old, page: 0, to: old.bounds.offsetBy(dx: 30, dy: 0)).export(pages: [0, 1]))
        #expect(moved.contains("IMAGENSECRETA") && moved.contains("FOTO"))
    }

    @Test func protectedFileKeepsItsPassword() async throws {
        let locked = try #require(PDFDocument(data: imagePDF(imageLayouts["marco"]!))?.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption: "clave", PDFDocumentWriteOption.ownerPasswordOption: "clave"]))
        let engine = try await PDFEngine(data: locked, password: "clave"), old = try await imageElement(engine)
        let moved = try await engine.moving(old, page: 0, to: old.bounds.offsetBy(dx: 40, dy: 0))
        let data = try await moved.export(pages: [0, 1])
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: data) }
        _ = try await PDFEngine(data: data, password: "clave")
    }

    @Test func dragging() {
        let page = CGRect(x: 0, y: 0, width: 300, height: 200)
        let element = PageElement(kind: .image, bounds: CGRect(x: 100, y: 50, width: 80, height: 40), objects: [0], isEditable: true)
        func drag(_ corner: Drag.Corner?, _ dx: CGFloat, _ dy: CGFloat, freely: Bool = false) -> CGRect {
            var drag = Drag(element: element, corner: corner, start: CGPoint(x: 110, y: 60), target: element.bounds)
            drag.update(to: CGPoint(x: 110 + dx, y: 60 + dy), page: page, freely: freely)
            return drag.target
        }
        #expect(drag(nil, 10, -5) == CGRect(x: 110, y: 45, width: 80, height: 40))
        #expect(drag(nil, 900, 900) == CGRect(x: 292, y: 192, width: 80, height: 40))
        #expect(drag(.bottomRight, 80, 40) == CGRect(x: 100, y: 50, width: 160, height: 80))
        #expect(drag(.topLeft, -80, -40) == CGRect(x: 20, y: 10, width: 160, height: 80))
        #expect(drag(.topRight, 80, 0, freely: true) == CGRect(x: 100, y: 50, width: 160, height: 40))
        let tiny = drag(.topLeft, 500, 500)
        #expect(tiny.maxX == 180 && tiny.maxY == 90 && tiny.height == 8 && tiny.width == 16)
    }
}

@MainActor @Suite struct ImageModelTests {
    @Test func movesReplacesUndoesAndSaves() async throws {
        let original = imagePDF(imageLayouts["marco"]!), model = EditorModel(), url = try tempFile(original, "doc.pdf")
        await model.open(url)
        func image() async throws -> PageElement { try await imageElement(#require(model.document).engine) }
        let old = try await image()
        model.select(old)
        #expect(model.canReplaceImage)
        let target = old.bounds.offsetBy(dx: 50, dy: -20)
        #expect(await model.moveImage(try #require(model.selection), to: target))
        // Queda seleccionada en su sitio nuevo.
        #expect(isClose(try #require(model.selection).element.bounds, target))
        #expect(await model.replaceImage(with: try tempFile(picture(.png), "nueva.png")))
        #expect(model.selection?.element.kind == .image)
        #expect(await !model.replaceImage(with: try tempFile(Data("x".utf8), "mala.png")))
        #expect(model.errorMessage?.contains("PNG o JPEG") == true)
        #expect(await model.saveCopy(in: url.deletingLastPathComponent()))
        #expect(model.savedCopy.flatMap(PDFDocument.init(url:))?.pageCount == 2)
        model.undo()
        model.undo()
        #expect(try await image() == old && !model.canUndo)
        #expect(try Data(contentsOf: url) == original)
    }
}

/// Con PDF reales: mueve, reduce y reemplaza imágenes sin alterar nada fuera de los recuadros viejo y nuevo.
@Suite struct ImageSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let engine = try await PDFEngine(data: Data(contentsOf: file)), total = engine.pageSizes.count, clock = ContinuousClock(), start = clock.now
        let new = try NewImage(data: picture(.png))
        var moved = 0, resized = 0, replaced = 0, problems: [String] = [], slowest = Duration.zero
        for page in stride(from: 0, to: total, by: max(1, total / 60)) where moved < 12 && clock.now - start < .seconds(40) {
            let images = try await engine.elements(page: page).items.filter { $0.kind == .image && $0.isEditable && min($0.bounds.width, $0.bounds.height) > 4 }
            guard let element = images.last else { continue }
            let size = engine.pageSizes[page], box = element.bounds, before = try await engine.render(page: page, scale: 1.5).image
            let shift = CGSize(width: box.midX < size.width / 2 ? 60 : -60, height: box.midY < size.height / 2 ? 45 : -45)
            let half = CGRect(x: box.minX, y: box.minY, width: box.width / 2, height: box.height / 2)
            for step in 0..<3 {
                let target = step == 0 ? box.offsetBy(dx: shift.width, dy: shift.height) : step == 1 ? half : box
                do {
                    var edited: PDFEngine!
                    slowest = max(slowest, try await clock.measure {
                        edited = step == 2 ? try await engine.replacingImage(element, page: page, with: new) : try await engine.moving(element, page: page, to: target)
                    })
                    let after = try await edited.render(page: page, scale: 1.5).image
                    let changed = pixelsChanged(before, after, outside: box.union(target), scale: 1.5)
                    if changed != 0 { problems.append("p\(page) \(element.id) paso \(step): \(changed) píxeles fuera") }
                    if step == 0 { moved += 1 } else if step == 1 { resized += 1 } else { replaced += 1 }
                } catch { problems.append("p\(page) \(element.id) paso \(step) \(box): \(error)") }
            }
        }
        print("MUESTRA IMÁGENES \(file.lastPathComponent): movidas \(moved), reducidas \(resized), reemplazadas \(replaced), máx \(slowest), problemas \(problems.count) \(problems.prefix(8))")
        #expect(problems.isEmpty)
    }
}
