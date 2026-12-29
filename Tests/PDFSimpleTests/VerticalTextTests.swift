import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

private let novel = "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。何でも薄暗い「じめじめ」した所でニャーニャー泣いていた事だけは記憶している。PDFと2026年。"
private let novelColumns = ["吾輩は猫である。名前はま", "だ無い。どこで生れたかと", "んと見当がつかぬ。何でも", "薄暗い「じめじめ」した所", "でニャーニャー泣いていた", "事だけは記憶している。", "PDFと2026年。"]

/// Como lo escriben las apps de Apple: una fuente horizontal, con cada letra en su sitio.
private func quartz(vertical: Bool = true, rotate: Int = 0) throws -> Data {
    let data = NSMutableData(), consumer = try #require(CGDataConsumer(data: data))
    var box = CGRect(x: 0, y: 0, width: 300, height: 260)
    let c = try #require(CGContext(consumer: consumer, mediaBox: &box, nil)), font = CTFontCreateWithName("HiraMinProN-W3" as CFString, 16, nil)
    c.beginPDFPage(nil)
    let text = NSAttributedString(string: novel, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTVerticalFormsAttributeName as String): vertical])
    let attributes = [kCTFrameProgressionAttributeName: (vertical ? CTFrameProgression.rightToLeft : .topToBottom).rawValue] as CFDictionary
    CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(), CGPath(rect: CGRect(x: 30, y: 30, width: 240, height: 200), transform: nil), attributes), c)
    c.endPDFPage()
    c.closePDF()
    guard rotate != 0 else { return data as Data }
    let document = try #require(PDFDocument(data: data as Data))
    document.page(at: 0)?.rotation = rotate
    return try #require(document.dataRepresentation())
}

/// Con una fuente que escribe de arriba abajo.
func downward(rotate: Int = 0, _ content: String? = nil) -> Data {
    func hex(_ s: String) -> String { "<" + s.utf16.map { String(format: "%04x", $0) }.joined() + ">" }
    return rawPDF([
        "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 260]>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)/Resources<</Font<</F 5 0 R>>>>>>",
        rawStream(content ?? "BT /F 16 Tf 250 230 Td \(hex("吾輩は猫である。")) Tj -24 0 Td -2 Tc \(hex("名前はまだ無い。")) Tj 0 Tc -24 0 Td [\(hex("どこ")) 200 \(hex("で"))] TJ \(hex("生れた")) Tj ET"),
        "<</Type/Font/Subtype/Type0/BaseFont/HiraMinProN-W3/Encoding/UniJIS-UTF16-V/DescendantFonts[6 0 R]>>",
        "<</Type/Font/Subtype/CIDFontType0/BaseFont/HiraMinProN-W3/CIDSystemInfo<</Registry(Adobe)/Ordering(Japan1)/Supplement 6>>/FontDescriptor 7 0 R/DW 1000>>",
        "<</Type/FontDescriptor/FontName/HiraMinProN-W3/Flags 6/FontBBox[0 -120 1000 880]/ItalicAngle 0/Ascent 880/Descent -120/CapHeight 700/StemV 80>>",
    ])
}
private let downwardColumns = ["吾輩は猫である。", "名前はまだ無い。", "どこで生れた"]

private func lines(_ engine: PDFEngine) async throws -> [(text: String, element: PageElement)] {
    try await engine.elements(page: 0).items.compactMap { if case .text(let t) = $0.kind { (t, $0) } else { nil } }
}
private func find(_ engine: PDFEngine, _ text: String) async throws -> PageElement {
    let all = try await lines(engine)
    return try #require(all.first { $0.text.contains(text) }?.element, "\(all.map(\.text))")
}
private func sources(_ rotate: Int = 0) throws -> [(data: Data, columns: [String])] { [(try quartz(rotate: rotate), novelColumns), (downward(rotate: rotate), downwardColumns)] }
private func letters(_ data: Data) -> String { PDFDocument(data: data)?.string?.filter { !$0.isWhitespace } ?? "" }

