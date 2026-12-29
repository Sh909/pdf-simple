#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PDFKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import PDFEngine
@testable import PDFSimple

/// Una página cuyo contenido deja el estado gráfico «sucio» de distintas formas.
private func messyPDF(_ content: String, rotate: Int = 0) -> Data {
    rawPDF([
        "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 6 0 R]/Count 2/MediaBox[20 10 320 210]/Resources 5 0 R/Rotate \(rotate)>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R>>", rawStream(content), "<<\(helvetica)>>",
        "<</Type/Page/Parent 2 0 R/Contents 7 0 R>>", rawStream("BT /F 12 Tf 40 40 Td (segunda) Tj ET"),
    ])
}
private let contents = [
    "limpio": "q 1 0 0 rg 40 40 30 30 re f Q",
    "escala, color y recorte": "2 0 0 2 30 5 cm 0 1 0 rg 5 Tc 3 Tr 10 10 40 30 re W n 0 0 1 rg 12 12 20 20 re f",
    "q sin cerrar": "q .5 0 0 .5 0 0 cm q 1 0 0 rg 90 90 60 60 re f",
    "Q de más": "1 0 0 rg 40 40 30 30 re f Q Q 100 40 30 30 re f",
    "texto sin cerrar": "/P <</MCID 0>> BDC BT 2 Tr 9 Tz /F 12 Tf 40 60 Td (hola) Tj",
    "vacío": "",
]

private func styled(_ change: (inout NewText.Style) -> Void = { _ in }) -> NewText.Style { var s = NewText.Style(); change(&s); return s }

/// Píxeles distintos fuera de la zona, y cuántos cambian dentro.
private func difference(_ a: CGImage, _ b: CGImage, area: CGRect, scale: CGFloat) -> (outside: Int, inside: Int) {
    let box = area.applying(CGAffineTransform(scaleX: scale, y: scale)), row = a.bytesPerRow
    guard a.width == b.width, a.height == b.height, let da = a.dataProvider?.data as Data?, let db = b.dataProvider?.data as Data? else { return (-1, -1) }
    return da.withUnsafeBytes { pa in db.withUnsafeBytes { pb in
        var outside = 0, inside = 0
        for y in 0..<a.height where memcmp(pa.baseAddress! + y * row, pb.baseAddress! + y * row, a.width * 4) != 0 {
            for x in 0..<a.width where (0..<3).contains(where: { pa[y * row + x * 4 + $0] != pb[y * row + x * 4 + $0] }) {
                if box.contains(CGPoint(x: x, y: y)) { inside += 1 } else { outside += 1 }
            }
        }
        return (outside, inside)
    } }
}

