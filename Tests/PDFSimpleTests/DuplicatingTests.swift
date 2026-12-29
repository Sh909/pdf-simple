import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

private func isClose(_ a: CGRect, _ b: CGRect, _ margin: CGFloat = 0.5) -> Bool {
    abs(a.minX - b.minX) < margin && abs(a.minY - b.minY) < margin && abs(a.maxX - b.maxX) < margin && abs(a.maxY - b.maxY) < margin
}
private func texts(_ elements: PageElements) -> [String] { elements.items.compactMap { if case .text(let t) = $0.kind { t } else { nil } }.sorted() }

private let clipped: [String: String] = [
    "recortado": "q 35 90 80 40 re W n BT /F 20 Tf 1 0 0 rg 40 100 Td (mueve) Tj ET Q BT /F 20 Tf 40 60 Td (abajo) Tj ET",
    "estado sin cerrar": "q 2 0 0 2 0 0 cm 0 1 0 rg 7 Tc BT /F 10 Tf 0 Tc 1 0 0 rg 20 50 Td (mueve) Tj 0 -20 Td (abajo) Tj ET 9 Tc 3 Tr",
    "línea a media altura": "BT /F 20 Tf 40 100 Td (mueve) Tj 45 -11 Td (abajo) Tj ET",
]

@Suite struct DuplicatingTests {
    /// La copia es igual que el original movido allí, y nada más cambia.
    @Test(arguments: (Array(textVariants.keys) + clipped.keys).sorted(), [0, 90, 180, 270]) func text(name: String, rotate: Int) async throws {
        let engine = try await PDFEngine(data: variantPDF(try #require(textVariants[name] ?? clipped[name]), rotate: rotate))
        let before = try await engine.elements(page: 0), old = try #require(before.items.first { $0.kind == .text("mueve") })
        let (after, copy) = try await engine.duplicating(old, page: 0), found = try await after.elements(page: 0)
        #expect(copy.kind == old.kind && copy.color == old.color && copy.fontSize == old.fontSize)
        #expect(!isClose(copy.bounds, old.bounds, 5) && CGRect(origin: .zero, size: engine.pageSizes[0]).contains(copy.bounds))
        #expect(texts(found) == (texts(before) + ["mueve"]).sorted())
        let a = try await engine.render(page: 0, scale: 1).image, b = try await after.render(page: 0, scale: 1).image
        #expect(pixelsChanged(a, b, outside: copy.bounds.insetBy(dx: -1, dy: -1), scale: 1) == 0 && pixelsChanged(a, b, outside: .null, scale: 1) > 20)
        // Sin el original queda como si se hubiera movido.
        if textVariants[name] != nil {
            let original = try #require(found.items.first { $0.kind == old.kind && isClose($0.bounds, old.bounds) })
            let left = try await after.deleting(original, page: 0).render(page: 0, scale: 1).image
            let moved = try await engine.movingText(old, page: 0, to: copy.bounds.origin).render(page: 0, scale: 1).image
            #expect(pixelsChanged(left, moved, outside: .null, scale: 1) <= 2)
        }
        // La copia se mueve y se borra sola.
        #expect(texts(try await after.movingText(copy, page: 0, to: CGPoint(x: 5, y: 5)).elements(page: 0)) == texts(found))
        #expect(try await same(after.deleting(copy, page: 0), 0, engine, 0))
        let kit = try #require(PDFDocument(data: try await after.export(pages: [0])))
        #expect(kit.string?.replacing("\n", with: " ").components(separatedBy: "eve").count == before.items.count { $0.kind == old.kind } + (name == "copias superpuestas" ? 4 : 2))
    }

    @Test(arguments: imageLayouts.keys.sorted(), [0, 90, 180, 270]) func image(name: String, rotate: Int) async throws {
        let engine = try await PDFEngine(data: imagePDF(imageLayouts[name]!, rotate: rotate)), size = engine.pageSizes[0]
        let old = try #require(try await engine.elements(page: 0).items.first { $0.kind == .image })
        let (after, copy) = try await engine.duplicating(old, page: 0)
        let offset = CGVector(dx: copy.bounds.minX - old.bounds.minX, dy: copy.bounds.minY - old.bounds.minY)
        #expect(abs(abs(offset.dx) - 12) < 0.5 && abs(abs(offset.dy) - 12) < 0.5 && abs(copy.bounds.width - old.bounds.width) < 0.5)
        let a = try await engine.render(page: 0, scale: 2).image, b = try await after.render(page: 0, scale: 2).image
        #expect(pixelsChanged(a, b, outside: copy.bounds.insetBy(dx: -1, dy: -1), scale: 2) == 0)
        for (x, y) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] as [(CGFloat, CGFloat)] {
            func at(_ box: CGRect, _ image: CGImage) -> [Int] {
                pixel(image, Int((box.minX + x * box.width) / size.width * CGFloat(image.width)), Int((box.minY + y * box.height) / size.height * CGFloat(image.height))).prefix(3).map(Int.init)
            }
            #expect(zip(at(old.bounds, a), at(copy.bounds, b)).allSatisfy { abs($0 - $1) <= 12 })
        }
        #expect(try await same(after.deleting(copy, page: 0), 0, engine, 0))
        // La otra página usa la misma imagen y no cambia. La copia tampoco la guarda dos veces.
        #expect(try await same(after, 1, engine, 1))
        #expect(try await after.export(pages: [0, 1]).count < engine.export(pages: [0, 1]).count + 700)
    }

    /// En un escaneo, el texto reconocido es del original: borrar la copia no se lo lleva, y borrar el original sí.
    @Test func scannedPage() async throws {
        let scan = "BT /F 20 Tf 3 Tr 40 100 Td (oculto) Tj ET"
        for content in ["q 300 0 0 200 0 0 cm /X Do Q " + scan, "q 200 0 0 120 20 40 cm /X Do Q " + scan] {
            let engine = try await PDFEngine(data: imagePDF(content)), old = try #require(try await engine.elements(page: 0).items.first { $0.kind == .image })
            let (after, copy) = try await engine.duplicating(old, page: 0)
            func text(_ engine: PDFEngine) async throws -> String { PDFDocument(data: try await engine.export(pages: [0]))?.string ?? "" }
            #expect(try await text(after).contains("oculto"))
            #expect(try await text(after.deleting(copy, page: 0)).contains("oculto"))
            let original = try #require(try await after.elements(page: 0).items.first { $0.kind == .image && $0.objects == old.objects })
            #expect(try await !text(after.deleting(original, page: 0)).contains("oculto"))
        }
    }

    /// Las respuestas y los nombres son del original; las marcas sobre el texto no se duplican.
    @Test(arguments: [0, 90]) func annotations(rotate: Int) async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 9 0 R]/Count 2/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Annots 8 0 R/Rotate \(rotate)>>", rawStream("0 0 1 1 re f"),
            "<</Type/Annot/Subtype/Text/Rect[50 50 70 70]/Contents(hola)/NM(uno)/Popup 7 0 R>>",
            "<</Type/Annot/Subtype/Highlight/Rect[10 10 40 20]/QuadPoints[10 20 40 20 10 10 40 10]>>",
            "<</Type/Annot/Subtype/Popup/Rect[80 80 150 150]/Parent 5 0 R>>", "[5 0 R 6 0 R 7 0 R]",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Annots 8 0 R>>",
        ])), size = engine.pageSizes[0], page = CGRect(origin: .zero, size: size)
        let drawing = try #require(Drawing(.init(shape: .arrow, color: .red, width: 4), through: [CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 60)], page: page))
        let stamp = try Stamp("OK", color: .red)
        let full = try await engine.addingDrawing(drawing, page: 0).addingStamp(stamp, page: 0, in: CGRect(origin: CGPoint(x: 20, y: 120), size: stamp.size))
        let items = try await full.elements(page: 0).items.filter { if case .annotation = $0.kind { true } else { false } }
        #expect(items.count == 4)
        for item in items {
            guard item.isMovable else { await #expect(throws: PDFError.self) { try await full.duplicating(item, page: 0) }; continue }
            let (after, copy) = try await full.duplicating(item, page: 0)
            #expect(copy.kind == item.kind && isClose(copy.bounds, item.bounds.offsetBy(dx: 12, dy: 12)))
            #expect(try await after.elements(page: 0).items.count == full.elements(page: 0).items.count + 1)
            let out = try await after.export(pages: [0, 1]), kit = try #require(PDFDocument(data: out)), all = try #require(kit.page(at: 0)).annotations
            #expect(kit.page(at: 1)?.annotations.count == PDFDocument(data: try await full.export(pages: [0, 1]))?.page(at: 1)?.annotations.count)
            #expect(everything(in: out).components(separatedBy: "(uno)").count == 2)
            #expect(all.contains { $0.contents == "hola" })
            #expect(try await same(after.deleting(copy, page: 0), 0, full, 0))
        }
    }
}