@Suite struct VerticalTextTests {
    @Test(arguments: [0, 90, 180, 270]) func columnsAreRead(rotate: Int) async throws {
        for (data, columns) in try sources(rotate) {
            let engine = try await PDFEngine(data: data), all = try await lines(engine)
            #expect(all.map(\.text) == columns && all.allSatisfy { $0.element.isVertical && $0.element.isEditable })
            for one in all { #expect((one.element.bounds.height > one.element.bounds.width) == (rotate % 180 == 0)) }
        }
    }

    /// Las líneas horizontales y las tablas siguen como estaban.
    @Test func horizontalTextIsNotAColumn() async throws {
        let all = try await lines(PDFEngine(data: quartz(vertical: false)))
        #expect(all.allSatisfy { !$0.element.isVertical } && all.first?.text.hasPrefix("吾輩は猫である。名前は") == true, "\(all.map(\.text))")
        // Una letra por fila, con la separación de una tabla.
        let cells = zip(["6708", "706B", "6C34"], [200, 174, 148]).map { "1 0 0 1 40 \($1) Tm <\($0)> Tj " }.joined()
        #expect(try await lines(PDFEngine(data: downward("BT /F 16 Tf " + cells + "ET"))).map(\.text).sorted() == ["月", "水", "火"].sorted())
    }

    static let changes: [(in: String, old: String, new: String)] = [
        ("名前", "名前", "名字は既に"), ("無い", "無い", "有る、「猫」"), ("吾輩", "猫", "PDFと26匹の犬"), ("吾輩", "吾輩は", ""), ("名前", "前は", "は、"), ("PDF", "2026", "2027"), ("PDF", "PDF", "本"),
    ]
    @Test(arguments: changes.indices, [0, 90, 180, 270]) func edits(change: Int, rotate: Int) async throws {
        let (place, old, new) = Self.changes[change]
        for (data, columns) in try sources(rotate) where columns.contains(where: { $0.contains(place) && $0.contains(old) }) {
            let engine = try await PDFEngine(data: data), element = try await find(engine, place), before = try await lines(engine)
            guard case .text(let text) = element.kind, text.contains(old) else { continue }
            let wanted = text.replacing(old, with: new), edit = try await engine.replacingText(of: element, page: 0, with: wanted, fonts: testFonts)
            let after = try await lines(edit.engine)
            #expect(after.map(\.text) == before.map { $0.text == text ? wanted : $0.text })
            let changed = try await find(edit.engine, wanted), out = try await edit.engine.export(pages: [0])
            #expect(changed.isVertical)
            // Lo demás se ve igual, y otro programa lee lo nuevo.
            let a = try await engine.render(page: 0, scale: 1).image, b = try await edit.engine.render(page: 0, scale: 1).image
            #expect(pixelsChanged(a, b, outside: element.bounds.union(changed.bounds).insetBy(dx: -2, dy: -2), scale: 1) == 0)
            #expect(new.isEmpty || letters(out).contains(new.filter { $0 != "、" && $0 != "「" && $0 != "」" }.prefix(2)))
            // Volver a editar lo que ya se ha cambiado.
            let again = try await edit.engine.replacingText(of: changed, page: 0, with: wanted + "終", fonts: testFonts).engine
            #expect(try await lines(again).map(\.text).contains(wanted + "終"))
        }
    }

    @Test(arguments: [0, 90, 180, 270]) func movesScalesAndDeletes(rotate: Int) async throws {
        for (data, columns) in try sources(rotate) {
            let engine = try await PDFEngine(data: data), old = try await find(engine, "名前"), a = try await engine.render(page: 0, scale: 1).image
            let moved = try await engine.movingText(old, page: 0, to: CGPoint(x: old.bounds.minX + 5, y: old.bounds.minY - 9)), new = try await find(moved, "名前")
            #expect(abs(new.bounds.minX - old.bounds.minX - 5) < 0.3 && abs(new.bounds.minY - old.bounds.minY + 9) < 0.3 && new.kind == old.kind)
            #expect(pixelsChanged(a, try await moved.render(page: 0, scale: 1).image, outside: old.bounds.union(new.bounds), scale: 1) == 0)
            let back = try await moved.movingText(new, page: 0, to: old.bounds.origin)
            #expect(pixelsChanged(a, try await back.render(page: 0, scale: 1).image, outside: .null, scale: 1) <= 4)

            var format = TextFormat(of: old)
            (format.size, format.color, format.isBold) = (12, .red, true)
            let (styled, element, _) = try await engine.formatting(old, page: 0, as: format, fonts: testFonts)
            #expect(element.kind == old.kind && element.isBold && abs(element.fontSize - 12) < 0.1 && TextFormat(of: element).color == .red)
            #expect(try await lines(styled).map(\.text).sorted() == columns.sorted())

            let (doubled, copy) = try await engine.duplicating(old, page: 0)
            #expect(copy.kind == old.kind && copy.isVertical)
            #expect(try await lines(doubled).count == columns.count + 1)
            let deleted = try await engine.deleting(old, page: 0)
            #expect(try await lines(deleted).map(\.text) == columns.filter { !$0.contains("名前") })
            #expect(!letters(try await deleted.export(pages: [0])).contains("名前"))
            #expect(pixelsChanged(a, try await deleted.render(page: 0, scale: 1).image, outside: old.bounds, scale: 1) == 0)
        }
    }

    /// Texto nuevo en japonés y coreano, derecho según se mira la página. Se incrusta su fuente.
    @Test(arguments: [0, 90, 180, 270], [true, false]) func addsText(rotate: Int, vertical: Bool) async throws {
        let engine = try await PDFEngine(data: downward(rotate: rotate, "0 0 1 1 re f")), size = engine.pageSizes[0]
        var style = NewText.Style()
        style.size = 14
        for (text, family) in [("東京へ、「行く」ー。PDFと26年", NewText.Family.times), ("東京と大阪", .arial), ("한국어 문서", .arial)] {
            style.family = family
            let (added, fits) = try await engine.addingText(NewText(text: text, style: style, origin: CGPoint(x: 40, y: 40), isVertical: vertical), page: 0, fonts: testFonts)
            let one = try #require(try await lines(added).last), box = one.element.bounds
            #expect(fits && one.element.isVertical == vertical && one.text.filter { $0 != " " } == text.filter { $0 != " " }, "\(one.text)")
            #expect((box.height > box.width) == vertical && box.minX > 39 && box.minY > 25)
            let out = try await added.export(pages: [0]), kit = try #require(PDFDocument(data: out)), page = try #require(kit.page(at: 0))
            // PDFium y PDFKit dibujan las mismas letras en el mismo sitio.
            let seen = try #require(page.thumbnail(of: CGSize(width: size.width * 3, height: size.height * 3), for: .cropBox).pixels), mine = try await added.render(page: 0, scale: 3).image
            var both = 0, one1 = 0
            for x in stride(from: box.minX, to: box.maxX, by: 0.5) { for y in stride(from: box.minY, to: box.maxY, by: 0.5) {
                let a = pixel(mine, Int(x * 3), Int(y * 3))[0] < 110, b = pixel(seen, Int(x * 3), Int(y * 3))[0] < 110
                if a, b { both += 1 } else if a != b { one1 += 1 }
            } }
            #expect(both > 60 && one1 < both / 2, "\(text) \(both) \(one1)")
            // Se puede seguir editando.
            let edited = try await added.replacingText(of: one.element, page: 0, with: text + "月", fonts: testFonts).engine
            #expect(try await lines(edited).last?.text.hasSuffix("月") == true)
            withExtendedLifetime(kit) {}
        }
        let long = try await engine.addingText(NewText(text: String(repeating: "長", count: 60), style: style, origin: CGPoint(x: 40, y: 40), isVertical: true), page: 0, fonts: testFonts)
        #expect(!long.fits)
        await #expect(throws: PDFError.missingGlyphs) { try await engine.addingText(NewText(text: "東🐱", style: style, origin: CGPoint(x: 40, y: 40), isVertical: true), page: 0, fonts: testFonts) }
    }

    /// Una frase se encuentra aunque siga en otra columna, y se marca o se censura por columnas.
    @Test(arguments: [0, 90]) func findsMarksAndRedacts(rotate: Int) async throws {
        for (data, _) in try sources(rotate) {
            let engine = try await PDFEngine(data: data), text = try await engine.text(page: 0), size = engine.pageSizes[0]
            let match = try #require(text.matches(of: "名前はまだ").first), boxes = try await engine.boxes(of: [match], page: 0)[0]
            #expect(boxes.count == (letters(data).contains("泣") ? 2 : 1) && boxes.allSatisfy { min($0.width, $0.height) > 14 && min($0.width, $0.height) < 18 }, "\(boxes)")
            let first = boxes[0], isTall = rotate == 0
            let start = isTall ? CGPoint(x: first.midX, y: first.minY + 3) : CGPoint(x: first.maxX - 3, y: first.midY)
            let end = isTall ? CGPoint(x: first.midX, y: first.minY + 28) : CGPoint(x: first.maxX - 28, y: first.midY)
            let span = try #require(try await engine.span(from: start, to: end, page: 0))
            #expect(span.boxes.count == 1 && span.boxes[0].insetBy(dx: -1, dy: -1).contains(CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: 1, height: 1)))
            let marked = try await engine.marking(span, as: .underline, color: .pink, page: 0), mark = try #require(try await marked.elements(page: 0).items.last)
            #expect(max(mark.bounds.width, mark.bounds.height) > 25 && CGRect(origin: .zero, size: size).contains(mark.bounds))

            let redacted = try await engine.redacting(.text(span), page: 0).engine, left = letters(try await redacted.export(pages: [0]))
            #expect(!left.contains("名前") && left.contains("猫") && left.contains("は"), "\(left)")
        }
    }

    @Test func kindsOfLetters() {
        func kinds(_ s: String, lying: Bool = false) -> [UInt8] { Script.kinds(s.unicodeScalars.map(\.value), isLying: lying) }
        #expect(kinds("第3章") == [0, 2, 0] && kinds("26年") == [2, 2, 0] && kinds("2026年") == [1, 1, 1, 1, 0])
        #expect(kinds("26年", lying: true) == [1, 1, 0] && kinds("本 PDF x と") == [0, 3, 1, 1, 1, 1, 1, 3, 0] && kinds("。…「") == [0, 0, 0])
    }
}

/// Como los libros hechos en Windows: la línea va tumbada y la fuente, con «@», trae las letras ya giradas. El documento se lee de derecha a izquierda,
/// las lecturas van en pequeño a la derecha y los números, derechos, se dibujan al final. `isWhole`: cada columna, de una vez.
private func turned(rotate: Int = 0, isWhole: Bool = false) -> Data {
    func hex(_ s: String) -> String { "<" + s.utf16.map { String(format: "%04x", $0) }.joined() + ">" }
    func column(_ text: String, _ x: CGFloat, _ y: CGFloat = 230, size: CGFloat = 16) -> String {
        let parts = isWhole ? [text] : text.map(String.init)
        return "/A 1 Tf 0 \(-size) \(size) 0 \(x - 0.38 * size) \(y) Tm " + parts.enumerated().map { ($0 > 0 ? "1 0 TD " : "") + hex($1) + " Tj " }.joined()
    }
    func upright(_ font: String, _ text: String, _ x: CGFloat, _ y: CGFloat) -> String { "/\(font) 1 Tf 16 0 0 16 \(x - 8) \(y - 14) Tm \(hex(text)) Tj " }
    let content = "BT " + column("余は「猫」と", 240) + column("よ", 253, size: 7) + column("踵の堅き、犬」", 210) + column("かかと", 223, size: 7) + column("底本", 180)
        + upright("A", "：", 180, 198) + column("第", 180, 182) + column("刷（昭和）", 180, 150) + upright("B", "12", 180, 166) + "ET"
    func font(_ name: String, _ kid: Int) -> String { "<</Type/Font/Subtype/Type0/BaseFont/\(name)/Encoding/UniJIS-UTF16-H/DescendantFonts[\(kid) 0 R]>>" }
    func kid(_ name: String) -> String {
        "<</Type/Font/Subtype/CIDFontType0/BaseFont/\(name)/CIDSystemInfo<</Registry(Adobe)/Ordering(Japan1)/Supplement 6>>/FontDescriptor 9 0 R/DW 1000/W[1[500 500] 17[500 500 500]]>>"
    }
    return rawPDF([
        "<</Type/Catalog/Pages 2 0 R/ViewerPreferences<</Direction/R2L>>>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 260]>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)/Resources<</Font<</A 5 0 R/B 6 0 R>>>>>>", rawStream(content),
        font("@HiraMinProN-W3", 7), font("HiraMinProN-W3", 8), kid("@HiraMinProN-W3"), kid("HiraMinProN-W3"),
        "<</Type/FontDescriptor/FontName/HiraMinProN-W3/Flags 6/FontBBox[0 -120 1000 880]/ItalicAngle 0/Ascent 880/Descent -120/CapHeight 700/StemV 80>>",
    ])
}

/// Lo que ha enseñado un libro de verdad.
@Suite struct TurnedFontTests {
    private static let columns = ["余は「猫」と", "踵の堅き、犬」", "底本：第12刷（昭和）"]
    private func big(_ engine: PDFEngine) async throws -> [String] { try await lines(engine).filter { $0.element.fontSize > 10 }.map(\.text) }

