#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

private let formFields = [
    "/FT/Tx/T(nombre)/TU(Nombre completo)/Rect[20 260 180 280]/DA(/Helv 12 Tf 0 g)/MK<</BC[0]/BG[0.9 1 0.9]>>",
    "/FT/Tx/T(notas)/Ff 4096/Rect[20 200 180 250]/DA(/Helv 0 Tf 0 g)",
    "/FT/Tx/T(codigo)/Ff 16777216/MaxLen 5/Rect[200 260 280 280]/DA(/Cour 0 Tf 0 0 1 rg)",
    "/FT/Btn/T(acepto)/Rect[20 170 34 184]/AS/Off/MK<</BC[0]>>",
    "/FT/Ch/T(pais)/Ff 131072/Opt[[(es)(Espa\\361a)][(fr)(Francia)]]/V(fr)/Rect[200 230 280 250]/DA(/Helv 10 Tf 0 g)",
    "/FT/Ch/T(colores)/Ff 2097152/Opt[(rojo)(verde)(azul)(negro)(blanco)]/I[0]/Rect[200 170 280 215]/DA(/Helv 10 Tf 0 g)",
    "/FT/Tx/T(fijo)/Ff 1/V(no tocar)/Rect[20 140 180 160]/DA(/Helv 12 Tf 0 g)",
    "/FT/Tx/T(clave)/Ff 8192/Rect[20 110 180 130]/DA(/Helv 12 Tf 0 g)",
    "/FT/Tx/T(vertical)/MK<</R 90>>/Rect[250 20 270 120]/DA(/TiRo 12 Tf 0 g)",
    "/Parent 20 0 R/Rect[20 80 34 94]/AS/Off/AP<</N<</uno 21 0 R/Off 22 0 R>>>>",
    "/Parent 20 0 R/Rect[50 80 64 94]/AS/dos/AP<</N<</dos 21 0 R/Off 22 0 R>>>>",
    "/Parent 23 0 R/Rect[20 40 180 60]",
    "/Parent 23 0 R/P 4 0 R/Rect[20 40 180 60]",
]
/// Un campo de cada tipo; «repetido» sale en las dos páginas. Objetos 6 a 18: los campos.
private func formPDF(rotate: Int = 0, extra: String = "") -> Data {
    let annots = (6...17).map { "\($0) 0 R" }.joined(separator: " ")
    return rawPDF([
        "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[\((6...14).map { "\($0) 0 R" }.joined(separator: " ")) 20 0 R 23 0 R]/DR<</Font<</Helv 19 0 R>>>>/DA(/Helv 12 Tf 0 g)/XFA(viejo)\(extra)>>>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 300]>>",
        "<</Type/Page/Parent 2 0 R/Rotate \(rotate)/Contents 5 0 R/Resources<<\(helvetica)>>/Annots[\(annots)]>>",
        "<</Type/Page/Parent 2 0 R/Contents 5 0 R/Resources<<\(helvetica)>>/Annots[18 0 R]>>",
        rawStream("BT /F 10 Tf 20 285 Td (Formulario) Tj ET"),
    ] + formFields.map { "<</Type/Annot/Subtype/Widget/F 4\($0)>>" } + [
        "<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>",
        "<</FT/Btn/Ff 32768/T(opcion)/V/dos/Kids[15 0 R 16 0 R]>>",
        "<</Type/XObject/Subtype/Form/BBox[0 0 14 14]/Length 17>>stream\n0 0 0 rg 3 3 8 8 re f\nendstream".replacingOccurrences(of: "/Length 17", with: "/Length 21"),
        "<</Type/XObject/Subtype/Form/BBox[0 0 14 14]/Length 0>>stream\n\nendstream",
        "<</FT/Tx/T(repetido)/DA(/Helv 12 Tf 0 g)/Kids[17 0 R 18 0 R]>>",
    ])
}
private func field(_ engine: PDFEngine, _ name: String, _ index: Int = 0) async throws -> FormField {
    let all = try await engine.form().fields.filter { $0.name == name }
    return try #require(all.indices.contains(index) ? all[index] : nil)
}
private func fill(_ engine: PDFEngine, _ name: String, _ values: [String], _ index: Int = 0) async throws -> PDFEngine {
    try await engine.filling(try await field(engine, name, index), with: values, fonts: testFonts)
}
/// Lo que lee otro motor, por nombre de campo.
private func widgets(_ data: Data, page: Int = 0) throws -> [String: [PDFAnnotation]] {
    let page = try #require(PDFDocument(data: data)?.page(at: page))
    return Dictionary(grouping: page.annotations.filter { $0.type == "Widget" }) { $0.fieldName ?? "" }
}
private func inked(_ engine: PDFEngine, _ field: FormField) async throws -> CGRect {
    let image = try await engine.render(page: field.page, scale: 3).image
    var box = CGRect.null, area = field.bounds.insetBy(dx: 1.5, dy: 1.5)
    area = CGRect(x: area.minX * 3, y: area.minY * 3, width: area.width * 3, height: area.height * 3)
    for x in Int(area.minX)..<Int(area.maxX) { for y in Int(area.minY)..<Int(area.maxY) where pixel(image, x, y).min()! < 100 {
        box = box.union(CGRect(x: CGFloat(x) / 3, y: CGFloat(y) / 3, width: 1 / 3, height: 1 / 3))
    } }
    return box
}

