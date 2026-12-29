#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PDFEngine
import PDFKit
import SwiftUI
import Testing
@testable import PDFSimple

private func words(_ pdf: PDFDocument) -> [String] {
    (0..<pdf.pageCount).map { pdf.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
}

/// Páginas en dos niveles: el tamaño, el giro y los recursos se heredan y son distintos en cada rama.
private func nestedPDF() -> Data {
    rawPDF([
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 4/Resources 13 0 R/MediaBox[0 0 200 100]>>",
        "<</Type/Pages/Parent 2 0 R/Kids[5 0 R 6 0 R]/Count 2/Rotate 90>>",
        "<</Type/Pages/Parent 2 0 R/Kids[7 0 R 8 0 R]/Count 2/MediaBox[0 0 300 150]>>",
        "<</Type/Page/Parent 3 0 R/Contents 9 0 R>>", "<</Type/Page/Parent 3 0 R/Contents 10 0 R/Rotate 0>>",
        "<</Type/Page/Parent 4 0 R/Contents 11 0 R>>", "<</Type/Page/Parent 4 0 R/Contents 12 0 R>>",
        rawStream("BT /F 20 Tf 10 40 Td (uno) Tj ET"), rawStream("BT /F 20 Tf 10 40 Td (dos) Tj ET"),
        rawStream("BT /F 20 Tf 10 40 Td (tres) Tj ET"), rawStream("BT /F 20 Tf 10 40 Td (cuatro) Tj ET"),
        "<</Font<</F<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>>>>>",
    ])
}

@Suite struct PageOrganizingTests {
    @Test func reorderedCopyKeepsWhatPagesInherit() async throws {
        let engine = try await PDFEngine(data: nestedPDF()), order = [3, 0, 2, 1]
        let out = try await engine.export(pages: order)
        let pdf = try #require(PDFDocument(data: out))
        #expect(words(pdf) == ["cuatro", "uno", "tres", "dos"])
        let copy = try await PDFEngine(data: out)
        for (position, page) in order.enumerated() {
            #expect(try await same(engine, page, copy, position), "página \(page)")
        }
    }

    @Test func linksAndLabelsFollowTheirPage() async throws {
        let out = try await PDFEngine(data: trickyPDF()).export(pages: [2, 0, 1]), pdf = try #require(PDFDocument(data: out))
        #expect(pdf.pageCount == 3 && pdf.outlineRoot?.numberOfChildren == 2)
        #expect(pdf.outlineRoot?.child(at: 0)?.destination?.page === pdf.page(at: 2))
        #expect(pdf.outlineRoot?.child(at: 1)?.destination?.page === pdf.page(at: 0))
        #expect((0..<3).map { pdf.page(at: $0)?.label } == ["1", "i", "ii"])
    }

    @Test func deletingAndReorderingLeavesNothingBehind() async throws {
        let out = try await PDFEngine(data: trickyPDF()).export(pages: [2, 0])
        #expect(!everything(in: out).contains("SECRETO"))
        #expect(PDFDocument(data: out).map(words)?.map { String($0.prefix(7)) } == ["tercera", "primera"])
    }

    /// La página 0 hereda un giro de 90; la 1 lo anula; la 2 no tiene.
    @Test(arguments: [0, 1, 2], [true, false]) func rotatesOnlyThatPage(page: Int, clockwise: Bool) async throws {
        let before = try await PDFEngine(data: nestedPDF()), after = try await before.rotating(pages: [page], clockwise: clockwise)
        let out = try await after.export(pages: Array(0..<4)), pdf = try #require(PDFDocument(data: out))
        let start = page == 0 ? 90 : 0
        #expect(pdf.page(at: page)?.rotation == (start + (clockwise ? 90 : 270)) % 360)
        #expect(words(pdf) == ["uno", "dos", "tres", "cuatro"])
        for other in 0..<4 where other != page { #expect(try await same(before, other, after, other)) }
        // El dibujo es el mismo, girado: cada píxel está donde debe.
        let a = try await before.render(page: page, scale: 1).image, b = try await after.render(page: page, scale: 1).image
        #expect(a.width == b.height && a.height == b.width)
        let old = grays(a), new = grays(b)
        var wrong = 0
        for y in 0..<a.height { for x in 0..<a.width {
            let (nx, ny) = clockwise ? (a.height - 1 - y, x) : (y, a.width - 1 - x)
            if (old[y * a.width + x] < 128) != (new[ny * b.width + nx] < 128) { wrong += 1 }
        } }
        let ink = old.count { $0 < 128 }
        #expect(ink > 50 && wrong < ink, "tinta \(ink), distintos \(wrong)")
    }

    @Test func fourTurnsComeBack() async throws {
        let start = try await PDFEngine(data: nestedPDF())
        var engine = start
        for _ in 0..<4 { engine = try await engine.rotating(pages: [0], clockwise: true) }
        #expect(try await same(start, 0, engine, 0))
    }

    @Test func protectedFileKeepsItsPassword() async throws {
        let engine = try await PDFEngine(data: makePDF(pages: 3, password: "clave"), password: "clave")
        let out = try await engine.rotating(pages: [1], clockwise: true).export(pages: [1, 0, 2])
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: out) }
        let sizes = try await PDFEngine(data: out, password: "clave").pageSizes
        #expect(sizes[0] == CGSize(width: sizes[1].height, height: sizes[1].width))
    }
}