/// Libros y documentos reales. Con «SampleTests» en el nombre, van en un proceso aparte (test-parallel.sh).
@Suite struct DuplicatingSampleTests {
    /// Solo cambia el sitio de la copia.
    @Test(arguments: sampleFiles) func realDocuments(file: URL) async throws {
        let engine = try await PDFEngine(data: Data(contentsOf: file)), count = engine.pageSizes.count
        var copied = 0, refused = 0
        for page in stride(from: 0, to: count, by: max(1, count / 5)) {
            let items = try await engine.elements(page: page).items.filter(\.isEditable)
            let some = [items.first { if case .text = $0.kind { true } else { false } }, items.last { if case .text = $0.kind { true } else { false } }, items.first { $0.kind == .image }]
            for item in some.compactMap({ $0 }) {
                guard let (after, copy) = try? await engine.duplicating(item, page: page) else { refused += 1; print("NO DUPLICADO \(file.lastPathComponent) \(page) \(item.kind) \(item.bounds)"); continue }
                copied += 1
                let a = try await engine.render(page: page, scale: 1).image, b = try await after.render(page: page, scale: 1).image
                #expect(pixelsChanged(a, b, outside: copy.bounds.insetBy(dx: -3, dy: -3), scale: 1) == 0, "\(page) \(item.kind)")
            }
        }
        print("DUPLICADOS \(file.lastPathComponent): \(copied), rechazados \(refused)")
        #expect(copied > refused)
    }
}