@Suite struct FormEngineTests {
    @Test func listsWhatCanBeFilled() async throws {
        let engine = try await PDFEngine(data: formPDF()), all = try await engine.form().fields
        #expect(all.map(\.name) == ["nombre", "notas", "codigo", "acepto", "pais", "colores", "fijo", "vertical", "opcion", "opcion", "repetido", "repetido"])
        #expect(all.map(\.kind) == [.text, .text, .text, .check, .choice, .list, .text, .text, .radio, .radio, .text, .text])
        let country = try await field(engine, "pais"), code = try await field(engine, "codigo"), name = try await field(engine, "nombre")
        #expect(country.shownText == "Francia" && country.options.map(\.label) == ["España", "Francia"])
        #expect(code.isComb && code.maxLength == 5 && name.label == "Nombre completo")
        #expect(name.bounds == CGRect(x: 20, y: 20, width: 160, height: 20))
        let fixed = try await field(engine, "fijo"), found = try await engine.elements(page: 0)
        #expect(fixed.isReadOnly && found.field(at: CGPoint(x: fixed.bounds.midX, y: fixed.bounds.midY)) == nil)
        #expect(found.fields.count == 11 && found.field(at: CGPoint(x: 30, y: 30)) == name)
        let plain = try await PDFEngine(data: makePDF()).form().fields
        #expect(plain.isEmpty)
        await #expect(throws: PDFError.self) { try await engine.filling(fixed, with: ["x"], fonts: testFonts) }
    }

    /// Se guarda, se vuelve a abrir y otro motor lee los mismos valores. Nada más cambia en la página.
    @Test(arguments: [0, 90, 180, 270]) func fillsEveryKind(rotate: Int) async throws {
        let original = try await PDFEngine(data: formPDF(rotate: rotate))
        var engine = original
        for (name, values) in [("nombre", ["Íñigo Peña, 5 €"]), ("notas", ["Una nota bastante larga que no cabe en una sola línea\notra"]), ("codigo", ["28013"]),
                               ("acepto", ["Yes"]), ("pais", ["es"]), ("colores", ["verde", "blanco"]), ("vertical", ["hacia arriba"]), ("opcion", ["uno"])] {
            engine = try await fill(engine, name, values)
        }
        let out = try await engine.export(pages: [0, 1]), copy = try await PDFEngine(data: out), kit = try widgets(out)
        #expect(!everything(in: out).contains("/XFA"))
        #expect(kit["nombre"]?.first?.widgetStringValue == "Íñigo Peña, 5 €" && kit["codigo"]?.first?.widgetStringValue == "28013")
        #expect(kit["acepto"]?.first?.buttonWidgetState == .onState)
        #expect(kit["opcion"]?.map(\.buttonWidgetState) == [.onState, .offState])
        let colors = try await field(copy, "colores"), country = try await field(copy, "pais"), one = try await field(copy, "opcion"), two = try await field(copy, "opcion", 1)
        #expect(colors.values == ["verde", "blanco"] && country.shownText == "España" && one.isOn && !two.isOn)
        // Todo queda dibujado y dentro de su recuadro.
        var fields: [FormField] = []
        for name in ["nombre", "notas", "codigo", "acepto", "pais", "colores", "vertical"] { fields.append(try await field(copy, name)) }
        for item in fields where item.name != "codigo" {
            let ink = try await inked(copy, item)
            #expect(!ink.isNull && item.bounds.contains(ink) && max(ink.width, ink.height) > 5, "\(item.name) \(ink)")
        }
        // El texto se lee derecho respecto a la página: en «vertical», a lo largo del recuadro.
        let up = try await inked(copy, try await field(copy, "vertical")), box = try await field(copy, "vertical").bounds
        #expect(box.width > box.height ? up.width > 40 : up.height > 40)
        let before = try await original.render(page: 0, scale: 1).image, after = try await copy.render(page: 0, scale: 1).image
        var outside = 0
        for x in 0..<300 { for y in 0..<300 where !(fields + [one, two]).contains(where: { $0.bounds.insetBy(dx: -1.5, dy: -1.5).contains(CGPoint(x: x, y: y)) }) {
            if pixel(before, x, y) != pixel(after, x, y) { outside += 1 }
        } }
        #expect(outside == 0)
    }