    @Test(arguments: [0, 90, 180, 270], [false, true]) func readsInOrder(rotate: Int, isWhole: Bool) async throws {
        let engine = try await PDFEngine(data: turned(rotate: rotate, isWhole: isWhole)), all = try await lines(engine)
        #expect(try await big(engine) == Self.columns)
        #expect(all.allSatisfy { $0.element.isVertical && $0.element.isEditable } && Set(all.filter { $0.element.fontSize < 10 }.map(\.text)) == ["よ", "かかと"], "\(all.map(\.text))")
        // Las lecturas pequeñas no cortan las frases, tampoco de una columna a otra.
        let text = try await engine.text(page: 0)
        for phrase in ["」と踵の堅き", "犬」底本：第12刷"] { #expect(text.matches(of: phrase).count == 1, "\(phrase)") }
        #expect(try await engine.plainText(page: 0).hasPrefix(Self.columns.joined(separator: "\n")))
    }

    @Test(arguments: [0, 90]) func editsAndAdds(rotate: Int) async throws {
        let engine = try await PDFEngine(data: turned(rotate: rotate)), a = try await engine.render(page: 0, scale: 1).image
        for (old, new) in [("余は「猫」と", "余は「猫、犬ー」と"), ("踵の堅き、犬」", "踵の犬」"), ("底本：第12刷（昭和）", "底本：第13刷（昭和）")] {
            let element = try await find(engine, old), edit = try await engine.replacingText(of: element, page: 0, with: new, fonts: testFonts).engine
            #expect(try await big(edit) == Self.columns.map { $0 == old ? new : $0 })
            let changed = try await find(edit, new), b = try await edit.render(page: 0, scale: 1).image
            #expect(pixelsChanged(a, b, outside: element.bounds.union(changed.bounds).insetBy(dx: -2, dy: -2), scale: 1) == 0)
            // Se guarda y se vuelve a abrir.
            let saved = try await PDFEngine(data: edit.export(pages: [0]))
            #expect(try await big(saved).contains(new))
        }
        var format = TextFormat(of: try await find(engine, "踵"))
        (format.size, format.isBold) = (12, true)
        let styled = try await engine.formatting(try await find(engine, "踵"), page: 0, as: format, fonts: testFonts)
        #expect(styled.element.kind == .text("踵の堅き、犬」") && styled.element.isBold)
        for vertical in [true, false] {
            let text = "猫「鰯」と、（犬）"
            let added = try await engine.addingText(NewText(text: text, style: .init(), origin: CGPoint(x: 30, y: 40), isVertical: vertical), page: 0, fonts: testFonts).engine
            let all = try await lines(added).map(\.text)
            #expect(all.contains(text), "\(all)")
        }
    }

    /// Censurar una palabra quita también su lectura, y nada de las columnas vecinas.
    @Test(arguments: [0, 90, 180, 270]) func redactsWithTheReading(rotate: Int) async throws {
        let engine = try await PDFEngine(data: turned(rotate: rotate))
        for (phrase, left, readings) in [("踵の", "堅き、犬」", ["よ"]), ("と踵", "の堅き、犬」", ["よ"]), ("堅き", "踵の、犬」", ["よ", "かかと"]), ("余", "は「猫」と", ["かかと"])] {
            let match = try #require(try await engine.text(page: 0).matches(of: phrase).first)
            let span = TextSpan(ranges: [match], boxes: try await engine.boxes(of: [match], page: 0)[0])
            let result = try await PDFEngine(data: engine.redacting(.text(span), page: 0).engine.export(pages: [0])), all = try await lines(result)
            let rest = all.filter { $0.element.fontSize > 10 }.map(\.text).joined()
            #expect(rest.count == Self.columns.joined().count - phrase.count && all.map(\.text).joined().filter { left.contains($0) }.count >= left.count, "\(phrase): \(all.map(\.text))")
            #expect(Set(all.filter { $0.element.fontSize < 10 }.map(\.text)) == Set(readings), "\(phrase): \(all.map(\.text))")
        }
    }

    /// InDesign: el título se dibuja dos veces, contorno y relleno, y PDFium da la segunda copia sin letras. Al borrarlo o cambiarlo no debe quedar ninguna.
    @Test func changesBothCopies() async throws {
        let title = "<7D9A3051305F652F63F4> Tj"
        let engine = try await PDFEngine(data: downward("BT /F 20 Tf 2 Tr 1 0 0 1 100 230 Tm \(title) 0 Tr 1 0 0 1 100 230 Tm \(title) ET BT /F 16 Tf 1 0 0 1 200 230 Tm <732B> Tj ET"))
        let old = try await find(engine, "続けた支援"), a = try await engine.render(page: 0, scale: 1).image
        #expect(try await lines(engine).map(\.text).sorted() == ["猫", "続けた支援"].sorted() && old.objects.count == 2)
        let deleted = try await engine.deleting(old, page: 0), empty = try await deleted.render(page: 0, scale: 1).image
        let left = try await lines(deleted).map(\.text), saved = letters(try await deleted.export(pages: [0]))
        #expect(left == ["猫"] && !saved.contains("支"))
        let area = old.bounds.insetBy(dx: 2, dy: 2)
        for x in stride(from: area.minX, to: area.maxX, by: 2) { for y in stride(from: area.minY, to: area.maxY, by: 2) { #expect(pixel(empty, Int(x), Int(y))[0] > 250) } }
        #expect(pixelsChanged(a, empty, outside: old.bounds.insetBy(dx: -2, dy: -2), scale: 1) == 0)
        let edited = try await engine.replacingText(of: old, page: 0, with: "続けた犬援", fonts: testFonts).engine
        #expect(try await lines(edited).map(\.text).sorted() == ["猫", "続けた犬援"].sorted())
    }

    /// Una página a dos alturas: el punto que cuelga no une una columna con la de debajo, y el hueco entre dos nombres se conserva.
    @Test func keepsTiersAndGapsApart() async throws {
        func one(_ code: String, _ x: Int, _ y: Int) -> String { "1 0 0 1 \(x) \(y) Tm <\(code)> Tj " }
        let engine = try await PDFEngine(data: downward("BT /F 16 Tf " + one("732B304C5C45308B3002", 200, 240) + one("72AC3082", 200, 144) + one("9234672851A8", 100, 240) + one("6A4B672C", 100, 176) + "ET"))
        let read = try await lines(engine).map(\.text)
        #expect(Set(read) == ["猫が居る。", "犬も", "鈴木冨 橋本"], "\(read)")
        let names = try await find(engine, "鈴木冨")
        var format = TextFormat(of: names)
        format.isBold = true
        #expect(try await engine.formatting(names, page: 0, as: format, fonts: testFonts).element.kind == .text("鈴木冨 橋本"))
    }

    /// LaTeX usa los signos que Unicode reserva para el texto vertical.
    @Test func readsVerticalForms() async throws {
        func one(_ code: String, _ y: Int) -> String { "1 0 0 1 100 \(y) Tm <\(code)> Tj " }
        let engine = try await PDFEngine(data: downward("BT /F 16 Tf " + one("732B", 200) + one("FE12", 184) + one("72AC", 168) + "ET"))
        #expect(try await lines(engine).map(\.text) == ["猫。犬"])
        #expect(try await engine.text(page: 0).matches(of: "猫。犬").count == 1)
    }
}

@MainActor @Suite struct VerticalModelTests {
    /// Sigue al texto cercano hasta que se elige, y lo elegido se recuerda.
    @Test func remembersTheDirection() async throws {
        let name = "PDFSimpleTests." + UUID().uuidString, settings = try #require(UserDefaults(suiteName: name)), file = try tempFile(quartz(), "縦.pdf")
        defer { settings.removePersistentDomain(forName: name) }
        let model = EditorModel(fonts: testFonts)
        model.rememberStyle(in: settings)
        await model.open(file)
        #expect(!model.isVerticalText)
        await model.startPlacingText()
        let elements = try await model.document?.elements(0)
        #expect(model.placeText(at: CGPoint(x: 60, y: 60), in: elements) == 0 && model.isVerticalText && model.offersVerticalText && model.newTextStyle.family == .times)
        await model.addText(NewText(text: "追記", style: model.newTextStyle, origin: CGPoint(x: 60, y: 60)), page: 0)
        #expect(model.errorMessage == nil && model.selection?.element.kind == .text("追記") && model.selection?.element.isVertical == true)
        model.chooseVertical(false)
        await model.startPlacingText()
        _ = model.placeText(at: CGPoint(x: 60, y: 60), in: elements)
        #expect(!model.isVerticalText)
        let next = EditorModel()
        next.rememberStyle(in: settings)
        next.chooseVertical(true)
        let last = EditorModel()
        last.rememberStyle(in: settings)
        #expect(last.isVerticalText)
        last.followNearbyStyle()
        #expect(!last.isVerticalText && settings.object(forKey: "NewTextIsVertical") == nil)
    }
}