@MainActor @Suite struct DuplicatingModelTests {
    private func words(_ model: EditorModel) async throws -> [String] { texts(try #require(try await model.document?.elements(0))) }

    @Test func duplicatesUndoesAndSaves() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), file = folder.appendingPathComponent("a.pdf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = variantPDF(textVariants["otro texto detrás"]!)
        try data.write(to: file)
        let model = EditorModel()
        await model.open(file)
        #expect(!model.canDuplicateSelection)
        let old = try #require(try await model.document?.elements(0).items.first { $0.kind == .text("mueve") })
        model.select(old)
        #expect(model.canDuplicateSelection)
        #expect(await model.duplicateSelection())
        let first = try #require(model.selection?.element)
        #expect(first.kind == old.kind && !isClose(first.bounds, old.bounds, 5) && model.hasUnsavedChanges)
        // Otra vez duplica la copia.
        #expect(await model.duplicateSelection())
        #expect(try await words(model) == ["abajo", "mueve", "mueve", "mueve"])
        model.undo()
        #expect(try await words(model) == ["abajo", "mueve", "mueve"])
        #expect(await model.saveCopy(in: folder))
        let saved = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first { $0.lastPathComponent != "a.pdf" })
        #expect(PDFDocument(url: saved)?.string?.components(separatedBy: "mueve").count == 3)
        #expect(try Data(contentsOf: file) == data && model.errorMessage == nil)
    }

    /// La letra elegida sigue en otro documento y al volver a abrir la app, hasta que se quita.
    @Test func remembersTheStyle() async throws {
        let name = "PDFSimpleTests." + UUID().uuidString, settings = try #require(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try variantPDF(textVariants["simple"]!).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var style = NewText.Style()
        (style.family, style.size, style.isBold, style.isItalic, style.color) = (.times, 33, true, true, .red)
        let first = EditorModel()
        first.rememberStyle(in: settings)
        #expect(!first.hasChosenStyle)
        first.chooseStyle(style)
        await first.open(file)
        #expect(first.newTextStyle == style)

        let second = EditorModel()
        second.rememberStyle(in: settings)
        #expect(second.newTextStyle == style && second.hasChosenStyle)
        await second.open(file)
        let elements = try #require(try await second.document?.elements(0))
        await second.startPlacingText()
        #expect(second.placeText(at: CGPoint(x: 20, y: 60), in: elements) == 0 && second.newTextStyle == style)
        second.followNearbyStyle()
        #expect(second.newTextStyle.size == 20 && !second.hasChosenStyle)

        let third = EditorModel()
        third.rememberStyle(in: settings)
        #expect(!third.hasChosenStyle && third.newTextStyle == NewText.Style())
        // Un valor estropeado no cuenta.
        settings.set(["family": "x", "size": 1e9], forKey: "NewTextStyle")
        third.rememberStyle(in: settings)
        #expect(!third.hasChosenStyle)
        // Sin preferencias, dura lo que el documento.
        let plain = EditorModel()
        plain.chooseStyle(style)
        await plain.open(file)
        #expect(!plain.hasChosenStyle)
    }
}