    /// En iPhone y iPad, al ampliar solo se dibuja la parte que se ve.
    @Test(arguments: [0, 90]) func partOfThePageMatchesTheWhole(rotate: Int) async throws {
        let engine = try await fill(try await PDFEngine(data: formPDF(rotate: rotate)), "nombre", ["Ana María"])
        let name = try await field(engine, "nombre"), scale: CGFloat = 4
        let whole = try await engine.render(page: 0, scale: scale).image
        for area in [name.bounds.insetBy(dx: -5, dy: -5), CGRect(x: 10, y: 10, width: 200, height: 150), CGRect(x: 100, y: 120, width: 200, height: 180)] {
            let part = try await engine.render(page: 0, scale: scale, area: area).image
            #expect(part.width == Int((area.width * scale).rounded()) && part.height == Int((area.height * scale).rounded()))
            var different = 0
            for x in stride(from: 0, to: part.width, by: 2) { for y in stride(from: 0, to: part.height, by: 2) {
                let a = pixel(part, x, y), b = pixel(whole, x + Int((area.minX * scale).rounded()), y + Int((area.minY * scale).rounded()))
                if zip(a, b).contains(where: { abs(Int($0) - Int($1)) > 60 }) { different += 1 }
            } }
            #expect(different == 0, "\(area)")
        }
    }

    @Test func sameNameIsTheSameField() async throws {
        let engine = try await PDFEngine(data: formPDF()), result = try await fill(engine, "repetido", ["igual"], 1)
        let pages = try await engine.current(try await field(engine, "repetido"))?.pages
        #expect(pages == [0, 1])
        for i in 0...1 {
            let item = try await field(result, "repetido", i), ink = try await inked(result, item)
            #expect(item.values == ["igual"] && !ink.isNull)
        }
    }

    /// El valor anterior no queda en ninguna parte de la copia.
    @Test func replacingAndClearingLeavesNothingBehind() async throws {
        var engine = try await fill(PDFEngine(data: formPDF()), "nombre", ["SECRETO"])
        let secret = try await engine.export(pages: [0, 1])
        #expect(try widgets(secret)["nombre"]?.first?.widgetStringValue == "SECRETO")
        engine = try await fill(engine, "nombre", [])
        let out = try await engine.export(pages: [0, 1]), text = everything(in: out), item = try await field(engine, "nombre"), ink = try await inked(engine, item)
        let hex = "SECRETO".utf16.map { String(format: "%04x", $0) }.joined()
        #expect(!text.contains("SECRETO") && !text.lowercased().contains(hex) && item.values.isEmpty && ink.isNull)
        var checked = try await fill(engine, "acepto", ["Yes"])
        checked = try await fill(checked, "acepto", [])
        let off = try await field(checked, "acepto"), mark = try await inked(checked, off)
        #expect(!off.isOn && mark.isNull)
    }

