import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

let testFonts = FontLibrary(folder: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../Resources/Fonts").standardizedFileURL)

/// «Total: 100 euros hoy» en tres fragmentos con fuentes distintas, y otra línea debajo. Fuentes incrustadas y recortadas.
func styledPDF(password: String? = nil) -> Data {
    let out = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 400, height: 200)
    let info = password.map { [kCGPDFContextUserPassword: $0, kCGPDFContextOwnerPassword: $0] as CFDictionary }
    let context = CGContext(consumer: CGDataConsumer(data: out)!, mediaBox: &box, info)!
    context.beginPDFPage(nil)
    func draw(_ parts: [(String, String, CGColor)], at start: CGPoint) {
        var x = start.x
        for (text, font, color) in parts {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .init(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, 18, nil),
                .init(kCTForegroundColorAttributeName as String): color,
            ]))
            context.textPosition = CGPoint(x: x, y: start.y)
            CTLineDraw(line, context)
            x += CTLineGetTypographicBounds(line, nil, nil, nil)
        }
    }
    let black = CGColor(gray: 0, alpha: 1), blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    draw([("Total: ", "ArialMT", black), ("100", "Arial-BoldMT", blue), (" euros hoy", "ArialMT", black)], at: CGPoint(x: 30, y: 150))
    draw([("Abajo no cambia", "ArialMT", black)], at: CGPoint(x: 30, y: 100))
    context.endPDFPage()
    context.closePDF()
    return out as Data
}

private func line(_ engine: PDFEngine, _ text: String, page: Int = 0) async throws -> PageElement {
    let found = try await engine.elements(page: page).items
    return try #require(found.first { $0.kind == .text(text) }, "\(found.map(\.kind))")
}

