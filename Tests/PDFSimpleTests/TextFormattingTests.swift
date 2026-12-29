import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// Cada contenido dibuja «mueve» y otros textos cuya posición o color depende de él.
let textVariants: [String: String] = [
    "simple": "BT /F 20 Tf 40 100 Td (mueve) Tj ET",
    "otro texto detrás": "BT /F 20 Tf 40 100 Td (mueve) Tj 0 -40 Td (abajo) Tj ET",
    "seguido": "BT /F 20 Tf 40 100 Td [(mu) -20 (eve)] TJ 120 0 Td (lejos) Tj 0 -30 Td (abajo) Tj ET",
    "apóstrofo": "BT /F 20 Tf 30 TL 40 130 Td (arriba) Tj (mueve) ' (abajo) ' ET",
    "comillas": "BT /F 20 Tf 30 TL 40 130 Td (arriba) Tj 3 1 (mueve) \" (abajo) ' ET",
    "estirado y espaciado": "BT /F 20 Tf 80 Tz 2 Tc 40 100 Td (mueve) Tj 0 -40 Td (abajo) Tj ET",
    "elevado": "BT /F 20 Tf 6 Ts 40 100 Td (mueve) Tj 0 Ts 0 -40 Td (abajo) Tj ET",
    "escala y matriz": "q 2 0 0 2 10 10 cm BT /F 1 Tf 10 0 0 10 15 45 Tm (mueve) Tj 0 -2 Td (abajo) Tj ET Q",
    "invertido": "q 1 0 0 -1 0 200 cm BT /F 20 Tf 1 0 0 -1 40 100 Tm (mueve) Tj 1 0 0 -1 40 140 Tm (abajo) Tj ET Q",
    "espacio de color": "/DeviceRGB cs 0 0.6 0 sc BT /F 20 Tf 40 100 Td (mueve) Tj 0 -40 Td (abajo) Tj ET 200 20 30 30 re f",
    "varios fragmentos": "BT /F 20 Tf 0 0 1 rg 40 100 Td (mu) Tj 1 0 0 rg (eve) Tj 0 -40 Td (abajo) Tj ET",
    "copias superpuestas": "BT /F 20 Tf 40 100 Td (mueve) Tj 0 0 Td (mueve) Tj 0 -40 Td (abajo) Tj ET",
]

func variantPDF(_ content: String, rotate: Int = 0) -> Data {
    rawPDF([
        "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]/Resources 5 0 R/Rotate \(rotate)>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R>>", rawStream(content), "<<\(helvetica)>>",
    ])
}
private func find(_ engine: PDFEngine, _ text: String, page: Int = 0) async throws -> PageElement {
    let items = try await engine.elements(page: page).items
    return try #require(items.first { $0.kind == .text(text) }, "\(items.map(\.kind))")
}
private func isClose(_ a: CGRect, _ b: CGRect, _ margin: CGFloat = 0.3) -> Bool {
    abs(a.minX - b.minX) < margin && abs(a.minY - b.minY) < margin && abs(a.maxX - b.maxX) < margin && abs(a.maxY - b.maxY) < margin
}
private func format(_ element: PageElement, _ change: (inout TextFormat) -> Void) -> TextFormat { var f = TextFormat(of: element); change(&f); return f }