    @Test func limitsAndProtection() async throws {
        let engine = try await fill(PDFEngine(data: formPDF()), "codigo", ["1234567"]), code = try await field(engine, "codigo")
        #expect(code.values == ["12345"])
        await #expect(throws: PDFError.missingGlyphs) { try await fill(engine, "nombre", ["漢🐱"]) }
        // En japonés, con una fuente del sistema.
        let japanese = try await fill(engine, "nombre", ["東京 太郎"])
        #expect(try await field(japanese, "nombre").values == ["東京 太郎"])
        #expect(try await !inked(japanese, field(japanese, "nombre")).isNull)
        let calculates = await engine.calculatesFields, other = try await PDFEngine(data: formPDF(extra: "/CO[6 0 R]")).calculatesFields
        #expect(!calculates && other)
        let plain = try #require(PDFDocument(data: formPDF())), url = try tempFile(Data(), "p.pdf")
        #expect(plain.write(to: url, withOptions: [.userPasswordOption: "clave", .ownerPasswordOption: "clave"]))
        let locked = try await fill(PDFEngine(data: Data(contentsOf: url), password: "clave"), "nombre", ["dentro"]).export(pages: [0, 1])
        let kit = try #require(PDFDocument(data: locked))
        #expect(kit.isLocked && kit.unlock(withPassword: "clave"))
        #expect(kit.page(at: 0)?.annotations.first { $0.fieldName == "nombre" }?.widgetStringValue == "dentro")
    }

    @Test func layout() throws {
        let font = try #require(testFonts.subset(for: FontTraits(name: "Helvetica"), text: FieldLayout.unicodes("abcdefghijklmnopqrstuvwxyz ")))
        let widths = Dictionary(uniqueKeysWithValues: zip(font.unicodes, font.widths.map { CGFloat($0) / 1000 }))
        let measure = { (t: [UInt32]) in t.reduce(0) { $0 + (widths[$1] ?? 0) } }
        func rows(_ text: String, _ width: CGFloat) -> [String] {
            FieldLayout.wrap(text, to: width, measure).map { String(String.UnicodeScalarView($0.compactMap(Unicode.Scalar.init))) }
        }
        #expect(rows("uno dos tres", 4) == ["uno dos", "tres"] && rows("a\n\nb", 9) == ["a", "", "b"])
        let long = rows("abcdefghijklmnop", 3)
        #expect(long.count > 1 && long.joined() == "abcdefghijklmnop")
    }
}