@Suite struct AddingTests {
    @Test(arguments: contents.keys.sorted(), [0, 90, 180, 270]) func textGoesWhereAsked(name: String, rotate: Int) async throws {
        let before = try await PDFEngine(data: messyPDF(try #require(contents[name]), rotate: rotate)), origin = CGPoint(x: 60, y: 120)
        let (after, fits) = try await before.addingText(NewText(text: "Añadido: 5 €", style: styled { $0.size = 14 }, origin: origin), page: 0, fonts: testFonts)
        #expect(fits)
        let found = try #require(try await after.elements(page: 0).lastText)
        #expect(found.kind == .text("Añadido: 5 €") && found.isEditable && abs(found.fontSize - 14) < 0.01)
        #expect(abs(found.bounds.minX - 60) < 2 && found.bounds.maxY > 119 && found.bounds.maxY < 126 && found.bounds.width > found.bounds.height)
        let a = try await before.render(page: 0, scale: 2).image, b = try await after.render(page: 0, scale: 2).image
        let changed = difference(a, b, area: found.bounds.insetBy(dx: -2, dy: -2), scale: 2)
        #expect(changed.outside == 0 && changed.inside > 200, "\(changed)")
        #expect(try await same(before, 1, after, 1))
        let pdf = try #require(PDFDocument(data: try await after.export(pages: [0, 1])))
        #expect(pdf.page(at: 0)?.string?.contains("Añadido: 5 €") == true)
    }

    @Test(arguments: contents.keys.sorted(), [0, 90, 180, 270]) func imageGoesWhereAsked(name: String, rotate: Int) async throws {
        let before = try await PDFEngine(data: messyPDF(try #require(contents[name]), rotate: rotate))
        let image = try NewImage(data: picture(.png, clear: true)), box = CGRect(x: 50, y: 60, width: 80, height: 40)
        let after = try await before.addingImage(image, page: 0, in: box)
        let found = try #require(try await after.elements(page: 0).lastImage)
        #expect(found.isEditable && abs(found.bounds.minX - 50) < 0.3 && abs(found.bounds.maxY - 100) < 0.3)
        let a = try await before.render(page: 0, scale: 1).image, b = try await after.render(page: 0, scale: 1).image
        let changed = difference(a, b, area: box.insetBy(dx: -1, dy: -1), scale: 1)
        // La mitad derecha es transparente.
        #expect(changed.outside == 0 && changed.inside > 1200 && changed.inside < 1900, "\(changed)")
        #expect(pixel(b, 60, 70).prefix(3).sorted() == [0, 0, 255])
        #expect(try await same(before, 1, after, 1))
        // Se puede mover como cualquier otra.
        let moved = try await after.moving(found, page: 0, to: CGRect(x: 100, y: 100, width: 40, height: 20))
        #expect(try await moved.elements(page: 0).lastImage.map { abs($0.bounds.minX - 100) < 0.3 } == true)
    }

    @Test func stylesAndColors() async throws {
        let engine = try await PDFEngine(data: messyPDF(""))
        for family in NewText.Family.allCases { for (bold, italic) in [(false, false), (true, false), (false, true), (true, true)] {
            let style = styled { ($0.family, $0.isBold, $0.isItalic, $0.color, $0.size) = (family, bold, italic, .red, 30) }
            // En pantalla y en el PDF se usa la misma fuente.
            #expect(NSFont(name: style.fontName, size: 12)?.fontName == style.fontName)
            let after = try await engine.addingText(NewText(text: "Hola", style: style, origin: CGPoint(x: 20, y: 100)), page: 0, fonts: testFonts).engine
            let traits = try #require(try await after.scan(page: 0).texts.last).font
            #expect(traits.name == style.fontName && traits.bold == bold && traits.italic == italic)
            let image = try await after.render(page: 0, scale: 1).image
            let data = try #require(image.dataProvider?.data as Data?)
            let red = stride(from: 0, to: data.count - 3, by: 4).count { data[$0..<$0 + 3].sorted() == [26, 26, 204] }
            #expect(red > 30, "\(style.fontName): \(red)")
        } }
    }

    @Test func staysInsideThePage() async throws {
        let engine = try await PDFEngine(data: messyPDF(""))
        func add(_ text: String, _ x: CGFloat, _ y: CGFloat) async throws -> (box: CGRect, fits: Bool) {
            let result = try await engine.addingText(NewText(text: text, style: styled(), origin: CGPoint(x: x, y: y)), page: 0, fonts: testFonts)
            return (try #require(try await result.engine.elements(page: 0).lastText).bounds, result.fits)
        }
        let corner = try await add("Cerca del borde", 290, 205)
        #expect(corner.fits && corner.box.maxX <= 300 && corner.box.maxX > 295 && corner.box.maxY <= 200)
        #expect(try await add("Arriba", 10, -5).box.minY >= 0)
        #expect(try await add(String(repeating: "Muy largo ", count: 20), 100, 50).fits == false)
    }

    @Test func impossibleTextChangesNothing() async throws {
        let engine = try await PDFEngine(data: messyPDF(""))
        await #expect(throws: PDFError.missingGlyphs) {
            try await engine.addingText(NewText(text: "Hola 😀", style: styled(), origin: .zero), page: 0, fonts: testFonts)
        }
        #expect(try await engine.addingText(NewText(text: "  \n ", style: styled(), origin: .zero), page: 0, fonts: testFonts).engine === engine)
    }

    /// Los niveles de `q` no se acumulan: algunos lectores solo admiten 28.
    @Test func addingManyThingsDoesNotNest() async throws {
        var engine = try await PDFEngine(data: messyPDF(try #require(contents["escala, color y recorte"])))
        for i in 0..<6 { engine = try await engine.addingText(NewText(text: "línea \(i)", style: styled(), origin: CGPoint(x: 100, y: 20 + 25 * CGFloat(i))), page: 0, fonts: testFonts).engine }
        let text = everything(in: try await engine.export(pages: [0, 1]))
        var depth = 0, deepest = 0
        for word in text.split(whereSeparator: \.isWhitespace) {
            if word == "q" { depth += 1; deepest = max(deepest, depth) } else if word == "Q" { depth -= 1 }
        }
        #expect(depth == 0 && deepest == 1, "\(depth) \(deepest)")
        #expect(try await engine.elements(page: 0).items.count == 6)
    }

    @Test func protectedFileKeepsItsPassword() async throws {
        let engine = try await PDFEngine(data: makePDF(password: "clave"), password: "clave")
        let text = try await engine.addingText(NewText(text: "ñ", style: styled(), origin: CGPoint(x: 50, y: 50)), page: 0, fonts: testFonts).engine
        let out = try await text.addingImage(try NewImage(data: picture(.jpeg)), page: 0, in: CGRect(x: 5, y: 5, width: 50, height: 50)).export(pages: [0])
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: out) }
        #expect(try await PDFEngine(data: out, password: "clave").elements(page: 0).lastImage != nil)
    }
}

@MainActor @Suite struct AddingModelTests {
    @Test func addsUndoesAndSaves() async throws {
        let original = elementsPDF(), model = EditorModel(fonts: testFonts), url = try tempFile(original, "doc.pdf")
        await model.open(url)
        await model.startPlacingText()
        #expect(model.isPlacingText)
        let elements = try await model.document?.elements(0)
        // Copia el tamaño de la línea más cercana, hasta que se elige otro.
        #expect(model.placeText(at: CGPoint(x: 20, y: 60), in: elements) == 0 && !model.isPlacingText && model.newTextStyle.size == 20)
        await model.addText(NewText(text: "Nota nueva", style: model.newTextStyle, origin: CGPoint(x: 100, y: 110)), page: 0)
        #expect(model.errorMessage == nil && model.selection?.element.kind == .text("Nota nueva"))
        model.chooseStyle(styled { $0.size = 9 })
        await model.startPlacingText()
        #expect(model.placeText(at: CGPoint(x: 20, y: 60), in: elements) == 0 && model.newTextStyle.size == 9)

        let photo = try tempFile(picture(.jpeg), "foto.jpg")
        #expect(await model.addImage(from: photo))
        #expect(model.selection?.element.kind == .image && model.canReplaceImage)
        #expect(await model.saveCopy(in: url.deletingLastPathComponent()))
        let saved = try #require(model.savedCopy), copy = try #require(PDFDocument(url: saved))
        #expect(copy.page(at: 0)?.string?.contains("Nota nueva") == true)
        #expect(try await PDFEngine(data: Data(contentsOf: saved)).elements(page: 0).items.count { $0.kind == .image } == 2)
        model.undo()
        model.undo()
        #expect(!model.canUndo && model.selection == nil)
        #expect(try Data(contentsOf: url) == original)
        // Un archivo que no es una imagen no cambia nada.
        #expect(await model.addImage(from: url) == false)
        #expect(model.errorMessage?.contains("PNG o JPEG") == true && !model.canUndo)
    }

    #if os(macOS)
    /// Recorrido por la vista real: colocar, escribir, cambiar la letra y terminar.
    @Test(arguments: [0, 90]) func writtenTextStaysWhereItWasSeen(rotate: Int) async throws {
        let model = EditorModel(fonts: testFonts)
        await model.open(try tempFile(messyPDF(contents["limpio"]!, rotate: rotate), "doc.pdf"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        func canvas(_ view: NSView?) -> PageView? { (view as? PageView) ?? view?.subviews.lazy.compactMap(canvas).first }
        func wait(_ ready: () -> Bool) async throws {
            for _ in 0..<150 where !ready() {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(ready())
        }
        try await wait { canvas(window.contentView)?.elements != nil }
        let page = try #require(canvas(window.contentView))
        await model.startPlacingText()
        try await wait { page.tool == .text }
        let spot = page.convert(CGPoint(x: 70, y: 90), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: spot, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        page.mouseDown(with: click)
        let editor = try #require(page.editor)
        #expect(model.isAddingText && !model.isPlacingText)
        (editor.currentEditor() as? NSTextView)?.insertText("Hágase", replacementRange: NSRange(location: NSNotFound, length: 0))
        func isWhole() -> Bool {
            let width = editor.font.map { ("Hágase" as NSString).size(withAttributes: [.font: $0]).width } ?? .infinity
            return editor.frame.width >= width + 4 && (editor.currentEditor()?.visibleRect.minX ?? 9) < 0.5
        }
        #expect(isWhole(), "\(editor.frame) \(editor.currentEditor()?.visibleRect ?? .null) \(editor.currentEditor()?.superview?.bounds ?? .null)")
        model.chooseStyle(styled { ($0.size, $0.family, $0.isBold) = (24, .times, true) })
        try await wait { editor.font?.pointSize == 24 }
        #expect(isWhole(), "\(editor.frame) visible \(editor.currentEditor()?.visibleRect ?? .null) clip \(editor.currentEditor()?.superview?.bounds ?? .null) texto \(editor.currentEditor()?.frame ?? .null)")
        let seen = CGPoint(x: editor.frame.minX + 2, y: editor.frame.minY + editor.firstBaselineOffsetFromTop)
        await model.finishTextEditing()
        #expect(page.editor == nil && !model.isAddingText && model.errorMessage == nil)
        let document = try #require(model.document), text = try #require(try await document.engine.scan(page: 0).texts.last)
        #expect(text.text == "Hágase" && text.size == 24 && text.font.bold && text.font.serif)
        // La «H» empieza donde estaba el campo; la «g» baja de la base.
        #expect(abs(text.bounds.minX - seen.x) < 2.5 && text.bounds.maxY > seen.y + 3 && text.bounds.maxY < seen.y + 8, "\(text.bounds) \(seen)")

        // Cancelar o no escribir nada no deja rastro.
        let changes = model.pages, before = document
        await model.startPlacingText()
        model.cancelTool()
        await model.startPlacingText()
        try await wait { page.tool == .text && page.elements != nil }
        page.mouseDown(with: click)
        #expect(page.editor != nil)
        await model.finishTextEditing()
        #expect(model.pages == changes && model.document === before)
    }
    #endif
}

/// Con PDF reales: añade un texto y una imagen y comprueba que solo cambia esa zona.
@Suite struct AddingSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let engine = try await PDFEngine(data: try Data(contentsOf: file)), clock = ContinuousClock(), image = try NewImage(data: picture(.png))
        let count = engine.pageSizes.count
        var slowest = Duration.zero, problems: [String] = [], done = 0
        for page in stride(from: 0, to: count, by: max(1, count / 8)) {
            guard try await engine.elements(page: page).isEditable else { problems.append("p\(page) no editable"); continue }
            let size = engine.pageSizes[page], origin = CGPoint(x: size.width * 0.3, y: size.height * 0.4)
            do {
                var after = engine
                slowest = max(slowest, try await clock.measure {
                    after = try await engine.addingText(NewText(text: "Ñandú 25 €", style: styled { $0.color = .red }, origin: origin), page: page, fonts: testFonts).engine
                })
                let a = try await engine.render(page: page, scale: 1).image, b = try await after.render(page: page, scale: 1).image
                let zone = CGRect(x: origin.x - 3, y: origin.y - 14, width: 90, height: 20), text = difference(a, b, area: zone, scale: 1)
                let box = CGRect(x: size.width * 0.5, y: size.height * 0.6, width: 80, height: 40)
                slowest = max(slowest, try await clock.measure { after = try await after.addingImage(image, page: page, in: box) })
                let c = try await after.render(page: page, scale: 1).image, picture = difference(b, c, area: box.insetBy(dx: -2, dy: -2), scale: 1)
                if text.outside > 0 || text.inside < 50 || picture.outside > 0 || picture.inside < 500 { problems.append("p\(page) \(text) \(picture)") }
                done += 1
            } catch { problems.append("p\(page) \(error)") }
        }
        print("MUESTRA AÑADIR \(file.lastPathComponent): \(done) páginas, máx \(slowest), problemas \(problems)")
        #expect(problems.isEmpty)
    }
}
