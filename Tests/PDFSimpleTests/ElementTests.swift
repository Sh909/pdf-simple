import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// PDF mínimo a partir de sus objetos (el 1 es el catálogo).
func rawPDF(_ objects: [String]) -> Data {
    let body = objects.enumerated().map { "\($0 + 1) 0 obj \($1) endobj" }.joined(separator: "\n")
    return Data("%PDF-1.7\n\(body)\ntrailer <</Root 1 0 R/Size \(objects.count + 1)>>\n".utf8)
}
func rawStream(_ body: String, _ extra: String = "") -> String {
    "<</Length \(body.utf8.count)\(extra)>>stream\n\(body)\nendstream"
}
let helvetica = "/Font<</F<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding/FirstChar 32/LastChar 126/Widths[\(Array(repeating: "500", count: 95).joined(separator: " "))]>>>>"

/// Dos páginas que comparten recursos; la imagen solo se usa en la primera. Texto con alternativas de accesibilidad.
func elementsPDF(rotate: Int = 0) -> Data {
    let content = """
    /P <</MCID 0>> BDC BT /F 20 Tf 10 150 Td (SECRETO) Tj ( uno) Tj 0 -30 Td (queda) Tj ET EMC
    BT /F 20 Tf 150 150 Td (columna) Tj ET
    /Figure <</MCID 1>> BDC q 50 0 0 40 20 20 cm /X Do Q EMC
    """
    return rawPDF([
        "<</Type/Catalog/Pages 2 0 R/MarkInfo<</Marked true>>/StructTreeRoot 8 0 R>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 200]/Resources 6 0 R>>",
        "<</Type/Page/Parent 2 0 R/Contents 5 0 R/StructParents 0/Rotate \(rotate)>>",
        "<</Type/Page/Parent 2 0 R/Contents 12 0 R>>",
        rawStream(content),
        "<<\(helvetica)/XObject<</X 7 0 R>>>>",
        rawStream("IMAGENSECRETA16!", "/Type/XObject/Subtype/Image/Width 4/Height 4/BitsPerComponent 8/ColorSpace/DeviceGray"),
        "<</Type/StructTreeRoot/K[9 0 R 10 0 R]/ParentTree 11 0 R>>",
        "<</Type/StructElem/S/P/P 8 0 R/Pg 3 0 R/K 0/ActualText(SECRETO-actual)>>",
        "<</Type/StructElem/S/Figure/P 8 0 R/Pg 3 0 R/K 1/Alt(FOTO-alternativa)>>",
        "<</Nums[0[9 0 R 10 0 R]]>>",
        rawStream("BT /F 20 Tf 10 150 Td (segunda) Tj ET"),
    ])
}

private func names(_ found: PageElements) -> [String] {
    found.items.map { if case .text(let text) = $0.kind { text } else { $0.kind.name } }
}
private func pick(_ found: PageElements, _ name: String) throws -> PageElement {
    try #require(zip(names(found), found.items).first { $0.0 == name }?.1)
}

@Suite struct ElementTests {
    @Test func findsLinesAndImages() async throws {
        let found = try await PDFEngine(data: elementsPDF()).elements(page: 0)
        #expect(Set(names(found)) == ["SECRETO uno", "queda", "columna", "imagen"])
        #expect(!found.items.contains { !$0.isEditable })
        let image = try pick(found, "imagen").bounds
        #expect(abs(image.minX - 20) < 0.1 && abs(image.minY - 140) < 0.1 && abs(image.width - 50) < 0.1 && abs(image.height - 40) < 0.1)
        #expect(found.element(at: CGPoint(x: 30, y: 45))?.kind == .text("SECRETO uno"))
        #expect(found.element(at: CGPoint(x: 280, y: 190)) == nil)
    }

    /// Los recuadros coinciden con lo que se dibuja, también en páginas giradas.
    @Test(arguments: [0, 90, 180, 270]) func boundsMatchTheDrawing(rotate: Int) async throws {
        let engine = try await PDFEngine(data: elementsPDF(rotate: rotate))
        let found = try await engine.elements(page: 0)
        let image = try await engine.render(page: 0, scale: 1).image
        #expect(CGSize(width: image.width, height: image.height) == (rotate % 180 == 0 ? CGSize(width: 300, height: 200) : CGSize(width: 200, height: 300)))
        var outside = 0, inside = 0
        for y in 0..<image.height {
            for x in 0..<image.width where pixel(image, x, y)[1] < 200 {
                let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                if found.items.contains(where: { $0.bounds.insetBy(dx: -1, dy: -1).contains(point) }) { inside += 1 } else { outside += 1 }
            }
        }
        #expect(outside == 0 && inside > 1000)
    }

