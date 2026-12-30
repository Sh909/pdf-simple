import CoreGraphics
import Foundation
import PDFKit
import SwiftUI
import Testing
@testable import PDFEngine
@testable import PDFSimple

private let form = "/Type/XObject/Subtype/Form"
private let courier = "/Font<</F<</Type/Font/Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>>>"

/// Una página con un solo contenido, en la que el objeto 5 y los siguientes son los grupos.
private func onePage(_ content: String, resources: String = "/XObject<</G 5 0 R>>", page: String = "", rotate: Int = 0, more: [String]) -> Data {
    rawPDF(["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)/Resources<<\(resources)>>\(page)>>", rawStream(content)] + more)
}
private func texts(_ engine: PDFEngine, page: Int = 0) async throws -> [String] {
    try await engine.elements(page: page).items.compactMap { if case .text(let t) = $0.kind { t } else { nil } }.sorted()
}
private func groups(_ engine: PDFEngine, page: Int = 0) async throws -> [PageElement] { try await engine.elements(page: page).items.filter { $0.kind == .group } }
private func find(_ engine: PDFEngine, _ text: String, page: Int = 0) async throws -> PageElement {
    let all = try await engine.elements(page: page).items
    return try #require(all.first { $0.kind == .text(text) }, "\(all.map(\.kind))")
}
/// La página dibujada por el sistema: otro motor, para comprobar que no es cosa de PDFium.
private func system(_ data: Data, page: Int = 0) throws -> CGImage {
    let document = try #require(PDFDocument(data: data)), page = try #require(document.page(at: page)), size = page.bounds(for: .cropBox).size, turned = page.rotation % 180 != 0
    let w = Int((turned ? size.height : size.width) * 2), h = Int((turned ? size.width : size.height) * 2)
    let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: w, height: h)); context.scaleBy(x: 2, y: 2)
    withExtendedLifetime(document) { page.draw(with: .cropBox, to: context) }
    return context.makeImage()!
}
/// Desagrupa, guarda, vuelve a abrir la copia y comprueba que se ve igual con los dos motores.
private func open(_ engine: PDFEngine, _ group: PageElement? = nil, page: Int = 0) async throws -> PDFEngine {
    let all = Array(engine.pageSizes.indices), chosen = if let group { group } else { try #require(try await groups(engine, page: page).first) }
    let data = try await engine.ungrouping(chosen, page: page).export(pages: all), result = try await PDFEngine(data: data, password: engine.password)
    let a = try await engine.render(page: page, scale: 2).image, b = try await result.render(page: page, scale: 2).image
    #expect(PDFEngine.differs(a, b) < 0.0001)
    if engine.password == nil { #expect(PDFEngine.differs(try system(try await engine.export(pages: all), page: page), try system(data, page: page)) < 0.0001) }
    return result
}

@Suite struct GroupTests {
    /// Dentro hay otra fuente con el mismo nombre, un motivo, un recorte, otro grupo sin recursos propios y un nivel de más y otro de menos.
    @Test(arguments: [0, 90]) func opensAGroup(rotate: Int) async throws {
        let pattern = rawStream("0 0.6 0.2 rg 0 0 5 5 re f", "/Type/Pattern/PatternType 1/PaintType 1/TilingType 1/BBox[0 0 10 10]/XStep 10/YStep 10/Matrix[1 0 0 1 3 2]/Resources<<>>")
        let data = onePage("BT /F 20 Tf 10 10 Td (pagina) Tj ET 0.9 0 0 rg q 0.8 0.1 -0.1 0.8 30 20 cm /G Do Q 200 10 20 20 re f",
            resources: "\(helvetica)/XObject<</G 5 0 R>>", rotate: rotate, more: [
                rawStream("Q BT /F 20 Tf 10 150 Td (dentro) Tj ET /Pattern cs /P scn 120 90 60 50 re f 0 0 1 rg /N Do q 0.5 0 0 0.5 0 0 cm BT /F 20 Tf 20 60 Td (final) Tj",
                          "\(form)/BBox[0 0 210 200]/Matrix[1 0 0 1 5 -5]/Resources<<\(courier)/Pattern<</P 6 0 R>>/XObject<</N 7 0 R>>>>"),
                pattern, rawStream("BT /F 12 Tf 10 100 Td (anidado muy largo que se corta) Tj ET", "\(form)/BBox[0 0 120 200]"),
            ])
        let engine = try await PDFEngine(data: data)
        #expect(try await texts(engine) == ["pagina"])
        let done = try await open(engine), found = try await done.elements(page: 0)
        #expect(found.isEditable && !found.items.contains { $0.kind == .group })
        #expect(try await texts(done) == ["anidado muy largo que se corta", "dentro", "final", "pagina"])
        // Lo que sale se edita como lo demás.
        let word = try await find(done, "dentro"), edited = try await done.replacingText(of: word, page: 0, with: "fuera", fonts: testFonts).engine
        #expect(try await texts(edited).contains("fuera"))
        let a = try await done.render(page: 0, scale: 2).image, b = try await edited.render(page: 0, scale: 2).image
        #expect(pixelsChanged(a, b, outside: word.bounds, scale: 2) == 0)
    }

    /// Un grupo que usan dos páginas se abre solo en una. Lo que se borra después no queda en el archivo si nadie más lo dibuja.
    @Test func deletedTextLeavesNothing() async throws {
        func document(_ second: String) -> Data {
            rawPDF([
                "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 200]/Resources<<\(helvetica)/XObject<</G 6 0 R>>>>>>",
                "<</Type/Page/Parent 2 0 R/Contents 5 0 R>>", "<</Type/Page/Parent 2 0 R/Contents 7 0 R>>", rawStream("/G Do"),
                rawStream("BT /F 20 Tf 10 150 Td (SECRETO) Tj 0 -40 Td (queda) Tj ET", "\(form)/BBox[0 0 300 200]/Resources<<\(helvetica)>>"), rawStream(second),
            ])
        }
        for (second, isShared) in [("BT /F 20 Tf 10 10 Td (otra) Tj ET", false), ("/G Do", true)] {
            let done = try await open(PDFEngine(data: document(second))), deleted = try await done.deleting(find(done, "SECRETO"), page: 0)
            let all = everything(in: try await deleted.export(pages: [0, 1]))
            #expect(try await texts(deleted) == ["queda"])
            #expect(all.contains("SECRETO") == isShared && all.contains("queda"))
            #expect(try await groups(deleted, page: 1).count == (isShared ? 1 : 0))
        }
    }

    /// La estructura de accesibilidad pasa a citar la página, con números que no chocan, y se limpia al borrar el texto.
    @Test func keepsTheStructure() async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R/MarkInfo<</Marked true>>/StructTreeRoot 7 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/StructParents 0/Resources<<\(helvetica)/XObject<</G 5 0 R/H 6 0 R>>>>>>",
            rawStream("/P <</MCID 0>> BDC BT /F 20 Tf 10 10 Td (pagina) Tj ET EMC /G Do /H Do"),
            rawStream("/P <</MCID 0>> BDC BT /F 20 Tf 10 150 Td (SECRETO) Tj ET EMC /P /M BDC BT /F 20 Tf 10 100 Td (queda) Tj ET EMC",
                      "\(form)/BBox[0 0 300 200]/StructParents 1/Resources<<\(helvetica)/Properties<</M<</MCID 1>>>>>>"),
            rawStream("BT /F 20 Tf 150 100 Td (figura) Tj ET", "\(form)/BBox[0 0 300 200]/StructParent 2/Resources<<\(helvetica)>>"),
            "<</Type/StructTreeRoot/K[8 0 R 9 0 R 10 0 R 11 0 R]/ParentTree<</Nums[0[8 0 R]1[9 0 R 10 0 R]2 11 0 R]>>/ParentTreeNextKey 3>>",
            "<</Type/StructElem/S/P/P 7 0 R/Pg 3 0 R/K 0/ActualText(pagina-actual)>>",
            "<</Type/StructElem/S/P/P 7 0 R/K<</Type/MCR/Pg 3 0 R/Stm 5 0 R/MCID 0>>/ActualText(SECRETO-actual)>>",
            "<</Type/StructElem/S/P/P 7 0 R/K[<</Type/MCR/Pg 3 0 R/Stm 5 0 R/MCID 1>>]/ActualText(queda-actual)>>",
            "<</Type/StructElem/S/Figure/P 7 0 R/K<</Type/OBJR/Pg 3 0 R/Obj 6 0 R>>/Alt(figura-actual)>>",
        ]))
        var done = try await open(engine)
        done = try await open(done)
        let before = everything(in: try await done.export(pages: [0]))
        for kept in ["pagina-actual", "SECRETO-actual", "queda-actual", "figura-actual"] { #expect(before.contains(kept), "\(kept)") }
        #expect(!before.contains("/Stm") && !before.contains("/OBJR") && before.components(separatedBy: "/MCR").count == 4)
        for number in 1...3 { #expect(before.contains("MCID \(number)"), "\(number)") }
        let after = everything(in: try await done.deleting(find(done, "SECRETO"), page: 0).export(pages: [0]))
        #expect(!after.contains("SECRETO") && after.contains("queda-actual") && after.contains("pagina-actual") && after.contains("figura-actual"))
    }

    /// Un grupo transparente solo se abre si se ve igual dibujado directamente.
    @Test func transparency() async throws {
        let inside = "/M gs 0 0.7 0.9 rg 20 40 120 100 re f BT /F 20 Tf 30 80 Td (dentro) Tj ET"
        func document(_ content: String, group: String, isolated: Bool = true) -> Data {
            onePage(content, resources: "/XObject<</G 5 0 R>>/ExtGState<</H<</ca 0.5>>>>", page: "/Group<</S/Transparency/CS/DeviceRGB>>", more: [
                rawStream(inside, "\(form)/BBox[0 0 300 200]/Group<</S/Transparency/CS/DeviceRGB/I \(isolated)\(group)>>/Resources<<\(helvetica)/ExtGState<</M<</BM/Multiply>>>>>>"),
            ])
        }
        // Sobre un fondo blanco, mezclar aparte o en la página da lo mismo.
        for content in ["/G Do", "1 g 0 0 300 200 re f 0 g /G Do", "0 0 0 0 k 0 0 300 200 re f q /G Do Q"] {
            #expect(try await texts(open(PDFEngine(data: document(content, group: "")))) == ["dentro"])
        }
        // Sobre otro color, Vista Previa lo dibuja como aislado aunque no lo sea.
        let yellow = "1 0.8 0 rg 0 0 100 200 re f /G Do"
        for (content, group, isolated) in [(yellow, "", true), (yellow, "", false), ("/H gs /G Do", "", true), ("/G Do", "/K true", true)] {
            let engine = try await PDFEngine(data: document(content, group: group, isolated: isolated)), found = try #require(try await groups(engine).first)
            await #expect(throws: PDFError.cannotUngroup) { try await engine.ungrouping(found, page: 0) }
        }
    }

    /// Sin desagrupar, el texto de un grupo se busca, se señala y se censura, también en columnas y con el grupo cambiado de tamaño.
    @Test(arguments: [0, 90]) func searchesInside(rotate: Int) async throws {
        func hex(_ s: String) -> String { "<" + s.utf16.map { String(format: "%04x", $0) }.joined() + ">" }
        let font = "/Font<</F 6 0 R>>"
        // «ねこ», en pequeño a la derecha de 猫, es su lectura.
        let inside = "BT /F 32 Tf 400 460 Td \(hex("吾輩は猫である。")) Tj -48 0 Td \(hex("名前はまだ無い。")) Tj ET BT /F 16 Tf 424 364 Td \(hex("ねこ")) Tj ET BT /H 40 Tf 40 60 Td (suelto) Tj ET"
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 260]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)/Resources<<\(font)/XObject<</G 5 0 R>>>>>>",
            rawStream("BT /F 16 Tf 250 230 Td \(hex("外の文章")) Tj ET q 0.5 0 0 0.5 0 0 cm /G Do Q"),
            rawStream(inside, "\(form)/BBox[0 0 600 520]/Resources<</Font<</F 6 0 R/H 9 0 R>>>>"),
            "<</Type/Font/Subtype/Type0/BaseFont/HiraMinProN-W3/Encoding/UniJIS-UTF16-V/DescendantFonts[7 0 R]>>",
            "<</Type/Font/Subtype/CIDFontType0/BaseFont/HiraMinProN-W3/CIDSystemInfo<</Registry(Adobe)/Ordering(Japan1)/Supplement 6>>/FontDescriptor 8 0 R/DW 1000>>",
            "<</Type/FontDescriptor/FontName/HiraMinProN-W3/Flags 6/FontBBox[0 -120 1000 880]/ItalicAngle 0/Ascent 880/Descent -120/CapHeight 700/StemV 80>>",
            "<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>",
        ]))
        #expect(try await groups(engine).count == 1)
        let opened = try await open(engine), text = try await engine.text(page: 0), other = try await opened.text(page: 0)
        // La frase sigue en la columna de al lado.
        for (query, count) in [("外の文章", 1), ("猫である。名前は", 2), ("suelto", 1)] {
            let match = try #require(text.matches(of: query).first, "\(query)"), same = try #require(other.matches(of: query).first)
            let boxes = try await engine.boxes(of: [match], page: 0)[0], expected = try await opened.boxes(of: [same], page: 0)[0]
            #expect(boxes.count == count && zip(boxes, expected).allSatisfy { a, b in abs(a.minX - b.minX) < 0.1 && abs(a.minY - b.minY) < 0.1 && abs(a.maxX - b.maxX) < 0.1 && abs(a.maxY - b.maxY) < 0.1 }, "\(query) \(boxes) \(expected)")
        }
        let cat = try #require(text.matches(of: "猫").first), span = TextSpan(ranges: [cat], boxes: try await engine.boxes(of: [cat], page: 0)[0])
        let left = try await engine.redacting(.text(span), page: 0).engine.plainText(page: 0).filter { !$0.isWhitespace }
        #expect(!left.contains("猫") && !left.contains("ね") && !left.contains("こ"), "\(left)")
        for kept in ["外の文章", "吾輩は", "である。", "名前はまだ無い。", "suelto"] { #expect(left.contains(kept), "\(kept): \(left)") }
    }

    /// Un resultado de la búsqueda lleva a su línea, esté en la página o en uno de varios grupos con el mismo texto.
    @Test(arguments: [0, 90]) func opensTheLineOfAResult(rotate: Int) async throws {
        func group(_ text: String, _ more: String = "") -> String { rawStream("BT /F 20 Tf 10 20 Td (\(text)) Tj ET \(more)", "\(form)/BBox[0 0 280 60]/Resources<<\(helvetica)/XObject<</N 7 0 R>>>>") }
        let engine = try await PDFEngine(data: onePage("0 0 5 5 re f q 1 0 0 1 0 130 cm /D Do /G Do Q BT /F 20 Tf 10 110 Td (total suelto) Tj ET q 1 0 0 1 0 20 cm /H Do Q",
            resources: "\(helvetica)/XObject<</G 5 0 R/H 6 0 R/D 8 0 R>>", rotate: rotate,
            more: [group("total uno"), group("total dos", "/N Do"), rawStream("BT /F 10 Tf 150 45 Td (anidado) Tj ET", "\(form)/BBox[0 0 280 60]/Resources<<\(helvetica)>>"),
                   rawStream("0 0 280 60 re S", "\(form)/BBox[0 0 280 60]")]))
        let text = try await engine.text(page: 0), found = text.matches(of: "total")
        #expect(found.count == 3)
        // Con la página girada, PDFium da las líneas en otro orden: cuál es cada una lo dice su principio.
        for line in ["total uno", "total suelto", "total dos", "anidado"] {
            let start = try #require(text.matches(of: line).first).lowerBound, match = try #require((found + text.matches(of: "anidado")).first { $0.lowerBound == start })
            let opened = try #require(try await engine.openingText(of: match, page: 0))
            #expect(opened.element.kind == .text(line) && opened.element.isEditable && ((opened.group?.engine ?? engine) === engine) == (line == "total suelto"))
            let data = try await (opened.group?.engine ?? engine).replacingText(of: opened.element, page: 0, with: "nuevo", fonts: testFonts).engine.export(pages: [0])
            let copy = try #require(PDFDocument(data: data)?.string)
            #expect(copy.contains("nuevo") && !copy.contains(line))
        }
        // Tocando en un grupo: donde hay texto y donde no.
        let one = try #require(text.matches(of: "total uno").first), first = try #require(try await engine.openingText(of: one, page: 0)), box = first.element.bounds, center = CGPoint(x: box.midX, y: box.midY)
        let all = try await groups(engine)
        var kinds: [PageElement.Kind?] = []
        for one in all { kinds.append(try? await engine.openingPart(at: center, in: one, page: 0)?.element.kind) }
        #expect(kinds.contains(.text("total uno")))
        for one in all { #expect(try await engine.openingPart(at: CGPoint(x: 1, y: 1), in: one, page: 0) == nil) }
    }

    @Test func drawingsAndPasswords() async throws {
        let drawing = try await PDFEngine(data: onePage("/G Do", more: [rawStream("0 0 50 50 re f", "\(form)/BBox[0 0 300 200]")])), found = try #require(try await groups(drawing).first)
        await #expect(throws: PDFError.onlyDrawings) { try await drawing.ungrouping(found, page: 0) }

        // Protegido y con una imagen: sigue protegido, y la imagen se puede mover.
        let image = rawStream("IMAGENSECRETA16!", "/Type/XObject/Subtype/Image/Width 4/Height 4/BitsPerComponent 8/ColorSpace/DeviceGray")
        let plain = try await PDFEngine(data: onePage("q 1 0 0 1 20 20 cm /G Do Q", more: [rawStream("q 60 0 0 40 10 10 cm /I Do Q", "\(form)/BBox[0 0 100 100]/Resources<</XObject<</I 6 0 R>>>>"), image]))
        let locked = try await PDFEngine(data: plain.export(pages: [0], options: CopyOptions(protection: .password("clave"))), password: "clave"), done = try await open(locked)
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: await done.export(pages: [0])) }
        let item = try #require(try await done.elements(page: 0).items.first)
        #expect(item.kind == .image && item.isEditable)
        let moved = try await done.moving(item, page: 0, to: item.bounds.offsetBy(dx: 90, dy: -60)), place = try #require(try await moved.elements(page: 0).items.first)
        #expect(abs(place.bounds.minX - item.bounds.minX - 90) < 0.1 && abs(place.bounds.minY - item.bounds.minY + 60) < 0.1)
    }
}