func same(_ a: PDFEngine, _ page: Int, _ b: PDFEngine, _ other: Int) async throws -> Bool {
    let one = try await a.render(page: page, scale: 1).image, two = try await b.render(page: other, scale: 1).image
    guard let data = one.dataProvider?.data as Data? else { return false }
    return one.width == two.width && one.height == two.height && data == two.dataProvider?.data as Data?
}
private func grays(_ image: CGImage) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: image.width * image.height)
    out.withUnsafeMutableBytes {
        CGContext(data: $0.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?
            .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return out
}

@MainActor @Suite struct PageOrganizingModelTests {
    private func opened(_ data: Data) async throws -> EditorModel {
        let model = EditorModel(fonts: testFonts)
        await model.open(try tempFile(data, "libro.pdf"))
        return model
    }

    @Test func movesUndoesAndRedoes() async throws {
        let model = try await opened(makePDF(pages: 5))
        #expect(!model.canMovePage(from: 0, by: -1) && !model.canMovePage(from: 4, by: 1))
        model.movePage(from: 0, to: 3)
        #expect(model.pages == [1, 2, 3, 0, 4] && model.currentPage == 3 && model.hasUnsavedChanges)
        // Deshacer y rehacer enseñan la página que se movió.
        model.undo()
        #expect(model.pages == [0, 1, 2, 3, 4] && model.currentPage == 0 && !model.hasUnsavedChanges)
        model.redo()
        #expect(model.pages == [1, 2, 3, 0, 4] && model.currentPage == 3)
        model.movePage(from: 3, to: 2)
        #expect(model.pages == [1, 2, 0, 3, 4] && model.currentPage == 2)
        model.undo()
        #expect(model.currentPage == 3)
        for (from, to) in [(0, 5), (-1, 0), (2, 2)] { model.movePage(from: from, to: to) }
        #expect(model.pages == [1, 2, 3, 0, 4])
        // Borrar desde una miniatura que no es la actual.
        model.deletePage(at: 0)
        #expect(model.pages == [2, 3, 0, 4])
    }

    @Test func movesRotatesDeletesAndSaves() async throws {
        let model = try await opened(nestedPDF()), url = try #require(model.document?.url), original = try Data(contentsOf: url)
        model.movePage(from: 3, to: 0)
        await model.rotatePage(at: 0, clockwise: true)
        #expect(model.errorMessage == nil && model.pages == [3, 0, 1, 2] && model.currentPage == 0)
        model.deletePage(at: 1)
        #expect(await model.saveCopy(in: url.deletingLastPathComponent()))
        let saved = try #require(model.savedCopy)
        let copy = try #require(PDFDocument(url: saved))
        #expect(words(copy) == ["cuatro", "dos", "tres"] && copy.page(at: 0)?.rotation == 90)
        for _ in 0..<3 { model.undo() }
        #expect(model.pages == [0, 1, 2, 3] && !model.canUndo && model.document?.pageSizes[3] == CGSize(width: 300, height: 150))
        #expect(try Data(contentsOf: url) == original)
    }

    /// Lo que se estaba escribiendo se aplica antes de girar.
    @Test func rotatingKeepsTheTextBeingWritten() async throws {
        final class Field: TextEditorSession {
            let result: TextEntry
            init(_ result: TextEntry) { self.result = result }
            func end() -> TextEntry { result }
        }
        let model = try await opened(nestedPDF())
        model.goToPage(3)
        let found = try await model.document?.elements(3).items.first, line = try #require(found)
        model.select(line)
        let selected = try #require(model.selection), field = Field(.replace(selected, with: "cuarto"))
        model.beginTextEditing(field)
        await model.rotatePage(at: 3, clockwise: false)
        #expect(model.errorMessage == nil, "\(model.errorMessage ?? "")")
        withExtendedLifetime(field) {} // el modelo no lo retiene
        let document = try #require(model.document), data = try await document.engine.export(pages: [0, 1, 2, 3])
        let page = try #require(PDFDocument(data: data)?.page(at: 3))
        #expect(page.string?.contains("cuarto") == true && page.rotation == 270)
    }

    #if os(macOS)
    /// La página girada cambia de forma también en pantalla, y se puede seguir editando.
    @Test func theViewFollowsTheRotation() async throws {
        let model = try await opened(nestedPDF())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        func canvas(_ view: NSView?) -> PageView? { (view as? PageView) ?? view?.subviews.lazy.compactMap(canvas).first }
        func waitForSize(_ size: CGSize) async throws -> PageView? {
            for _ in 0..<100 {
                window.contentView?.layoutSubtreeIfNeeded()
                if let view = canvas(window.contentView), view.frame.size == size, view.isSharp, view.elements != nil { return view }
                try await Task.sleep(for: .milliseconds(20))
            }
            return nil
        }
        model.goToPage(2)
        #expect(try await waitForSize(CGSize(width: 300, height: 150)) != nil)
        await model.rotatePage(at: 2, clockwise: true)
        let turned = try await waitForSize(CGSize(width: 150, height: 300))
        let line = try #require(turned?.elements?.items.first)
        #expect(line.bounds.height > line.bounds.width)
        model.select(line)
        await model.deleteSelection()
        #expect(model.errorMessage == nil && model.document?.pageSizes[2] == CGSize(width: 150, height: 300))
    }
    #endif
}

/// Con PDF reales: invierte el libro y gira varias páginas.
@Suite struct PageOrganizingSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let clock = ContinuousClock(), engine = try await PDFEngine(data: try Data(contentsOf: file))
        let count = engine.pageSizes.count, order = Array((0..<count).reversed()), step = max(1, count / 20)
        var out = Data()
        let time = try await clock.measure { out = try await engine.export(pages: order) }
        let copy = try await PDFEngine(data: out)
        var different: [Int] = []
        for position in stride(from: 0, to: count, by: step) where try await !same(engine, order[position], copy, position) { different.append(position) }
        var slowest = Duration.zero, broken: [Int] = []
        for page in stride(from: 0, to: count, by: max(1, count / 5)) {
            var turned = engine
            slowest = max(slowest, try await clock.measure { turned = try await engine.rotating(pages: [page], clockwise: true) })
            let back = try await turned.rotating(pages: [page], clockwise: false)
            if try await !same(engine, page, back, page) { broken.append(page) }
            let next = (page + 1) % count
            if next != page, try await !same(engine, next, turned, next) { broken.append(next) }
        }
        print("MUESTRA \(file.lastPathComponent): invertir \(count) págs en \(time), distintas \(different); girar ≤ \(slowest), mal \(broken)")
        #expect(different.isEmpty && broken.isEmpty)
    }
}