    @Test func deletedTextIsGoneEverywhere() async throws {
        let engine = try await PDFEngine(data: elementsPDF())
        let result = try await engine.deleting(pick(engine.elements(page: 0), "SECRETO uno"), page: 0)
        let after = try await result.elements(page: 0)
        #expect(Set(names(after)) == ["queda", "columna", "imagen"])
        let text = everything(in: try await result.export(pages: [0, 1]))
        #expect(!text.contains("SECRETO") && !text.contains(" uno"))
        #expect(text.contains("queda") && text.contains("segunda") && text.contains("FOTO-alternativa") && text.contains("IMAGENSECRETA"))
    }

    @Test func deletedImageIsGoneEvenIfResourcesAreShared() async throws {
        let engine = try await PDFEngine(data: elementsPDF())
        let result = try await engine.deleting(pick(engine.elements(page: 0), "imagen"), page: 0)
        let text = everything(in: try await result.export(pages: [0, 1]))
        #expect(!text.contains("IMAGENSECRETA") && !text.contains("FOTO"))
        #expect(text.contains("SECRETO") && text.contains("segunda"))
        let other = try await result.elements(page: 1)
        #expect(names(other) == ["segunda"])
    }

    @Test func groupsAreShownButNotEditable() async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</XObject<</G 5 0 R>>>>>>", rawStream("/G Do"),
            rawStream("BT /F 20 Tf 10 150 Td (dentro) Tj ET", "/Type/XObject/Subtype/Form/BBox[0 0 200 200]/Resources<<\(helvetica)>>"),
        ]))
        let group = try #require(try await engine.elements(page: 0).items.first)
        #expect(group.kind == .group && !group.isEditable)
        await #expect(throws: PDFError.self) { try await engine.deleting(group, page: 0) }
    }

    @Test func grouping() {
        func piece(_ i: Int, _ text: String, _ start: CGFloat, _ end: CGFloat, _ baseline: CGFloat, size: CGFloat = 10) -> TextFragment {
            TextFragment(index: i, text: text, size: size, angle: 0, start: start, end: end, baseline: baseline, bounds: .zero)
        }
        let lines = LineGrouping.lines([
            piece(0, "mundo", 40, 70, 100.5), piece(1, "Hola", 10, 36, 100), piece(2, "Celda", 120, 150, 100),
            piece(3, "Abajo", 10, 40, 88), piece(4, "2", 40, 44, 91.5, size: 6), piece(5, " ", 200, 203, 50),
        ])
        #expect(Set(lines.map(LineGrouping.text)) == ["Hola mundo", "Celda", "Abajo", "2"])
    }

    @Test func temporaryVersionsLeaveNoFiles() async throws {
        let storage = DocumentStorage(Data("hola".utf8))
        #expect(Data(bytes: storage.pointer, count: storage.size) == Data("hola".utf8))
        func named() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory()).filter { $0.hasPrefix("pdfsimple.") })
        }
        // Otro test en paralelo puede estar creando el suyo: solo cuentan los que permanecen.
        let first = try named()
        try await Task.sleep(for: .milliseconds(300))
        #expect(try named().intersection(first).isEmpty)
    }
}

@MainActor @Suite struct SelectionTests {
    @Test func deleteUndoRedoAndSave() async throws {
        let model = EditorModel(), url = try tempFile(elementsPDF(), "doc.pdf")
        await model.open(url)
        let first = try #require(model.document), key = first.thumbnailKey(0)
        model.select(try pick(await first.elements(0), "SECRETO uno"))
        #expect(model.canDeleteSelection && model.selectionNotice == nil)
        await model.deleteSelection()
        #expect(model.selection == nil && model.hasUnsavedChanges && !model.isEditing)
        let second = try #require(model.document)
        #expect(second.fileID == first.fileID && second.thumbnailKey(0) != key && second.thumbnailKey(1) == first.thumbnailKey(1))
        model.goToPage(1)
        model.undo()
        #expect(model.document === first && model.currentPage == 0 && !model.hasUnsavedChanges)
        model.redo()
        #expect(model.document === second)
        // Combinado con borrar otra página.
        model.goToPage(1)
        model.deleteCurrentPage()
        #expect(await model.saveCopy(in: url.deletingLastPathComponent()))
        let copy = try #require(model.savedCopy.flatMap(PDFDocument.init(url:)))
        #expect(copy.pageCount == 1 && copy.string?.contains("SECRETO") == false && copy.string?.contains("queda") == true)
        #expect(try Data(contentsOf: url) == elementsPDF())
    }