@MainActor @Suite struct FormModelTests {
    @Test func fillsInOrderUndoesAndSaves() async throws {
        let original = formPDF(), url = try tempFile(original, "ficha.pdf"), model = EditorModel(fonts: testFonts)
        await model.open(url)
        let engine = try #require(model.document?.engine)
        let name = try await field(engine, "nombre"), accept = try await field(engine, "acepto"), again = try await field(engine, "repetido")
        // Sin esperar entre uno y otro, y con dos clics seguidos en la misma casilla.
        model.fill(name) { _ in ["Ana"] }
        model.fill(accept) { $0.isOn ? [] : [$0.state] }
        model.fill(accept) { $0.isOn ? [] : [$0.state] }
        model.fill(again) { _ in ["dos"] }
        #expect(model.hasUnsavedChanges)
        await model.finishTextEditing()
        #expect(model.pendingFills == 0 && model.errorMessage == nil && model.currentPage == 0 && model.selectedPages == [0])
        let folder = url.deletingLastPathComponent()
        #expect(await model.saveCopy(in: folder))
        let copy = try Data(contentsOf: try #require(model.savedCopy)), kit = try widgets(copy)
        #expect(kit["nombre"]?.first?.widgetStringValue == "Ana" && kit["acepto"]?.first?.buttonWidgetState == .offState && kit["repetido"]?.first?.widgetStringValue == "dos")
        #expect(try Data(contentsOf: url) == original)
        model.undo()
        let undone = try await field(try #require(model.document?.engine), "repetido"), kept = try await field(try #require(model.document?.engine), "nombre")
        #expect(undone.values.isEmpty && kept.values == ["Ana"])
    }

    /// Al borrar una nota, los campos cambian de posición en la página; el que se ve en pantalla sigue valiendo.
    @Test func survivesOtherChangesAndWarnsAboutCalculations() async throws {
        let model = EditorModel(fonts: testFonts)
        await model.open(try tempFile(formPDF(extra: "/CO[6 0 R]"), "ficha.pdf"))
        let old = try await field(try #require(model.document?.engine), "nombre")
        model.goToPage(1)
        model.fill(old) { _ in ["Ana"] }
        await model.finishTextEditing()
        #expect(model.currentPage == 1 && model.hint?.contains("calcula") == true)
        model.fill(old) { $0.values.map { $0 + " Gil" } }
        await model.finishTextEditing()
        let now = try await field(try #require(model.document?.engine), "nombre")
        #expect(now.values == ["Ana Gil"])
    }

    #if os(macOS)
    @Test func tabKeepsTheNextFieldOpen() async throws {
        let model = EditorModel(fonts: testFonts)
        await model.open(try tempFile(formPDF(), "ficha.pdf"))
        let document = try #require(model.document), view = PageScrollView(model: model)
        view.frame = CGRect(x: 0, y: 0, width: 500, height: 500)
        view.show(document, page: 0, label: "", zoom: .fit)
        for _ in 0..<200 where view.pageView.fields.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        view.pageView.activate(try await field(document.engine, "nombre"))
        let first = try #require(view.pageView.fieldEditor)
        first.stringValue = "Ana"
        #expect(first.control(first, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:))))
        let second = try #require(view.pageView.fieldEditor)
        #expect(second !== first && model.isEditingText)
        second.stringValue = "a medias"
        for _ in 0..<200 where model.pendingFills > 0 { try await Task.sleep(for: .milliseconds(20)) }
        // La página ya es otra versión, y se sigue escribiendo.
        view.show(try #require(model.document), page: 0, label: "", zoom: .fit)
        #expect(model.document !== document && view.pageView.fieldEditor === second && second.stringValue == "a medias")
        await model.finishTextEditing()
        let engine = try #require(model.document?.engine), name = try await field(engine, "nombre"), notes = try await field(engine, "notas")
        #expect(name.values == ["Ana"] && notes.values == ["a medias"] && view.pageView.fieldEditor == nil)
    }
    #endif
}

/// Formularios reales: PDF_FORMS=/carpeta. Solo lee la carpeta.
private let realForms: [URL] = ProcessInfo.processInfo.environment["PDF_FORMS"].map { dir in
    ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "pdf" }
} ?? []
@Suite struct RealFormTests {
    @Test(arguments: realForms) func sample(file: URL) async throws {
        var engine = try await PDFEngine(data: Data(contentsOf: file))
        let clock = ContinuousClock(), fields = try await engine.form().fields, usable = fields.filter { !$0.isReadOnly }
        var slowest = Duration.zero, wanted: [String: String] = [:], step = max(1, usable.count / 25), problems: [String] = []
        step += step % 2 == 0 ? 1 : 0
        for item in stride(from: 0, to: usable.count, by: step).map({ usable[$0] }) where wanted[item.name] == nil {
            let value = item.kind == .check || item.kind == .radio ? item.state : item.options.last?.value ?? String("Ñu 12".prefix(item.maxLength > 0 ? item.maxLength : 9))
            slowest = max(slowest, try await clock.measure { engine = try await engine.filling(item, with: [value], fonts: testFonts) })
            wanted[item.name] = value
        }
        let out = try await engine.export(pages: Array(engine.pageSizes.indices)), copy = try await PDFEngine(data: out)
        let kit = try #require(PDFDocument(data: out)), seen = (0..<kit.pageCount).flatMap { kit.page(at: $0)!.annotations }.filter { $0.type == "Widget" }
        for item in try await copy.form().fields { if let value = wanted[item.name] {
            let button = item.kind == .check || item.kind == .radio
            if button ? item.isOn != (item.state == value) : item.values != [value] { problems.append("\(item.name): \(item.values)") }
            if !button, !seen.contains(where: { $0.fieldName == item.name && $0.widgetStringValue == value }) { problems.append("PDFKit \(item.name)") }
        } }
        print("MUESTRA formulario \(file.lastPathComponent): \(fields.count) campos, \(wanted.count) rellenados, máx \(slowest), problemas \(problems)")
        #expect(problems.isEmpty && !wanted.isEmpty)
        if let dir = ProcessInfo.processInfo.environment["PDF_FORMS_OUT"] { try out.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file.lastPathComponent)) }
    }
}