@Suite struct TextFormattingTests {
    @Test(arguments: textVariants.keys.sorted(), [0, 90, 180, 270]) func moves(name: String, rotate: Int) async throws {
        let before = try await PDFEngine(data: variantPDF(try #require(textVariants[name]), rotate: rotate)), old = try await find(before, "mueve")
        let target = old.bounds.offsetBy(dx: 13, dy: 21)
        var after = try await before.movingText(old, page: 0, to: target.origin)
        let new = try await find(after, "mueve")
        #expect(isClose(new.bounds, target))
        // Se ve lo mismo en el sitio nuevo, y nada más ha cambiado.
        let a = try await before.render(page: 0, scale: 1).image, b = try await after.render(page: 0, scale: 1).image
        #expect(pixelsChanged(a, b, outside: old.bounds.union(target), scale: 1) == 0)
        for other in try await before.elements(page: 0).items where other.kind != old.kind {
            guard case .text(let text) = other.kind else { continue }
            #expect(isClose(try await find(after, text).bounds, other.bounds), "\(text)")
        }
        // Moverlo otra vez hasta su sitio lo deja como estaba.
        after = try await after.movingText(new, page: 0, to: old.bounds.origin)
        let back = try await after.render(page: 0, scale: 1).image
        #expect(pixelsChanged(a, back, outside: .null, scale: 1) == 0)
    }

    @Test(arguments: textVariants.keys.sorted(), [0, 90]) func resizesAndColors(name: String, rotate: Int) async throws {
        let before = try await PDFEngine(data: variantPDF(try #require(textVariants[name]), rotate: rotate)), old = try await find(before, "mueve")
        let wanted = format(old) { $0.size *= 1.5; $0.color = .green }
        let (after, new, font) = try await before.formatting(old, page: 0, as: wanted, fonts: testFonts)
        #expect(font == nil && new.kind == old.kind && abs(new.fontSize - old.fontSize * 1.5) < 0.1 && TextFormat(of: new).color == .green)
        #expect(abs(max(new.bounds.width, new.bounds.height) - 1.5 * max(old.bounds.width, old.bounds.height)) < 0.5)
        for other in try await before.elements(page: 0).items where other.kind != old.kind {
            guard case .text(let text) = other.kind else { continue }
            let same = try await find(after, text)
            #expect(isClose(same.bounds, other.bounds) && same.color == other.color, "\(text)")
        }
        let a = try await before.render(page: 0, scale: 1).image, b = try await after.render(page: 0, scale: 1).image
        #expect(pixelsChanged(a, b, outside: old.bounds.union(new.bounds), scale: 1) == 0)
    }

    @Test func changesTheFont() async throws {
        let engine = try await PDFEngine(data: styledPDF()), old = try await find(engine, "Total: 100 euros hoy")
        #expect(TextFormat(of: old).family == .arial && TextFormat(of: old).color == .black && !TextFormat(of: old).isBold)
        let bold = try await engine.formatting(old, page: 0, as: format(old) { $0.isBold = true }, fonts: testFonts)
        #expect(bold.element.isBold && bold.element.kind == old.kind && abs(bold.element.bounds.minX - old.bounds.minX) < 1)
        let all = try await engine.formatting(old, page: 0, as: format(old) { ($0.family, $0.isItalic, $0.size, $0.color) = (.times, true, 24, .red) }, fonts: testFonts)
        let result = TextFormat(of: all.element)
        #expect(result.family == .times && result.isItalic && !result.isBold && result.size == 24 && result.color == .red)
        #expect(all.element.kind == old.kind)
        _ = try await find(all.engine, "Abajo no cambia")
        let out = try await all.engine.export(pages: [0])
        #expect(PDFDocument(data: out)?.string?.contains("Total: 100 euros hoy") == true)
        // Después se puede seguir escribiendo.
        let edited = try await all.engine.replacingText(of: all.element, page: 0, with: "Total: 100 euros mañana", fonts: testFonts)
        _ = try await find(edited.engine, "Total: 100 euros mañana")
    }

    /// Listas de Word: la viñeta usa otra fuente, con un código que no es una letra.
    @Test func bulletsKeepTheirFont() async throws {
        let bullet = "/Encoding<</Differences[65/uniF0B7]>>"
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]/Resources 5 0 R>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R>>", rawStream("BT /S 12 Tf 40 100 Td (A) Tj /F 12 Tf 15 0 Td (Punto uno) Tj ET"),
            helvetica.replacingOccurrences(of: "/Font<<", with: "<</Font<</S<</Type/Font/Subtype/Type1/BaseFont/Symbol/FirstChar 65/LastChar 65/Widths[460]\(bullet)>>") + ">>",
        ]))
        let line = try #require(try await engine.elements(page: 0).items.first)
        #expect(line.fontName == "Helvetica")
        let result = try await engine.formatting(line, page: 0, as: format(line) { $0.isBold = true }, fonts: testFonts), texts = try await result.engine.scan(page: 0).texts
        #expect(result.element.isBold && texts.count == 2 && texts[0].font.name == "Symbol" && texts[1].text == "Punto uno" && texts[1].font.bold, "\(texts.map { ($0.text.unicodeScalars.map(\.value), $0.font.name) }) \(line.kind)")
        #expect(TextFormat(of: result.element).isBold)
    }

    /// Un símbolo que PDFium no sabe leer, en medio de la línea, no se pierde al cambiar la fuente.
    @Test func unreadableSymbolsAreNeverLost() async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]/Resources 5 0 R>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R>>", rawStream("BT /F 12 Tf 40 100 Td (Lado) Tj /S 12 Tf 27 0 Td (A) Tj /F 12 Tf 10 0 Td (igual) Tj ET"),
            helvetica.replacingOccurrences(of: "/Font<<", with: "<</Font<</S<</Type/Font/Subtype/Type1/BaseFont/Symbol/FirstChar 65/LastChar 65/Widths[460]/Encoding<</Differences[65/uniF0B7]>>>>") + ">>",
        ]))
        let line = try #require(try await engine.elements(page: 0).items.first)
        #expect(try await engine.scan(page: 0).texts.count == 3)
        let result = try await engine.formatting(line, page: 0, as: format(line) { $0.isBold = true }, fonts: testFonts)
        #expect(result.element.kind == line.kind && result.element.isBold)
        #expect(try await result.engine.scan(page: 0).texts.map(\.font.name).contains("Symbol"))
    }

    /// Una fuente que no está en el Mac conserva su clase al ponerla en negrita.
    @Test func unknownFontsKeepTheirKind() {
        var format = TextFormat(NewText.Style())
        (format.family, format.isBold) = (nil, true)
        for (name, expected) in [("Frutiger-Light", "LiberationSans-Bold"), ("GaramondX-Italic", "LiberationSerif-Bold"), ("Verdana-Italic", "Verdana-Bold")] {
            let traits = FontTraits(name: name, flags: name.contains("Garamond") ? 2 : 0).restyled(format)
            #expect(testFonts.subset(for: traits, text: [65])?.postScriptName == expected)
        }
    }

    @Test func protectedFileKeepsItsPassword() async throws {
        let engine = try await PDFEngine(data: styledPDF(password: "clave"), password: "clave"), old = try await find(engine, "Abajo no cambia")
        let out = try await engine.movingText(old, page: 0, to: CGPoint(x: 100, y: 20)).export(pages: [0])
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: out) }
        #expect(abs(try await find(PDFEngine(data: out, password: "clave"), "Abajo no cambia").bounds.minX - 100) < 0.3)
    }
}