@Suite struct TextEditingTests {
    /// Con una fuente estándar y sin anchuras, lo que sigue detrás no se mueve al borrar ni al cambiar.
    @Test(arguments: ["Helvetica", "Helvetica-Bold", "Times-Roman", "Times-BoldItalic", "Courier"]) func standardFontsWithoutWidths(name: String) async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 400 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</Font<</F<</Type/Font/Subtype/Type1/BaseFont/\(name)>>>>>>>>",
            rawStream("BT /F 20 Tf 20 100 Td (Primera) Tj [-9000 (lejos)] TJ ET"),
        ]))
        func bounds(_ e: PDFEngine, _ text: String) async throws -> CGRect { try #require(try await e.elements(page: 0).items.first { $0.kind == .text(text) }).bounds }
        let first = try #require(try await engine.elements(page: 0).items.first { $0.kind == .text("Primera") }), far = try await bounds(engine, "lejos")
        let deleted = try await engine.deleting(first, page: 0)
        let left = try await bounds(deleted, "lejos"), saved = try await deleted.export(pages: [0])
        #expect(abs(left.minX - far.minX) < 0.2 && !everything(in: saved).contains("Primera"))
        let changed = try await engine.replacingText(of: first, page: 0, with: "Prim", fonts: testFonts).engine
        let moved = try await bounds(changed, "lejos"), short = try await bounds(changed, "Prim")
        #expect(abs(moved.minX - far.minX) < 0.2 && short.width < first.bounds.width)
    }

    /// Varias instrucciones con un solo texto alternativo son un bloque: al cambiarlo no queda ningún trozo de antes.
    @Test(arguments: ["nuevo", "uno dos cuatro", "cero dos tres"], [0, 180]) func replacedTextIsOnePiece(new: String, rotate: Int) async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>", "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)/Resources<<\(helvetica)>>>>",
            rawStream("BT /F 12 Tf 20 100 Td /Span<</ActualText(uno dos tres)>>BDC (uno) Tj ( dos) Tj ( tres) Tj EMC ( fin) Tj 0 -30 Td (queda) Tj ET"),
        ]))
        let line = try #require(try await engine.elements(page: 0).items.first { $0.kind == .text("uno dos tres fin") })
        let copy = try await engine.replacingText(of: line, page: 0, with: new + " fin", fonts: testFonts).engine.export(pages: [0])
        let text = try #require(PDFDocument(data: copy)?.string).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(text == new + " fin queda")
        var format = TextFormat(of: line)
        format.isBold = true
        let bold = try await engine.formatting(line, page: 0, as: format, fonts: testFonts).engine.export(pages: [0])
        #expect(try #require(PDFDocument(data: bold)?.string).split(whereSeparator: \.isWhitespace).joined(separator: " ") == "uno dos tres fin queda")
    }

    @Test func onlyTheChangedPartIsRewritten() {
        let old = ComposedLine(text: "Total: 100 euros", ranges: [0..<7, 7..<10, 10..<16])
        func change(_ new: String) -> LineChange? { LineChange(old: old, new: new) }
        #expect(change("Total: 100 euros") == nil)
        #expect(change("Total: 250 euros").map { ($0.fragments == 1..<2) && $0.text == "250" } == true)
        #expect(change("Total: 1000 euros").map { ($0.fragments == 1..<2) && $0.text == "1000" } == true)
        #expect(change("Suma: 100 euros").map { ($0.fragments == 0..<1) && $0.text == "Suma: " } == true)
        #expect(change("Total: 100 dólares").map { ($0.fragments == 2..<3) && $0.text == " dólares" } == true)
        #expect(change("Total: euros").map { $0.fragments.contains(1) && !$0.text.contains("100") } == true)
        #expect(change("X").map { ($0.fragments == 0..<3) && $0.text == "X" } == true)
        // Palabras separadas por un hueco: si se borra el hueco, entran las dos.
        let gap = ComposedLine(text: "uno dos", ranges: [0..<3, 4..<7])
        #expect(LineChange(old: gap, new: "unodos").map { ($0.fragments == 0..<2) && $0.text == "unodos" } == true)
        #expect(LineChange(old: gap, new: "uno tres").map { ($0.fragments == 1..<2) && $0.text == "tres" } == true)
    }

    @Test func keepsStyleAndMovesTheRest() async throws {
        let engine = try await PDFEngine(data: styledPDF()), old = try await line(engine, "Total: 100 euros hoy")
        // «1» y «0» ya existen en negrita: se reutiliza la fuente.
        let edit = try await engine.replacingText(of: old, page: 0, with: "Total: 100100 euros hoy", fonts: testFonts)
        #expect(edit.substituteFont == nil)
        let new = try await line(edit.engine, "Total: 100100 euros hoy")
        // Tres cifras de Arial Negrita a 18 puntos.
        #expect(abs(new.bounds.width - old.bounds.width - 3 * 0.556 * 18) < 0.5)
        #expect(abs(new.bounds.minX - old.bounds.minX) < 0.1 && abs(new.bounds.maxY - old.bounds.maxY) < 0.5)
        let fonts = try await edit.engine.scan(page: 0).texts.filter { !$0.text.allSatisfy(\.isWhitespace) }
        #expect(fonts.contains { $0.text.contains("100100") && $0.font.bold } && fonts.contains { $0.text.contains("euros") && !$0.font.bold })
        let a = try await engine.render(page: 0, scale: 2).image, b = try await edit.engine.render(page: 0, scale: 2).image
        #expect(pixelsChanged(a, b, outside: new.bounds.union(old.bounds), scale: 2) == 0)
        #expect(count(b, where: { $0[2] > 200 && $0[0] < 60 }) > 2 * count(a, where: { $0[2] > 200 && $0[0] < 60 }) * 9 / 10)
    }

    @Test func missingLettersUseTheInstalledFont() async throws {
        let engine = try await PDFEngine(data: styledPDF()), text = "Total: 100 ñandúes a 5 € hoy"
        let edit = try await engine.replacingText(of: line(engine, "Total: 100 euros hoy"), page: 0, with: text, fonts: testFonts)
        #expect(edit.substituteFont == "Arial")
        _ = try await line(edit.engine, text)
        // Solo cambian de fuente las palabras con letras nuevas.
        let parts = try await edit.engine.scan(page: 0).texts
        #expect(parts.contains { $0.text.contains("ñandúes") && !$0.text.contains("hoy") && !$0.text.contains(" a") }, "\(parts.map(\.text))")
        let data = try await edit.engine.export(pages: [0])
        #expect(PDFDocument(data: data)?.string?.contains("ñandúes a 5 €") == true)
        // Recortada: Arial completa ocupa más de 700 KB.
        #expect(data.count < 150_000, "\(data.count)")
        // Se puede volver a editar.
        let again = try await edit.engine.replacingText(of: line(edit.engine, text), page: 0, with: "Total: 100 ñandúes a 7 € hoy", fonts: testFonts)
        _ = try await line(again.engine, "Total: 100 ñandúes a 7 € hoy")
    }

    @Test func emptyTextDeletesTheLine() async throws {
        let engine = try await PDFEngine(data: styledPDF())
        let edit = try await engine.replacingText(of: line(engine, "Total: 100 euros hoy"), page: 0, with: "  ", fonts: testFonts)
        #expect(try await edit.engine.elements(page: 0).items.map(\.kind) == [.text("Abajo no cambia")])
    }

    @Test func unavailableLettersAreRejected() async throws {
        let engine = try await PDFEngine(data: styledPDF()), old = try await line(engine, "Abajo no cambia")
        await #expect(throws: PDFError.missingGlyphs) { try await engine.replacingText(of: old, page: 0, with: "Abajo 🐱", fonts: testFonts) }
    }

    /// El texto antiguo no debe quedar en el archivo, ni en su versión de accesibilidad.
    @Test func oldTextIsGone() async throws {
        let engine = try await PDFEngine(data: elementsPDF())
        let edit = try await engine.replacingText(of: line(engine, "SECRETO uno"), page: 0, with: "Público dos", fonts: testFonts)
        _ = try await line(edit.engine, "Público dos")
        #expect(!everything(in: try await edit.engine.export(pages: [0, 1])).contains("SECRETO"))
    }

    /// Texto dibujado dos veces en el mismo sitio: se ve como una sola línea y no queda la copia antigua debajo.
    @Test func overlaidCopiesChangeTogether() async throws {
        let draw = "BT /F 18 Tf 30 100 Td (SECRETO uno) Tj ET BT /F 18 Tf 30.3 100 Td (SECRETO uno) Tj ET BT /F 18 Tf 30 60 Td (Hello) Tj ET"
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 200]/Contents 4 0 R/Resources<<\(helvetica)>>>>", rawStream(draw),
        ]))
        for text in ["SECRETO dos", "Nada", "Año €"] {
            let edit = try await engine.replacingText(of: line(engine, "SECRETO uno"), page: 0, with: text, fonts: testFonts)
            #expect(try await edit.engine.elements(page: 0).items.map(\.kind).contains(.text(text)))
            #expect(try await edit.engine.scan(page: 0).texts.count == 3 || text == "SECRETO dos")
            #expect(!everything(in: try await edit.engine.export(pages: [0])).contains("uno"))
        }
    }

    @Test(arguments: [90, 180, 270]) func rotatedPages(rotate: Int) async throws {
        let engine = try await PDFEngine(data: elementsPDF(rotate: rotate)), old = try await line(engine, "columna")
        let edit = try await engine.replacingText(of: old, page: 0, with: "columnas", fonts: testFonts)
        let new = try await line(edit.engine, "columnas")
        #expect(new.bounds.insetBy(dx: -1, dy: -1).contains(old.bounds))
    }

    @Test func protectedCopyKeepsItsPassword() async throws {
        let engine = try await PDFEngine(data: styledPDF(password: "clave"), password: "clave")
        let old = try await line(engine, "Abajo no cambia")
        let edit = try await engine.replacingText(of: old, page: 0, with: "Año €", fonts: testFonts)
        let data = try await edit.engine.export(pages: [0])
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: data) }
        _ = try await line(PDFEngine(data: data, password: "clave"), "Año €")
    }

    @Test func liberationStyles() throws {
        for (name, expected) in [("Frutiger-Bold", "LiberationSans-Bold"), ("GaramondX-Italic", "LiberationSerif-Italic"),
                                 ("MiCourier", "LiberationMono"), ("Otra", "LiberationSans"), ("ABCDEF+Arial,Bold", "Arial-BoldMT")] {
            #expect(testFonts.subset(for: FontTraits(name: name), text: [65, 0xF1])?.postScriptName == expected)
        }
    }

    private func count(_ image: CGImage, where match: ([UInt8]) -> Bool) -> Int {
        var n = 0
        for y in 0..<image.height { for x in 0..<image.width where match(pixel(image, x, y)) { n += 1 } }
        return n
    }
}

