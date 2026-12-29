#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PDFKit
import SwiftUI
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// Una página por cada contenido.
private func textPDF(_ pages: [String], extra: String = "") -> Data {
    let first = 4, kids = pages.indices.map { "\(first + 2 * $0) 0 R" }.joined(separator: " ")
    return rawPDF(["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[\(kids)]/Count \(pages.count)/MediaBox[0 0 300 400]/Resources 3 0 R>>", "<<\(helvetica)>>"]
        + pages.enumerated().flatMap { ["<</Type/Page/Parent 2 0 R/Contents \(first + 1 + 2 * $0) 0 R\(extra)>>", rawStream($1)] })
}
private func line(_ text: String, x: Int = 20, y: Int = 300) -> String { "BT /F 20 Tf \(x) \(y) Td (\(text)) Tj ET\n" }

@Suite struct PageTextTests {
    private func page(_ text: String) -> PageText { PageText(text.unicodeScalars.enumerated().map { ($1, Int32($0)) }) }

    @Test func ignoresCaseAccentsAndSpacing() {
        let text = page("Los  NÚMEROS\r\nracionales y el ﬁnal. Año")
        for query in ["números", "numeros racionales", "  Números  ", "FINAL", "año", "final."] { #expect(text.matches(of: query).count == 1, "\(query)") }
        for query in ["", "   ", "números enteros", "finales"] { #expect(text.matches(of: query).isEmpty, "\(query)") }
        #expect(text.matches(of: "numeros") == [5..<12])
        #expect(text.matches(of: "final") == [30..<34]) // la ligadura es un solo carácter
        // Un acento suelto detrás de su letra.
        #expect(page("cafe\u{301} solo").matches(of: "café solo").count == 1)
        #expect(page("aaaa").matches(of: "aa") == [0..<2, 2..<4])
    }
}

@Suite struct SearchEngineTests {
    @Test(arguments: [0, 90, 180, 270]) func boxesCoverTheWord(rotate: Int) async throws {
        let engine = try await PDFEngine(data: textPDF([line("antes ") + line("palabra", x: 150)], extra: "/Rotate \(rotate)"))
        let found = try await engine.text(page: 0).matches(of: "PALABRA")
        let boxes = try await engine.boxes(of: found, page: 0)
        let box = try #require(boxes.first?.first), elements = try await engine.elements(page: 0)
        let word = try #require(elements.items.first { $0.kind == .text("palabra") }).bounds
        #expect(boxes.count == 1 && boxes[0].count == 1)
        #expect(abs(box.minX - word.minX) < 3 && abs(box.maxX - word.maxX) < 3 && abs(box.minY - word.minY) < 3 && abs(box.maxY - word.maxY) < 3, "\(box) \(word)")
    }

    @Test func acrossLinesAndOffThePage() async throws {
        let engine = try await PDFEngine(data: textPDF([
            line("una frase") + line("partida", y: 270) + line("oculta", x: 900) + line("compu-", y: 200) + line("tadora", y: 176),
        ]))
        let text = try await engine.text(page: 0)
        let boxes = try await engine.boxes(of: text.matches(of: "frase partida"), page: 0)
        #expect(boxes.map(\.count) == [2]) // un recuadro por línea
        #expect(text.matches(of: "oculta").isEmpty)
        #expect(text.matches(of: "computadora").count == 1)
    }
}

@MainActor @Suite struct SearchModelTests {
    private func opened(_ pages: [String]) async throws -> EditorModel {
        let model = EditorModel(fonts: testFonts)
        await model.open(try tempFile(textPDF(pages), "libro.pdf"))
        return model
    }
    private func search(_ model: EditorModel, _ query: String? = nil) async throws {
        if let query { model.search.query = query }
        for _ in 0..<1500 where model.search.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.search.isRunning)
    }

    @Test func findsMovesAndWraps() async throws {
        let model = try await opened([line("gato"), line("perro"), line("gato") + line("gato", y: 100), line("nada")])
        model.goToPage(1)
        await model.startSearch()
        try await search(model, "gato")
        // Empieza por la página que se está viendo.
        #expect(model.search.status == "2 de 3" && model.currentPage == 2)
        model.search.step(1); #expect(model.search.status == "3 de 3" && model.currentPage == 2)
        model.search.step(1); #expect(model.search.status == "1 de 3" && model.currentPage == 0)
        model.search.step(-1); #expect(model.search.status == "3 de 3")
        // Si el usuario pasa a otra página, se sigue desde ella.
        model.goToPage(1); model.search.step(-1); #expect(model.search.status == "1 de 3" && model.currentPage == 0)
        model.goToPage(1); model.search.step(1); #expect(model.search.status == "2 de 3")
        try await search(model, "zorro")
        #expect(model.search.status == "Sin resultados")
        #expect(!model.hasUnsavedChanges)
        model.search.close()
        #expect(model.search.matches(on: 0).isEmpty && model.search.status == nil)
    }

    @Test func followsTheChanges() async throws {
        let model = try await opened([line("gato"), line("gato"), line("gato")])
        await model.startSearch()
        try await search(model, "gato")
        model.search.step(1)
        #expect(model.search.status == "2 de 3")
        // El resultado actual acompaña a su página.
        model.movePage(from: 1, to: 2)
        try await search(model)
        #expect(model.search.status == "3 de 3")
        model.deletePage(at: 2)
        try await search(model)
        #expect(model.search.results.count == 2 && model.search.current == nil)
        // Lo editado deja de encontrarse y aparece lo nuevo.
        model.goToPage(0)
        let found = try await model.document?.elements(0).items.first
        model.select(try #require(found))
        await model.replaceText(try #require(model.selection), with: "raton")
        try await search(model)
        #expect(model.search.results.count == 1)
        try await search(model, "raton")
        #expect(model.search.status == "1 de 1")
        model.undo()
        try await search(model)
        #expect(model.search.status == "Sin resultados")
        // Otro archivo: se busca lo mismo en él, desde el principio.
        await model.open(try tempFile(textPDF([line("raton"), line("raton")]), "otro.pdf"))
        try await search(model)
        #expect(model.search.status == "1 de 2" && model.currentPage == 0)
        model.close()
        #expect(!model.search.isVisible && model.search.results.isEmpty)
    }

    @Test func saysWhenThereIsNoText() async throws {
        let model = try await opened(["0 0 100 100 re f"])
        await model.startSearch()
        try await search(model, "hola")
        #expect(model.search.status == "Este PDF no tiene texto que buscar")
    }

    #if os(macOS)
    /// La vista resalta los resultados y se desplaza hasta el actual.
    @Test func theViewShowsTheMatch() async throws {
        let model = try await opened([line("gato") + line("gato", y: 20), line("gato", y: 10)])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        func canvas(_ view: NSView?) -> PageView? { (view as? PageView) ?? view?.subviews.lazy.compactMap(canvas).first }
        func shows(_ count: Int) async throws -> Bool {
            for _ in 0..<750 {
                window.contentView?.layoutSubtreeIfNeeded()
                if let view = canvas(window.contentView), let box = view.currentMatchBox, view.matchBoxes.count == count, view.visibleRect.contains(box) { return true }
                try await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
        model.setScale(4)
        await model.startSearch()
        try await search(model, "gato")
        #expect(try await shows(2))
        model.search.step(1)
        #expect(try await shows(2))
        model.search.step(1)
        #expect(try await shows(1) && model.currentPage == 1)
        model.search.close()
        for _ in 0..<50 where canvas(window.contentView)?.matchBoxes.isEmpty == false { try await Task.sleep(for: .milliseconds(20)) }
        #expect(canvas(window.contentView)?.matchBoxes.isEmpty == true)
    }
    #endif
}

/// Con PDF reales: compara las páginas encontradas con las de PDFKit.
@Suite struct SearchSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let clock = ContinuousClock(), data = try Data(contentsOf: file), engine = try await PDFEngine(data: data)
        var texts: [PageText] = []
        let reading = try await clock.measure { for page in engine.pageSizes.indices { texts.append(try await engine.text(page: page)) } }
        let kit = try #require(PDFDocument(data: data))
        var report: [String] = [], unboxed = 0, missed = 0, total = 0, searching = Duration.zero
        for query in ["números", "ecuación", "triángulo", "ejercicios"] {
            var mine: [Int: Int] = [:]
            searching = max(searching, clock.measure { for (page, text) in texts.enumerated() { mine[page] = text.matches(of: query).count } })
            var theirs: [Int: Int] = [:]
            for found in kit.findString(query, withOptions: [.caseInsensitive, .diacriticInsensitive]) {
                if let page = found.pages.first { theirs[kit.index(for: page), default: 0] += 1 }
            }
            let less = texts.indices.filter { mine[$0, default: 0] < theirs[$0, default: 0] }, more = texts.indices.filter { mine[$0, default: 0] > theirs[$0, default: 0] }
            let count = theirs.values.reduce(0, +)
            total += count
            missed += less.reduce(0) { $0 + theirs[$1, default: 0] - mine[$1, default: 0] }
            report.append("\(query) \(mine.values.reduce(0, +))/\(count) menos \(less.prefix(6)) más \(more.prefix(6))")
            for page in texts.indices.filter({ mine[$0, default: 0] > 0 }).prefix(20) {
                unboxed += try await engine.boxes(of: texts[page].matches(of: query), page: page).count { $0.isEmpty }
            }
        }
        print("MUESTRA BUSCAR \(file.lastPathComponent): leer \(texts.count) págs \(reading), buscar ≤ \(searching), sin recuadro \(unboxed) | \(report.joined(separator: " | "))")
        #expect(unboxed == 0 && missed * 50 <= total)
    }
}