    @Test func changingPageClearsSelection() async throws {
        let model = EditorModel()
        await model.open(try tempFile(elementsPDF(), "doc.pdf"))
        model.select(try await model.document?.elements(0).items.first)
        #expect(model.selection != nil)
        model.goToPage(1)
        #expect(model.selection == nil && !model.canDeleteSelection)
    }

    @Test func historyIsTrimmed() async throws {
        let model = EditorModel()
        await model.open(try tempFile(elementsPDF(), "doc.pdf"))
        model.historyLimit = 8_000  // Cada versión ocupa unos 2,7 KB.
        for name in ["queda", "columna", "imagen"] {
            model.select(try pick(try #require(try await model.document?.elements(0)), name))
            await model.deleteSelection()
            #expect(model.canUndo, "\(name)")
        }
        var steps = 0
        while model.canUndo { model.undo(); steps += 1 }
        #expect(steps >= 1 && steps < 3 && model.hasUnsavedChanges)
    }

    @Test func warnsAboutRestrictedFiles() async throws {
        let model = EditorModel()
        await model.open(try tempFile(elementsPDF(), "libre.pdf"))
        #expect(model.openNotice == nil)
        let source = try #require(PDFDocument(data: makePDF())?.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "autor",
            PDFDocumentWriteOption.accessPermissionsOption: PDFAccessPermissions.allowsHighQualityPrinting.rawValue,
        ]))
        await model.open(try tempFile(source, "restringido.pdf"))
        #expect(model.document?.name == "restringido.pdf" && model.openNotice?.title == "Edición restringida")
    }
}

/// Con PDF reales: borra líneas e imágenes y comprueba que el resto de la página no cambia.
@Suite struct ElementSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let engine = try await PDFEngine(data: Data(contentsOf: file)), count = engine.pageSizes.count, clock = ContinuousClock()
        var locked: [Int] = [], problems: [String] = [], lines = 0, images = 0, groups = 0
        var slowest = Duration.zero, slowestEdit = Duration.zero, deletedLines = 0, deletedImages = 0
        for page in stride(from: 0, to: count, by: max(1, count / 40)) {
            var found: PageElements!
            slowest = max(slowest, try await clock.measure { found = try await engine.elements(page: page) })
            let texts = found.items.filter { if case .text = $0.kind { true } else { false } }, pictures = found.items.filter { $0.kind == .image }
            lines += texts.count; images += pictures.count; groups += found.items.count - texts.count - pictures.count
            if found.items.contains(where: { !$0.isEditable && $0.kind != .group }) { locked.append(page); continue }
            guard page % 3 == 0 || !pictures.isEmpty, deletedLines + deletedImages < 24 else { continue }
            let before = try await engine.render(page: page, scale: 1.5).image
            for element in [texts.isEmpty ? nil : texts[texts.count / 2], pictures.first].compactMap({ $0 }) {
                do {
                    var result: PDFEngine!
                    slowestEdit = max(slowestEdit, try await clock.measure { result = try await engine.deleting(element, page: page) })
                    let after = try await result.render(page: page, scale: 1.5).image
                    let changed = pixelsChanged(before, after, outside: element.bounds, scale: 1.5)
                    if changed > 0 { problems.append("p\(page) \(element.id): \(changed) píxeles fuera") }
                    if element.kind == .image { deletedImages += 1 } else { deletedLines += 1 }
                } catch { problems.append("p\(page) \(element.id): \(error)") }
            }
        }
        print("MUESTRA ELEMENTOS \(file.lastPathComponent): líneas \(lines) imágenes \(images) grupos \(groups) | análisis máx \(slowest) | borradas \(deletedLines) líneas y \(deletedImages) imágenes, máx \(slowestEdit) | páginas bloqueadas \(locked) | problemas \(problems.count) \(problems.prefix(6))")
        #expect(problems.isEmpty && locked.isEmpty)
    }
}

/// Píxeles que cambian fuera de una zona (en puntos, con margen de 3).
func pixelsChanged(_ a: CGImage, _ b: CGImage, outside box: CGRect, scale: CGFloat) -> Int {
    guard a.width == b.width, a.height == b.height, let da = a.dataProvider?.data as Data?, let db = b.dataProvider?.data as Data? else { return -1 }
    let area = box.insetBy(dx: -3, dy: -3), row = a.bytesPerRow, width = a.width
    return da.withUnsafeBytes { pa in db.withUnsafeBytes { pb in
        var n = 0
        for y in 0..<a.height where memcmp(pa.baseAddress! + y * row, pb.baseAddress! + y * row, width * 4) != 0 {
            for x in 0..<width where !area.contains(CGPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)) {
                let i = y * row + x * 4
                if (0..<3).contains(where: { abs(Int(pa[i + $0]) - Int(pb[i + $0])) > 24 }) { n += 1 }
            }
        }
        return n
    } }
}
