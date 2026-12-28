import CoreGraphics
import Foundation
import PDFEngine
import Testing
@testable import PDFSimple

/// Página de 200×100 con un cuadrado rojo arriba a la izquierda.
func makePDF(pages: Int = 1, password: String? = nil) -> Data {
    let out = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 200, height: 100)
    let info = password.map { [kCGPDFContextUserPassword: $0, kCGPDFContextOwnerPassword: $0] as CFDictionary }
    let context = CGContext(consumer: CGDataConsumer(data: out)!, mediaBox: &box, info)!
    for _ in 0..<pages {
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 80, width: 20, height: 20))
        context.endPDFPage()
    }
    context.closePDF()
    return out as Data
}

func rotatedPDF() -> Data {
    Data("""
    %PDF-1.4
    1 0 obj <</Type/Catalog/Pages 2 0 R>> endobj
    2 0 obj <</Type/Pages/Kids[3 0 R]/Count 1>> endobj
    3 0 obj <</Type/Page/Parent 2 0 R/MediaBox[0 0 200 100]/Rotate 90>> endobj
    trailer <</Root 1 0 R/Size 4>>
    """.utf8)
}

/// Rojo, verde y azul del píxel (x, y), contando desde arriba a la izquierda.
func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &out, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return Array(out.prefix(3))
}

func tempFile(_ data: Data, _ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    try data.write(to: url)
    return url
}

@Suite struct EngineTests {
    @Test func opensAndRenders() async throws {
        let engine = try await PDFEngine(data: makePDF(pages: 3))
        #expect(engine.pageSizes == Array(repeating: CGSize(width: 200, height: 100), count: 3))
        let image = try await engine.render(page: 2, scale: 2).image
        #expect(image.width == 400 && image.height == 200)
        #expect(pixel(image, 10, 10) == [255, 0, 0])
        #expect(pixel(image, 10, 190) == [255, 255, 255])
    }

    @Test func rotatedPageSwapsItsSize() async throws {
        #expect(try await PDFEngine(data: rotatedPDF()).pageSizes == [CGSize(width: 100, height: 200)])
    }

    @Test func passwords() async throws {
        let data = makePDF(password: "clave")
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: data) }
        await #expect(throws: PDFError.wrongPassword) { try await PDFEngine(data: data, password: "otra") }
        #expect(try await PDFEngine(data: data, password: "clave").pageSizes.count == 1)
    }

    @Test func damagedFiles() async throws {
        for data in [Data(), Data("no soy un PDF".utf8), makePDF().prefix(200)] {
            await #expect(throws: PDFError.damaged) { try await PDFEngine(data: data) }
        }
    }

    @Test func hugeZoomIsCapped() async throws {
        let image = try await PDFEngine(data: makePDF()).render(page: 0, scale: 1000).image
        #expect(image.width * image.height < 41_000_000)
    }

    @Test func cancelledRenderDoesNothing() async throws {
        let engine = try await PDFEngine(data: makePDF())
        let task = Task { try await Task.sleep(for: .seconds(60)); _ = try await engine.render(page: 0, scale: 1) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        await #expect(throws: PDFError.page(9)) { try await engine.render(page: 9, scale: 1) }
    }
}

@MainActor @Suite struct ModelTests {
    @Test func opensAndNavigates() async throws {
        let model = EditorModel(), url = try tempFile(makePDF(pages: 3), "a.pdf")
        await model.open(url)
        #expect(model.document?.name == "a.pdf" && model.pageCount == 3 && !model.isLoading)
        #expect(!model.canGoBack && model.canGoForward)
        model.goToPage(99)
        #expect(model.currentPage == 2 && !model.canGoForward)
        #expect(await model.document?.thumbnail(1, pixelWidth: 100)?.width == 100)
        #expect(model.document?.cachedThumbnail(1) != nil)
    }

    @Test func damagedFileKeepsCurrentDocument() async throws {
        let model = EditorModel()
        await model.open(try tempFile(makePDF(), "bueno.pdf"))
        await model.open(try tempFile(Data("basura".utf8), "malo.pdf"))
        #expect(model.document?.name == "bueno.pdf")
        #expect(model.errorMessage == "«malo.pdf» no es un PDF o está dañado.")
        await model.open(URL(fileURLWithPath: "/no/existe.pdf"))
        #expect(model.errorMessage?.hasPrefix("No se puede leer") == true)
    }

    @Test func asksForPassword() async throws {
        let model = EditorModel()
        await model.open(try tempFile(makePDF(password: "clave"), "secreto.pdf"))
        #expect(model.passwordRequest?.wasWrong == false && model.document == nil)
        let request = try #require(model.passwordRequest)
        model.passwordRequest = nil  // Lo que hace el diálogo al cerrarse.
        await model.submitPassword("mal", for: request)
        #expect(model.passwordRequest?.wasWrong == true)
        await model.submitPassword("clave", for: request)
        #expect(model.passwordRequest == nil && model.document?.name == "secreto.pdf")
    }

    @Test func zoomStaysInRange() {
        let model = EditorModel()
        model.visibleScale = 7.9
        model.zoomIn()
        #expect(model.zoom == .scale(8))
        model.setScale(0.1)
        model.zoomOut()
        #expect(model.zoom == .scale(0.1))
    }

    @Test func quickZoomStepsAddUp() {
        let model = EditorModel()
        model.visibleScale = 1
        model.zoomIn()
        model.zoomIn()
        #expect(model.zoom == .scale(1.5625))
    }
}