@MainActor @Suite struct TextFormattingModelTests {
    @Test func movesFormatsUndoesAndSaves() async throws {
        let original = styledPDF(), model = EditorModel(fonts: testFonts), url = try tempFile(original, "doc.pdf")
        await model.open(url)
        #expect(model.textFormat == nil)
        model.select(try await find(try #require(model.document).engine, "Abajo no cambia"))
        var wanted = try #require(model.textFormat)
        wanted.isBold = true
        await model.setTextFormat(wanted)
        // La línea sigue seleccionada, con su formato nuevo.
        #expect(model.errorMessage == nil && model.textFormat == wanted && model.canUndo)
        await model.setTextFormat(wanted)
        let selected = try #require(model.selection)
        #expect(await model.move(selected, to: selected.element.bounds.offsetBy(dx: 40, dy: 30)))
        #expect(model.selection?.element.kind == .text("Abajo no cambia"))
        #expect(await model.saveCopy(in: url.deletingLastPathComponent()))
        let saved = try #require(model.savedCopy), copy = try await PDFEngine(data: try Data(contentsOf: saved)), line = try await find(copy, "Abajo no cambia")
        #expect(line.isBold && isClose(line.bounds, selected.element.bounds.offsetBy(dx: 40, dy: 30)))
        // Dos cambios, dos pasos.
        model.undo()
        model.undo()
        #expect(!model.canUndo && model.textFormat == nil)
        #expect(try Data(contentsOf: url) == original)
    }
}

/// Con PDF reales: mueve, escala, colorea y pone en negrita líneas de todo el libro.
@Suite struct TextFormattingSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let engine = try await PDFEngine(data: try Data(contentsOf: file)), clock = ContinuousClock(), count = engine.pageSizes.count
        var slowest = Duration.zero, problems: [String] = [], refused = 0, done = 0
        for page in stride(from: count / 20, to: count, by: max(1, count / 8)) {
            let found = try await engine.elements(page: page), frame = CGRect(origin: .zero, size: engine.pageSizes[page])
            let lines = found.items.filter { if case .text(let t) = $0.kind { t.count > 3 && $0.isEditable && frame.contains($0.bounds.insetBy(dx: -8, dy: -8)) } else { false } }
            guard !lines.isEmpty else { continue }
            let a = try await engine.render(page: page, scale: 1).image
            for line in [lines[lines.count / 3], lines[lines.count * 2 / 3]] {
                for step in ["mover", "tamaño y color", "negrita"] {
                    do {
                        var after = engine, area = line.bounds
                        slowest = max(slowest, try await clock.measure {
                            switch step {
                            case "mover":
                                area = area.offsetBy(dx: 5, dy: -4)
                                after = try await engine.movingText(line, page: page, to: area.origin)
                            default:
                                let result = try await engine.formatting(line, page: page, as: format(line) {
                                    if step == "negrita" { $0.isBold.toggle() } else { $0.size = ($0.size * 0.8 * 10).rounded() / 10; $0.color = .red }
                                }, fonts: testFonts)
                                (after, area) = (result.engine, result.element.bounds)
                            }
                        })
                        let b = try await after.render(page: page, scale: 1).image
                        // Al cambiar de fuente, las letras pueden sobresalir algo más.
                        let outside = pixelsChanged(a, b, outside: area.union(line.bounds).insetBy(dx: -1, dy: -0.25 * line.fontSize), scale: 1)
                        if outside != 0 { problems.append("p\(page) \(step) fuera \(outside) \(line.kind)") }
                        done += 1
                    } catch PDFError.missingGlyphs { refused += 1 // símbolos que ninguna fuente tiene
                    } catch { problems.append("p\(page) \(step) \(error) \(line.kind) \(line.fontName)") }
                }
            }
        }
        print("MUESTRA FORMATO \(file.lastPathComponent): \(done) cambios, sin fuente \(refused), máx \(slowest), problemas \(problems.count) \(problems.prefix(8))")
        #expect(problems.isEmpty && refused <= 2)
    }
}