@MainActor @Suite struct TextModelTests {
    final class Session: TextEditorSession {
        let result: TextEntry
        init(_ selection: EditorModel.Selection, _ text: String) { result = .replace(selection, with: text) }
        func end() -> TextEntry { result }
    }

    @Test func editsUndoesAndSaves() async throws {
        let original = styledPDF(), model = EditorModel(fonts: testFonts), url = try tempFile(original, "doc.pdf")
        await model.open(url)
        model.select(try await line(try #require(model.document).engine, "Abajo no cambia"))
        let selection = try #require(model.selection)
        let cancelled = Session(selection, "Otro")
        model.beginTextEditing(cancelled)
        #expect(model.isEditingText && !model.canDeleteSelection)
        await model.finishTextEditing(cancel: true)
        #expect(!model.isEditingText && !model.hasUnsavedChanges)
        let same = Session(selection, "Abajo no cambia")
        model.beginTextEditing(same)
        await model.finishTextEditing()
        #expect(!model.hasUnsavedChanges)
        let session = Session(selection, "Abajo sí cambia: ñ")
        model.beginTextEditing(session)
        await model.finishTextEditing()
        #expect(model.hasUnsavedChanges && model.hint?.contains("Arial") == true, "\(model.errorMessage ?? "")")
        #expect(await model.saveCopy(in: url.deletingLastPathComponent()))
        #expect(model.savedCopy.flatMap(PDFDocument.init(url:))?.string?.contains("Abajo sí cambia: ñ") == true)
        model.undo()
        _ = try await line(try #require(model.document).engine, "Abajo no cambia")
        #expect(try Data(contentsOf: url) == original)
    }
}

/// Con PDF reales: cambia líneas y comprueba el texto y que no se altera nada fuera de su franja.
@Suite struct TextSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let engine = try await PDFEngine(data: Data(contentsOf: file)), total = engine.pageSizes.count, clock = ContinuousClock()
        var same = 0, substituted: [String: Int] = [:], problems: [String] = [], slowest = Duration.zero, edits = 0
        for page in stride(from: total / 20, to: total, by: max(1, total / 10)) {
            let lines = try await engine.elements(page: page).items.filter { if case .text(let t) = $0.kind { t.count > 12 } else { false } }
            guard !lines.isEmpty else { continue }
            let before = try await engine.render(page: page, scale: 1.5).image
            for (i, element) in [lines[lines.count / 3], lines[lines.count * 2 / 3]].enumerated() {
                guard case .text(let old) = element.kind else { continue }
                // Primero, cambiar de sitio dos letras vecinas; después, escribir letras que no estaban.
                var letters = Array(old), text = old + " ñÑ€"
                if i == 0, let k = letters.indices.dropLast().last(where: { letters[$0].isLetter && letters[$0 + 1].isLetter && letters[$0] != letters[$0 + 1] }) {
                    letters.swapAt(k, k + 1)
                    text = String(letters)
                }
                edits += 1
                do {
                    var edit: TextEdit!
                    slowest = max(slowest, try await clock.measure { edit = try await engine.replacingText(of: element, page: page, with: text, fonts: testFonts) })
                    if let font = edit.substituteFont { substituted[(i == 0 ? "intercambio:" : "nuevas:") + font, default: 0] += 1 } else { same += 1 }
                    let after = try await edit.engine.render(page: page, scale: 1.5).image
                    var strip = element.bounds.insetBy(dx: -2, dy: -4)
                    if element.bounds.width > element.bounds.height { strip.size.width = engine.pageSizes[page].width }
                    let changed = pixelsChanged(before, after, outside: strip, scale: 1.5)
                    if changed != 0 { problems.append("p\(page) «\(old.prefix(30))»: \(changed) píxeles fuera") }
                    let read = try await edit.engine.elements(page: page).items.contains { if case .text(let t) = $0.kind { t == text || t.contains(text) } else { false } }
                    if !read { problems.append("p\(page) «\(text.prefix(40))» no se lee igual") }
                } catch { problems.append("p\(page) «\(text.prefix(40))»: \(error)") }
            }
        }
        print("MUESTRA TEXTO \(file.lastPathComponent): \(edits) cambios, fuente original \(same), sustituida \(substituted), máx \(slowest), problemas \(problems.count) \(problems.prefix(8))")
        #expect(problems.isEmpty)
    }
}