@MainActor @Suite struct GroupModelTests {
    @Test func ungroupsAndUndoes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), file = folder.appendingPathComponent("grupo.pdf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try onePage("/G Do", more: [rawStream("BT /F 20 Tf 10 150 Td (dentro) Tj ET", "\(form)/BBox[0 0 300 200]/Resources<<\(helvetica)>>")]).write(to: file)
        let model = EditorModel()
        await model.open(file)
        #expect(!model.canUngroup)
        let group = try #require(try await model.document?.elements(0).items.first)
        model.select(group)
        #expect(model.canUngroup && !model.canDeleteSelection && model.selectionNotice != nil)
        await model.ungroupSelection()
        #expect(model.errorMessage == nil && model.hint != nil && model.selection == nil && model.hasUnsavedChanges)
        let word = try #require(try await model.document?.elements(0).items.first)
        #expect(word.kind == .text("dentro") && word.isEditable)
        model.undo()
        #expect(try await model.document?.elements(0).items.map(\.kind) == [.group])

        #if os(macOS)
        let view = PageView(model: model)
        view.setFrameSize(CGSize(width: 300, height: 200))
        view.elements = try await model.document?.elements(0)
        let child = try #require((view.accessibilityChildren() as? [ElementAccessibility])?.first)
        #expect(child.accessibilityCustomActions()?.map(\.name) == ["Desagrupar"])
        #endif
    }

    /// Hace de página: recibe la línea que hay que abrir.
    private final class Area: PageArea {
        var visiblePage = CGRect(x: 0, y: 0, width: 300, height: 200), opened: [EditorModel.Selection] = []
        func edit(_ selection: EditorModel.Selection) { opened.append(selection) }
    }
    private final class Writing: TextEditorSession {
        let entry: TextEntry
        var isEnded = false
        init(_ selection: EditorModel.Selection, _ text: String) { entry = .replace(selection, with: text) }
        func end() -> TextEntry { isEnded = true; return entry }
    }

    /// Cambiar un resultado que está en un grupo es un solo paso; cancelar o no cambiar nada no toca el documento.
    @Test func editsAResultInsideAGroup() async throws {
        let model = EditorModel(fonts: testFonts), area = Area(), file = try tempFile(onePage("/G Do BT /F 20 Tf 10 50 Td (suelto) Tj ET", resources: "\(helvetica)/XObject<</G 5 0 R>>",
            more: [rawStream("BT /F 20 Tf 10 150 Td (dentro) Tj 0 -40 Td (tambien) Tj ET 0 0 4 4 re f", "\(form)/BBox[0 0 300 200]/Resources<<\(helvetica)>>")]), "grupo.pdf")
        model.pageArea = area
        await model.open(file)
        func search(_ text: String) async throws {
            await model.startSearch()
            model.search.query = text
            for _ in 0..<500 where model.search.isRunning || model.search.currentResult == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        func kinds() async throws -> [PageElement.Kind] { try await model.document?.elements(0).items.map(\.kind) ?? [] }
        #expect(!model.canEditResult)
        try await search("dentro")
        #expect(model.canEditResult)
        // Cancelar, o dejarlo igual.
        for cancel in [true, false] {
            await model.editResult()
            let last = area.opened.popLast(), line = try #require(last)
            #expect(line.element.kind == .text("dentro") && model.selection == line && line.group != nil && !model.hasUnsavedChanges)
            // El modelo no retiene el campo: en la app lo hace la página.
            let field = Writing(line, cancel ? "otra cosa" : "dentro")
            model.beginTextEditing(field)
            await model.finishTextEditing(cancel: cancel)
            #expect(field.isEnded)
            #expect(!model.hasUnsavedChanges && !model.canUndo && model.errorMessage == nil)
        }
        #expect(try await kinds().contains(.group))
        await model.editResult()
        let last = area.opened.popLast()
        let field = Writing(try #require(last), "fuera")
        model.beginTextEditing(field)
        await model.finishTextEditing()
        #expect(field.isEnded)
        #expect(try await kinds() == [.text("fuera"), .text("tambien"), .text("suelto")] && model.errorMessage == nil && model.hint != nil)
        #expect(await model.saveCopy(in: file.deletingLastPathComponent()))
        let copy = try #require(PDFDocument(url: file.deletingLastPathComponent().appendingPathComponent("grupo - editado.pdf"))?.string)
        #expect(copy.contains("fuera") && copy.contains("tambien") && !copy.contains("dentro"))
        // De una vez se deshace todo.
        model.undo()
        #expect(try await kinds().contains(.group) && !model.canUndo)

        // Tocando el texto del grupo.
        let group = try #require(try await model.document?.elements(0).items.first { $0.kind == .group })
        model.select(group)
        await model.openPart(at: CGPoint(x: 200, y: 20), editing: true)
        #expect(area.opened.isEmpty && model.selection?.element == group)
        await model.openPart(at: CGPoint(x: 30, y: 85), editing: true)
        #expect(area.opened.last?.element.kind == .text("tambien"))
        await model.finishTextEditing(cancel: true)
        // Un resultado de la propia página queda seleccionado, como con un clic.
        try await search("suelto")
        await model.editResult()
        #expect(area.opened.last?.element.kind == .text("suelto") && model.selection?.element.kind == .text("suelto"))
        await model.setReading(true)
        #expect(!model.canEditResult)
    }

    /// Lo que se hace con una parte de un grupo sin desagruparlo antes: cada cambio es un paso y llega a la copia.
    @Test(arguments: ["mover", "borrar", "formato", "duplicar", "mover imagen", "borrar imagen", "reemplazar", "marcar", "censurar"]) func changesAPart(_ what: String) async throws {
        let pixels = rawStream("IMAGENSECRETA16!", "/Type/XObject/Subtype/Image/Width 4/Height 4/BitsPerComponent 8/ColorSpace/DeviceGray")
        let file = try tempFile(onePage("BT /F 20 Tf 10 20 Td (suelto) Tj ET /G Do", resources: "\(helvetica)/XObject<</G 5 0 R>>",
            more: [rawStream("BT /F 20 Tf 10 150 Td (dentro) Tj 0 -40 Td (tambien) Tj ET q 60 0 0 40 200 100 cm /I Do Q", "\(form)/BBox[0 0 300 200]/Resources<<\(helvetica)/XObject<</I 6 0 R>>>>"), pixels]), "grupo.pdf")
        let model = EditorModel(fonts: testFonts), folder = file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        await model.open(file)
        func items() async throws -> [PageElement] { try await model.document?.elements(0).items ?? [] }
        let before = try await items(), group = try #require(before.first { $0.kind == .group }), loose = try #require(before.first { $0.kind == .text("suelto") })
        let isImage = what.contains("imagen") || what == "reemplazar"
        model.select(group)
        await model.openPart(at: isImage ? CGPoint(x: 230, y: 80) : CGPoint(x: 30, y: 85))
        let part = try #require(model.selection)
        #expect(part.element.kind == (isImage ? .image : .text("tambien")) && part.group != nil && model.canDeleteSelection && model.selectionNotice == nil)
        // Seleccionar no cambia nada, y lo de fuera no necesita el grupo.
        #expect(!model.hasUnsavedChanges && !model.canUndo)
        let shown = try #require(part.group?.elements.items), outside = try #require(shown.first { $0.kind == .text("suelto") })
        model.select(outside)
        #expect(model.selection == EditorModel.Selection(element: loose, page: 0))
        model.select(group)
        await model.openPart(at: CGPoint(x: part.element.bounds.midX, y: part.element.bounds.midY))
        // El grupo ya abierto se aprovecha.
        #expect(model.selection == part)

        var words = ["suelto", "dentro", "tambien"], images = 1
        let target = part.element.bounds.offsetBy(dx: 20, dy: 15)
        func reads(_ box: CGRect?) -> Bool { box.map { abs($0.minX - target.minX) < 0.5 && abs($0.minY - target.minY) < 0.5 } ?? false }
        switch what {
        case "mover", "mover imagen":
            #expect(await model.move(part, to: target))
            #expect(reads(model.selection?.element.bounds) && model.selection?.group == nil && model.selection?.element.kind == part.element.kind)
        case "borrar": await model.deleteSelection(); words.removeLast()
        case "borrar imagen": await model.deleteSelection(); images = 0
        case "formato":
            var format = try #require(model.textFormat)
            format.color = .red
            await model.setTextFormat(format)
            #expect(model.selection?.element.color == [204, 26, 26])
        case "duplicar": #expect(await model.duplicateSelection()); words.append("tambien")
        case "reemplazar":
            #expect(await model.replaceImage(with: picture(.png)))
        case "marcar": await model.startMarking(.highlight)
        default: await model.startRedacting(.text); words.removeLast()
        }
        #expect(model.errorMessage == nil && model.hasUnsavedChanges && model.canUndo && model.tool == .none)
        // Marcar y censurar no necesitan abrir el grupo.
        let keeps = what == "marcar" || what == "censurar"
        #expect(try await items().contains { $0.kind == .group } == keeps)
        #expect(await model.saveCopy(in: folder))
        let url = folder.appendingPathComponent("grupo - editado.pdf"), copy = try await PDFEngine(data: Data(contentsOf: url))
        let text = try #require(PDFDocument(url: url)?.string)
        // PDFKit puede juntar la copia con el original.
        #expect(text.filter { !$0.isWhitespace }.sorted() == words.joined().sorted(), "\(text)")
        let saved = try await copy.elements(page: 0).items
        if !keeps { #expect(saved.filter { $0.kind == .image }.count == images) }
        if what.hasPrefix("mover") { #expect(saved.contains { $0.kind == part.element.kind && reads($0.bounds) }) }
        #expect(try Data(contentsOf: file) != Data(contentsOf: url))
        // De una vez se deshace todo.
        model.undo()
        #expect(try await items() == before && !model.canUndo && model.selection == nil)
    }

    #if os(macOS)
    /// Recorrido por la ventana real: doble clic en un texto del grupo, escribir y terminar; y el botón de la búsqueda.
    @Test(arguments: [0, 90]) func doubleClickEditsTheText(rotate: Int) async throws {
        let model = EditorModel(fonts: testFonts)
        await model.open(try tempFile(onePage("/G Do", rotate: rotate, more: [rawStream("BT /F 20 Tf 10 150 Td (dentro) Tj 0 -40 Td (tambien) Tj ET", "\(form)/BBox[0 0 300 200]/Resources<<\(helvetica)>>")]), "grupo.pdf"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        func canvas(_ view: NSView?) -> PageView? { (view as? PageView) ?? view?.subviews.lazy.compactMap(canvas).first }
        func wait(_ ready: () -> Bool) async throws {
            for _ in 0..<500 where !ready() {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(ready())
        }
        try await wait { canvas(window.contentView)?.elements != nil }
        let page = try #require(canvas(window.contentView)), document = try #require(model.document)
        let match = try #require(try await document.engine.text(page: 0).matches(of: "tambien").first), box = try await document.engine.boxes(of: [match], page: 0)[0][0]
        let spot = page.convert(CGPoint(x: box.midX, y: box.midY), to: nil)
        for clicks in 1...2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: spot, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
                if type == .leftMouseDown { page.mouseDown(with: event) } else { page.mouseUp(with: event) }
            }
        }
        try await wait { page.editor != nil }
        #expect(page.editor?.stringValue == "tambien" && page.editor.map { $0.frame.intersects(box) } == true && !model.hasUnsavedChanges)
        page.editor?.currentEditor()?.string = "cambiado"
        await model.finishTextEditing()
        #expect(try await model.document?.elements(0).items.map(\.kind) == [.text("dentro"), .text("cambiado")] && model.errorMessage == nil)
        model.undo()

        // Un clic elige el grupo; otro, la línea, que se puede arrastrar enseguida.
        try await wait { page.elements?.items.map(\.kind) == [.group] }
        func press(_ type: NSEvent.EventType, _ dx: CGFloat = 0) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: spot.x + dx, y: spot.y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        for _ in 0..<2 {
            let old = page.selected
            page.mouseDown(with: try press(.leftMouseDown))
            page.mouseUp(with: try press(.leftMouseUp))
            try await wait { page.selected != old && !model.isEditing }
        }
        #expect(page.selected?.kind == .text("tambien") && page.elements?.items.count == 2 && page.editor == nil && !model.hasUnsavedChanges)
        let start = try #require(page.selected).bounds
        page.mouseDown(with: try press(.leftMouseDown))
        page.mouseDragged(with: try press(.leftMouseDragged, 40))
        page.mouseUp(with: try press(.leftMouseUp, 40))
        try await wait { model.hasUnsavedChanges && !model.isEditing && page.selected != nil && page.selected?.bounds != start && page.elements != nil }
        #expect(page.selected?.kind == .text("tambien") && page.selected?.bounds.minX ?? 0 > start.minX + 5 && model.errorMessage == nil)
        model.undo()
        // Al dejar de seleccionarla, la página vuelve a enseñar el grupo.
        try await wait { page.elements?.items.map(\.kind) == [.group] }
        page.mouseDown(with: try press(.leftMouseDown))
        try await wait { page.selected?.kind == .group }
        page.mouseDown(with: try press(.leftMouseDown))
        try await wait { model.selection?.group != nil }
        model.select(nil)
        try await wait { page.elements?.items.map(\.kind) == [.group] }

        await model.startSearch()
        model.search.query = "dentro"
        try await wait { model.canEditResult && page.elements?.items.contains { $0.kind == .group } == true }
        await model.editResult()
        #expect(page.editor?.stringValue == "dentro")
        await model.finishTextEditing(cancel: true)
        #expect(page.editor == nil && !model.canUndo)
    }

    /// Con VoiceOver o con el teclado: abrir el grupo, recorrer sus partes, cambiar una y salir.
    @Test func voiceOverReachesTheParts() async throws {
        let model = EditorModel(fonts: testFonts)
        // Dentro queda un dibujo agrupado, que no se ofrece.
        let file = try tempFile(onePage("BT /F 20 Tf 10 180 Td (suelto) Tj ET /G Do", resources: "\(helvetica)/XObject<</G 5 0 R>>",
            more: [rawStream("/N Do BT /F 20 Tf 10 150 Td (dentro) Tj 0 -40 Td (tambien) Tj ET", "\(form)/BBox[0 0 300 200]/Resources<<\(helvetica)/XObject<</N 6 0 R>>>>"), rawStream("0 0 280 60 re S", "\(form)/BBox[0 0 280 60]")]), "grupo.pdf")
        await model.open(file)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        var page: PageView!
        func canvas(_ view: NSView?) -> PageView? { (view as? PageView) ?? view?.subviews.lazy.compactMap(canvas).first }
        func spoken() -> [ElementAccessibility] { page?.accessibilityChildren()?.compactMap { $0 as? ElementAccessibility } ?? [] }
        func names() -> [String] { spoken().map { $0.accessibilityValue() as? String ?? $0.accessibilityLabel() ?? "" } }
        func wait(_ line: Int = #line, _ ready: () -> Bool) async throws {
            for _ in 0..<500 where !ready() {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(ready(), "línea \(line): \(names()) \(String(describing: page?.selected?.kind)) \(model.errorMessage ?? "")")
        }
        try await wait { canvas(window.contentView)?.elements != nil }
        page = canvas(window.contentView)
        func press(_ code: UInt16, _ text: String) throws {
            page.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
        }
        let whole = ["suelto", "Contenido agrupado"], parts = ["suelto", "dentro", "tambien"]
        #expect(Set(names()) == Set(whole))
        let group = try #require(spoken().first { $0.element.kind == .group })
        #expect(group.accessibilityHelp() == "Pulsa para recorrer sus partes." && group.accessibilityPerformPress())
        try await wait { names() == parts && page.selected != nil }
        #expect(page.selected?.kind == .text("dentro") && (page.accessibilityFocusedUIElement as? ElementAccessibility)?.element == page.selected)
        #expect(!model.hasUnsavedChanges && model.errorMessage == nil)
        // Tab pasa a la parte siguiente sin cerrar el grupo.
        try press(48, "\t")
        try await wait { page.selected?.kind == .text("tambien") }
        #expect(names() == parts)
        try press(53, "\u{1b}")
        try await wait { Set(names()) == Set(whole) }
        // Lo mismo con Intro.
        model.select(try #require(spoken().first { $0.element.kind == .group }).element)
        try await wait { page.selected?.kind == .group }
        try press(36, "\r")
        try await wait { names() == parts && page.selected?.kind == .text("dentro") }
        let remove = try #require(spoken().last?.accessibilityCustomActions()?.last)
        #expect(remove.name == "Borrar" && remove.handler?() == true)
        try await wait { model.canUndo && !model.isEditing && !names().isEmpty && !names().contains("tambien") }
        // El dibujo que sigue agrupado ya es un elemento más de la página.
        #expect(Set(names()) == ["suelto", "dentro", "Contenido agrupado"] && model.errorMessage == nil)
        model.undo()
        try await wait { Set(names()) == Set(whole) }
        #expect(!model.canUndo)
    }
    #endif

    @Test func explainsWhatItCannotOpen() async throws {
        let model = EditorModel(), file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        try onePage("/G Do", more: [rawStream("0 0 50 50 re f", "\(form)/BBox[0 0 300 200]")]).write(to: file)
        await model.open(file)
        model.select(try #require(try await model.document?.elements(0).items.first))
        await model.ungroupSelection()
        #expect(model.errorTitle == "No se ha podido desagrupar" && model.errorMessage?.contains("solo contiene dibujos") == true && !model.hasUnsavedChanges)
        model.errorMessage = nil
        await model.openGroup(try #require(try await model.document?.elements(0).items.first))
        #expect(model.errorTitle == "No se ha podido desagrupar" && model.errorMessage?.contains("solo contiene dibujos") == true && model.selection?.group == nil)
    }
}

/// Documentos reales: el aspecto no cambia y lo que sale se puede borrar.
@Suite struct GroupSampleTests {
    @Test(arguments: sampleFiles) func realDocuments(file: URL) async throws {
        let engine = try await PDFEngine(data: Data(contentsOf: file)), count = engine.pageSizes.count, clock = ContinuousClock()
        var opened = 0, searched = 0, moved = 0, marked = 0, kept = 0, drawings = 0, refused = 0, problems: [String] = [], slowest = Duration.zero
        for page in stride(from: 0, to: count, by: max(1, count / 40)) where opened < 8 {
            let before = try await texts(engine, page: page)
            for group in try await groups(engine, page: page).prefix(2) {
                do {
                    var done: PDFEngine!
                    slowest = max(slowest, try await clock.measure { done = try await engine.ungrouping(group, page: page) })
                    opened += 1
                    let fresh = try await done.elements(page: page).items.first { if case .text(let t) = $0.kind { !before.contains(t) } else { false } }
                    guard let fresh else { continue }
                    // Lo mismo, llegando desde la búsqueda y sin desagrupar antes.
                    if case .text(let line) = fresh.kind, let word = line.split(whereSeparator: { !$0.isLetter }).first(where: { $0.count > 4 }).map(String.init),
                       let match = try await engine.text(page: page).matches(of: word).first {
                        let found = try await engine.openingText(of: match, page: page)
                        if case .text(let own)? = found?.element.kind, let found, PageText(own.unicodeScalars.map { ($0, 0) }).matches(of: word).count > 0 {
                            _ = try await (found.group?.engine ?? engine).deleting(found.element, page: page)
                            searched += 1
                            if let inside = found.group, inside.group == group {
                                // Llegando con otro clic: se selecciona, se mueve y se sabe qué letras son.
                                let box = found.element.bounds, part = try await engine.openingPart(at: CGPoint(x: box.midX, y: box.midY), in: group, page: page, known: inside)
                                if let part, part.element.isEditable, inside.original(of: part.element) == nil {
                                    let target = part.element.bounds.offsetBy(dx: 3, dy: 3)
                                    _ = try await part.element.kind == .image ? inside.engine.moving(part.element, page: page, to: target) : inside.engine.movingText(part.element, page: page, to: target.origin)
                                    moved += 1
                                } else { problems.append("p\(page) parte") }
                                if try await engine.span(of: found.element, in: inside) != nil { marked += 1 }
                                // Lo que ya estaba suelto se sigue reconociendo.
                                let loose = try await engine.elements(page: page).items.filter { $0 != group }, names = Set(inside.elements.items.compactMap(inside.original).map(\.id))
                                if loose.allSatisfy({ names.contains($0.id) }) { kept += 1 }
                            }
                        } else { problems.append("p\(page) búsqueda «\(word)»: \(String(describing: found?.element.kind))") }
                    }
                    let a = try await done.render(page: page, scale: 1.5).image, b = try await done.deleting(fresh, page: page).render(page: page, scale: 1.5).image
                    if pixelsChanged(a, b, outside: fresh.bounds, scale: 1.5) != 0 { problems.append("p\(page) \(fresh.kind)") }
                } catch PDFError.onlyDrawings { drawings += 1 } catch PDFError.cannotUngroup { refused += 1 } catch { problems.append("p\(page) \(error)") }
            }
        }
        print("MUESTRA GRUPOS \(file.lastPathComponent): abiertos \(opened), por búsqueda \(searched), movidos \(moved), con sus letras \(marked), lo suelto igual \(kept), solo dibujos \(drawings), rechazados \(refused), máx \(slowest), problemas \(problems)")
        #expect(problems.isEmpty)
    }
}

/// Órdenes que llegan mientras otro cambio aún se está aplicando.
@MainActor @Suite struct BusyModelTests {
    private final class Writing: TextEditorSession {
        let entry: TextEntry
        init(_ entry: TextEntry) { self.entry = entry }
        func end() -> TextEntry { entry }
    }

    /// Lo escrito no se pierde, y guardar incluye el cambio que estaba a medias.
    @Test(arguments: ["cambiar", "añadir", "guardar", "extraer", "recuperar"]) func waitsForTheChange(_ what: String) async throws {
        let file = try tempFile(elementsPDF(), "doc.pdf"), folder = file.deletingLastPathComponent(), model = EditorModel(fonts: testFonts)
        defer { try? FileManager.default.removeItem(at: folder) }
        await model.open(file)
        let items = try #require(try await model.document?.elements(0).items), line = try #require(items.first { $0.kind == .text("queda") })
        let other = try #require(items.first { $0.kind == .text("columna") }), span = try #require(try await model.document?.engine.span(of: other, page: 0))
        let entry = what == "cambiar" ? TextEntry.replace(EditorModel.Selection(element: line, page: 0), with: "escrito") : .add(NewText(text: "escrito", style: .init(), origin: CGPoint(x: 60, y: 120)), page: 0)
        let store = RecoveryStore(folder: folder.appending(path: "recuperar"))
        let field = Writing(entry), writes = what == "cambiar" || what == "añadir"
        if writes { model.beginTextEditing(field) }
        let marking = Task { await model.addMark(span, page: 0) }
        while !model.isEditing { await Task.yield() }
        // Cerrar ahora también perdería el cambio.
        #expect(model.isUnresolved)
        switch what {
        case "guardar": #expect(await model.saveCopy(in: folder))
        case "recuperar": await model.keepRecovery(in: store)
        case "extraer": #expect(await model.extractPages(at: 0, in: folder))
        default: await model.finishTextEditing()
        }
        #expect(await marking.value && model.errorMessage == nil)
        let now = try #require(try await model.document?.elements(0).items)
        #expect(now.contains { if case .annotation = $0.kind { true } else { false } })
        if writes { #expect(now.contains { $0.kind == .text("escrito") }) } else {
            let copy = try await PDFEngine(data: what == "recuperar" ? try #require(store.load()?.data) : Data(contentsOf: model.savedCopy ?? file)), saved = try await copy.elements(page: 0).items
            #expect(saved.contains { if case .annotation = $0.kind { true } else { false } })
        }
    }
}
