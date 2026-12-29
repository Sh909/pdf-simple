import CoreGraphics
import Foundation
import PDFKit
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

    @Test func explainsWhatItCannotOpen() async throws {
        let model = EditorModel(), file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        try onePage("/G Do", more: [rawStream("0 0 50 50 re f", "\(form)/BBox[0 0 300 200]")]).write(to: file)
        await model.open(file)
        model.select(try #require(try await model.document?.elements(0).items.first))
        await model.ungroupSelection()
        #expect(model.errorTitle == "No se ha podido desagrupar" && model.errorMessage?.contains("solo contiene dibujos") == true && !model.hasUnsavedChanges)
    }
}

/// Documentos reales: el aspecto no cambia y lo que sale se puede borrar.
@Suite struct GroupSampleTests {
    @Test(arguments: sampleFiles) func realDocuments(file: URL) async throws {
        let engine = try await PDFEngine(data: Data(contentsOf: file)), count = engine.pageSizes.count, clock = ContinuousClock()
        var opened = 0, drawings = 0, refused = 0, problems: [String] = [], slowest = Duration.zero
        for page in stride(from: 0, to: count, by: max(1, count / 40)) where opened < 8 {
            let before = try await texts(engine, page: page)
            for group in try await groups(engine, page: page).prefix(2) {
                do {
                    var done: PDFEngine!
                    slowest = max(slowest, try await clock.measure { done = try await engine.ungrouping(group, page: page) })
                    opened += 1
                    let fresh = try await done.elements(page: page).items.first { if case .text(let t) = $0.kind { !before.contains(t) } else { false } }
                    guard let fresh else { continue }
                    let a = try await done.render(page: page, scale: 1.5).image, b = try await done.deleting(fresh, page: page).render(page: page, scale: 1.5).image
                    if pixelsChanged(a, b, outside: fresh.bounds, scale: 1.5) != 0 { problems.append("p\(page) \(fresh.kind)") }
                } catch PDFError.onlyDrawings { drawings += 1 } catch PDFError.cannotUngroup { refused += 1 } catch { problems.append("p\(page) \(error)") }
            }
        }
        print("MUESTRA GRUPOS \(file.lastPathComponent): abiertos \(opened), solo dibujos \(drawings), rechazados \(refused), máx \(slowest), problemas \(problems)")
        #expect(problems.isEmpty)
    }
}
