#if os(macOS)
import AppKit
#endif
import PDFKit
import SwiftUI
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// Página de 300 × 200 con margen de recorte, texto y giro opcional.
private func paper(rotate: Int = 0) -> Data {
    rawPDF([
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R 6 0 R]/Count 2/MediaBox[10 20 310 220]/Resources 5 0 R/Annots 7 0 R>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)/Annots 7 0 R>>",
        rawStream("BT /F 20 Tf 40 150 Td (debajo) Tj ET"),
        "<<\(helvetica)>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Annots 7 0 R>>",
        "[<</Type/Annot/Subtype/Link/Rect[10 20 15 25]/Border[0 0 0]>>]",
    ])
}
private func kind(_ element: PageElement?) -> Annotation.Kind? { if case .annotation(let a) = element?.kind { a.type } else { nil } }
private func isRed(_ image: CGImage, _ p: CGPoint, _ scale: CGFloat) -> Bool {
    let c = pixel(image, Int(p.x * scale), Int(p.y * scale)).map(Int.init)
    return c[0] > 180 && c[1] < 90 && c[2] < 90
}
private func close(_ a: CGRect, _ b: CGRect, _ d: CGFloat = 1) -> Bool {
    max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.maxX - b.maxX), abs(a.maxY - b.maxY)) < d
}

@Suite struct DrawingEngineTests {
    /// Cada forma queda donde se dibuja, con cualquier giro, y otro motor la ve igual.
    @Test(arguments: [0, 90, 180, 270], Drawing.Shape.allCases) func shapes(rotate: Int, shape: Drawing.Shape) async throws {
        let engine = try await PDFEngine(data: paper(rotate: rotate)), size = engine.pageSizes[0], page = CGRect(origin: .zero, size: size)
        let a = CGPoint(x: 60, y: 120), b = CGPoint(x: 140, y: 60)
        let points = shape == .freehand ? [a, CGPoint(x: 100, y: 120), CGPoint(x: 140, y: 120), CGPoint(x: 140, y: 90), b] : [a, b]
        let drawing = try #require(Drawing(.init(shape: shape, color: .red, width: 4), through: points, page: page))
        let drawn = try await engine.addingDrawing(drawing, page: 0), found = try await drawn.elements(page: 0)
        let element = try #require(found.lastAnnotation)
        #expect(kind(element) == .shape(shape) && element.isMovable && element.isResizable)
        #expect(close(element.bounds, drawing.outline.boundingBoxOfPath, 1.5), "\(element.bounds) \(drawing.outline.boundingBoxOfPath)")
        let out = try await drawn.export(pages: [0, 1]), kit = try #require(PDFDocument(data: out)), kitPage = try #require(kit.page(at: 0))
        let seen = try #require(kitPage.thumbnail(of: CGSize(width: size.width * 2, height: size.height * 2), for: .cropBox).pixels)
        let inked = switch shape {
        case .arrow, .line: [CGPoint(x: 100, y: 90), CGPoint(x: 64, y: 117)]
        case .rectangle: [CGPoint(x: 60, y: 90), CGPoint(x: 100, y: 60), CGPoint(x: 140, y: 100), CGPoint(x: 90, y: 120)]
        case .ellipse: [CGPoint(x: 60, y: 90), CGPoint(x: 100, y: 60), CGPoint(x: 140, y: 90), CGPoint(x: 100, y: 120)]
        case .freehand: [CGPoint(x: 90, y: 120), CGPoint(x: 140, y: 80)]
        }
        for (name, image, scale) in [("PDFium", try await drawn.render(page: 0, scale: 2).image, 2.0), ("PDFKit", seen, CGFloat(seen.width) / size.width)] {
            for point in inked { #expect(isRed(image, point, scale), "\(name) \(point)") }
            // Vacías por dentro.
            if shape != .arrow, shape != .line { #expect(!isRed(image, CGPoint(x: 95, y: 90), scale)) }
        }
        // La punta es más ancha que la línea, y está en el final.
        if shape == .arrow {
            let image = try await drawn.render(page: 0, scale: 4).image, side = CGPoint(x: 0.6 * 4, y: 0.8 * 4)
            #expect(isRed(image, CGPoint(x: 140 - 0.8 * 12 + side.x, y: 60 + 0.6 * 12 + side.y), 4) && !isRed(image, CGPoint(x: 100 + side.x, y: 90 + side.y), 4))
        }
        // La lista de anotaciones era compartida: la otra página no cambia.
        #expect(kit.page(at: 1)?.annotations.count == 1 && kitPage.annotations.count == 2)
        let old = try await engine.render(page: 0, scale: 2).image, new = try await drawn.render(page: 0, scale: 2).image
        #expect(pixelsChanged(old, new, outside: element.bounds.insetBy(dx: -1.5, dy: -1.5), scale: 2) == 0)
        #expect(try await same(drawn.deleting(element, page: 0), 0, engine, 0))
    }

    /// Otros programas vuelven a dibujar la forma con sus coordenadas: tienen que seguir al movimiento.
    @Test(arguments: [0, 90]) func movesWithItsCoordinates(rotate: Int) async throws {
        let engine = try await PDFEngine(data: paper(rotate: rotate)), page = CGRect(origin: .zero, size: engine.pageSizes[0])
        for shape in [Drawing.Shape.arrow, .freehand, .ellipse] {
            let drawing = try #require(Drawing(.init(shape: shape), through: [CGPoint(x: 40, y: 40), CGPoint(x: 60, y: 90), CGPoint(x: 100, y: 80)], page: page))
            let drawn = try await engine.addingDrawing(drawing, page: 0), element = try #require(try await drawn.elements(page: 0).lastAnnotation), box = element.bounds
            let target = CGRect(x: box.minX + 20, y: box.minY + 10, width: box.width * 1.5, height: box.height * 1.5)
            let moved = try await drawn.movingAnnotation(element, page: 0, to: target)
            #expect(close(try #require(try await moved.elements(page: 0).lastAnnotation).bounds, target))
            // Igual que dibujada allí, con la línea más gruesa.
            let move = CGAffineTransform(a: 1.5, b: 0, c: 0, d: 1.5, tx: target.minX - box.minX * 1.5, ty: target.minY - box.minY * 1.5)
            let image = try await moved.render(page: 0, scale: 2).image
            var ink = 0, missing = 0
            for x in stride(from: 40.0, to: 100, by: 2) { for y in stride(from: 40.0, to: 90, by: 2) where isRed(try await drawn.render(page: 0, scale: 2).image, CGPoint(x: x, y: y), 2) && drawing.outline.contains(CGPoint(x: x, y: y)) {
                ink += 1
                if !isRed(image, CGPoint(x: x, y: y).applying(move), 2) { missing += 1 }
            } }
            #expect(ink > 5 && missing <= ink / 10, "\(shape) \(ink) \(missing)")
            let kit = try #require(PDFDocument(data: try await moved.export(pages: [0]))), annotation = try #require(kit.page(at: 0)?.annotations.last), rect = annotation.bounds
            if shape == .arrow {
                let line = try #require(annotation.value(forAnnotationKey: .linePoints) as? [NSNumber]).map(\.doubleValue)
                #expect(rect.insetBy(dx: -1, dy: -1).contains(CGPoint(x: line[0], y: line[1])) && rect.insetBy(dx: -1, dy: -1).contains(CGPoint(x: line[2], y: line[3])))
                #expect(abs(abs(line[2] - line[0]) - (rotate == 0 ? 90 : 60)) < 0.5)
            }
            #expect(abs((annotation.border?.lineWidth ?? 0) - 4.5) < 0.1)
        }
    }

    /// Notas y dibujos hechos con otro programa, con y sin aspecto propio.
    @Test func movesWhatOthersMade() async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Annots[5 0 R 6 0 R 7 0 R 8 0 R]>>", rawStream("0 0 1 1 re f"),
            "<</Type/Annot/Subtype/Text/Rect[50 50 70 70]/Contents(hola)>>",
            "<</Type/Annot/Subtype/Polygon/Rect[100 100 150 150]/Vertices[100 100 150 100 125 150]>>",
            "<</Type/Annot/Subtype/Square/Rect[200 100 250 150]/F 128>>",
            "<</Type/Annot/Subtype/Highlight/Rect[10 10 40 20]/QuadPoints[10 20 40 20 10 10 40 10]>>",
        ])), items = try await engine.elements(page: 0).items
        #expect(items.map(\.isMovable) == [true, true, false, false])
        for item in items where item.isMovable {
            let moved = try await engine.movingAnnotation(item, page: 0, to: item.bounds.offsetBy(dx: 15, dy: -25))
            let new = try #require(try await moved.elements(page: 0).items.first { $0.id == item.id })
            #expect(close(new.bounds, item.bounds.offsetBy(dx: 15, dy: -25), 0.1) && new.kind == item.kind)
        }
        let out = try await engine.movingAnnotation(items[1], page: 0, to: items[1].bounds.offsetBy(dx: 15, dy: 0)).export(pages: [0])
        #expect(everything(in: out).contains(/115(\.0+)? 100(\.0+)? 165/))
        for item in items where !item.isMovable { await #expect(throws: PDFError.self) { try await engine.movingAnnotation(item, page: 0, to: item.bounds.offsetBy(dx: 1, dy: 0)) } }
    }

    /// El texto se ve en cualquier idioma sin depender de fuentes, y se lee en el comentario.
    @Test(arguments: ["APROBADO", "ΕΓΚΡΙΘΗΚΕ", "社外秘", "승인", "PŮVODNÍ ĄĘ"], [0, 90]) func stamps(text: String, rotate: Int) async throws {
        let engine = try await PDFEngine(data: paper(rotate: rotate)), stamp = try Stamp(text, detail: "29 dic 2026", color: .red)
        let box = CGRect(origin: CGPoint(x: 20, y: 50), size: stamp.size), stamped = try await engine.addingStamp(stamp, page: 0, in: box)
        let element = try #require(try await stamped.elements(page: 0).lastAnnotation)
        #expect(element.kind == .annotation(Annotation(type: .stamp, text: text + " 29 dic 2026")) && close(element.bounds, box))
        let out = try await stamped.export(pages: [0]), document = try #require(PDFDocument(data: out)), kit = try #require(document.page(at: 0)), size = engine.pageSizes[0]
        #expect(kit.annotations.contains { $0.contents == text + " 29 dic 2026" })
        // Los dos motores rellenan las letras en el mismo sitio.
        let seen = try #require(kit.thumbnail(of: CGSize(width: size.width * 3, height: size.height * 3), for: .cropBox).pixels), mine = try await stamped.render(page: 0, scale: 3).image
        let letters = box.insetBy(dx: 5, dy: 5)
        var both = 0, one = 0
        for x in stride(from: letters.minX, to: letters.maxX, by: 0.5) { for y in stride(from: letters.minY, to: letters.maxY, by: 0.5) {
            let a = isRed(mine, CGPoint(x: x, y: y), 3), b = isRed(seen, CGPoint(x: x, y: y), CGFloat(seen.width) / size.width)
            if a, b { both += 1 } else if a != b { one += 1 }
        } }
        #expect(both > 150 && one < both / 2, "\(text) \(both) \(one)")
        withExtendedLifetime(document) {}
    }

    @Test func stampsRefuseWhatTheyCannotDraw() {
        #expect(throws: PDFError.self) { try Stamp("OK 😀", color: .red) }
        #expect(throws: PDFError.self) { try Stamp("  ", color: .red) }
    }

    @Test func strokesStayInsideAndRegular() throws {
        let page = CGRect(x: 0, y: 0, width: 200, height: 100), from = CGPoint(x: 150, y: 50)
        func make(_ shape: Drawing.Shape, _ to: CGPoint, regular: Bool = false) -> Drawing? { Drawing(.init(shape: shape), through: [from, to], page: page, isRegular: regular) }
        #expect(make(.line, CGPoint(x: 151, y: 51)) == nil)
        #expect(make(.rectangle, CGPoint(x: 400, y: 400))?.strokes == [[from, CGPoint(x: 200, y: 100)]])
        let square = try #require(make(.rectangle, CGPoint(x: 400, y: 70), regular: true)).strokes[0]
        #expect(square[1] == CGPoint(x: 200, y: 100))
        let line = try #require(make(.line, CGPoint(x: 100, y: 54), regular: true)).strokes[0]
        #expect(abs(line[1].y - 50) < 0.001)
    }
}

@MainActor @Suite struct DrawingModelTests {
    private func opened(_ data: Data = paper()) async throws -> (EditorModel, URL) {
        let url = try tempFile(data, "doc.pdf"), model = EditorModel(fonts: testFonts)
        await model.open(url)
        return (model, url)
    }
    private func types(_ model: EditorModel) async throws -> [Annotation.Kind] { try await #require(model.document).elements(0).items.compactMap(kind) }
    private func stroke(_ model: EditorModel, _ points: [CGPoint]) throws -> Drawing {
        try #require(Drawing(model.drawingStyle, through: points, page: CGRect(x: 0, y: 0, width: 300, height: 200)))
    }

    /// Los trazos seguidos son un dibujo; guardar no pierde el que aún no se ha añadido.
    @Test func groupsStrokesAndSavesThem() async throws {
        let (model, url) = try await opened()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        model.strokePause = .seconds(60)
        await model.startDrawing()
        model.drawingStyle.shape = .freehand
        model.addDrawing(try stroke(model, [CGPoint(x: 50, y: 50), CGPoint(x: 80, y: 60)]), page: 0)
        model.addDrawing(try stroke(model, [CGPoint(x: 50, y: 70), CGPoint(x: 80, y: 80)]), page: 0)
        #expect(model.drafts.count == 1 && model.drafts[0].drawing.strokes.count == 2 && model.hasUnsavedChanges && model.canUndo)
        // Otro color es otro dibujo.
        model.drawingStyle.color = .blue
        model.addDrawing(try stroke(model, [CGPoint(x: 90, y: 50), CGPoint(x: 120, y: 60)]), page: 0)
        let folder = url.deletingLastPathComponent().appendingPathComponent("copias")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(await model.saveCopy(in: folder))
        let document = try #require(PDFDocument(url: folder.appendingPathComponent("doc - editado.pdf")))
        #expect(document.page(at: 0)?.annotations.filter { $0.type == "Ink" }.map { $0.paths?.count } == [2, 1])
        withExtendedLifetime(document) {}
        #expect(try Data(contentsOf: url) == paper())
    }

    @Test func undoDropsTheOpenStrokes() async throws {
        let (model, url) = try await opened()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        model.strokePause = .seconds(60)
        await model.startDrawing()
        model.addDrawing(try stroke(model, [CGPoint(x: 50, y: 50), CGPoint(x: 90, y: 60)]), page: 0)
        await model.finishDrawing()
        #expect(try await types(model) == [.shape(.arrow)])
        model.drawingStyle.shape = .freehand
        model.addDrawing(try stroke(model, [CGPoint(x: 50, y: 50), CGPoint(x: 80, y: 60)]), page: 0)
        model.undo()
        #expect(model.drafts.allSatisfy { !$0.isOpen } && model.hasUnsavedChanges)
        #expect(try await types(model) == [.shape(.arrow)])
        model.undo()
        #expect(!model.hasUnsavedChanges && !model.canUndo)
        // Lo abierto se va con el documento.
        model.addDrawing(try stroke(model, [CGPoint(x: 50, y: 50), CGPoint(x: 80, y: 60)]), page: 0)
        await model.open(url)
        await model.finishDrawing()
        #expect(model.drafts.isEmpty && !model.hasUnsavedChanges)
    }

    /// Dibujar en una página y pasar a otra no vuelve atrás.
    @Test func keepsThePageWhileAdding() async throws {
        let (model, url) = try await opened()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        await model.startDrawing()
        model.addDrawing(try stroke(model, [CGPoint(x: 50, y: 50), CGPoint(x: 90, y: 60)]), page: 0)
        model.goToPage(1)
        await model.finishDrawing()
        #expect(model.currentPage == 1 && model.tool == .draw)
        #expect(try await types(model) == [.shape(.arrow)])
    }

    @Test func stampsAndMoves() async throws {
        let (model, url) = try await opened()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(await model.addStamp("PAGADO", date: .now, color: .blue))
        var selection = try #require(model.selection)
        #expect(kind(selection.element) == .stamp && selection.element.isResizable)
        let target = selection.element.bounds.offsetBy(dx: -30, dy: 20)
        #expect(await model.move(selection, to: target))
        selection = try #require(model.selection)
        #expect(close(selection.element.bounds, target))
        // Uno larguísimo se reduce hasta caber.
        #expect(await model.addStamp(String(repeating: "ANCHO ", count: 9), color: .red))
        #expect(CGRect(x: 0, y: 0, width: 300, height: 200).contains(try #require(model.selection).element.bounds))
        for _ in 0..<3 { model.undo() }
        #expect(!model.hasUnsavedChanges)
        #expect(await !model.addStamp("😀", color: .red) && model.errorMessage != nil)
    }

    #if os(macOS)
    /// Dibujar con el ratón, seleccionar la forma, moverla y elegir el texto de debajo.
    @Test func drawsWithTheMouse() async throws {
        let (model, url) = try await opened()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        func canvas(_ view: NSView?) -> PageView? { (view as? PageView) ?? view?.subviews.lazy.compactMap(canvas).first }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<750 where !condition() { window.contentView?.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
            try #require(condition())
        }
        try await wait { canvas(window.contentView)?.elements != nil }
        let page = try #require(canvas(window.contentView))
        func drag(_ points: CGPoint...) throws {
            for (i, p) in (points + [points[points.count - 1]]).enumerated() {
                let type: NSEvent.EventType = i == 0 ? .leftMouseDown : i == points.count ? .leftMouseUp : .leftMouseDragged
                let event = try #require(NSEvent.mouseEvent(with: type, location: page.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                switch type { case .leftMouseDown: page.mouseDown(with: event); case .leftMouseDragged: page.mouseDragged(with: event); default: page.mouseUp(with: event) }
            }
        }
        let text = try #require(page.elements?.items.first { $0.kind == .text("debajo") }).bounds
        await model.startDrawing()
        model.drawingStyle.shape = .rectangle
        try await wait { page.tool == .draw && page.drawingStyle.shape == .rectangle }
        let around = text.insetBy(dx: -8, dy: -8)
        try drag(around.origin, CGPoint(x: around.midX, y: around.midY), CGPoint(x: around.maxX, y: around.maxY))
        // Se puede seguir sin esperar.
        try drag(CGPoint(x: 200, y: 150), CGPoint(x: 230, y: 160), CGPoint(x: 260, y: 180))
        #expect(model.drafts.count == 2)
        try await wait { page.elements?.items.compactMap(kind) == [.shape(.rectangle), .shape(.rectangle)] && page.isSharp && model.drafts.isEmpty }
        #expect(model.tool == .draw)
        model.cancelTool()
        try await wait { page.tool == .none }
        let middle = CGPoint(x: text.midX, y: text.midY)
        try drag(middle)
        #expect(kind(model.selection?.element) == .shape(.rectangle))
        try await wait { page.selected != nil }
        // Arrastrar mueve la forma, no el texto que tiene debajo.
        try drag(middle, CGPoint(x: middle.x + 10, y: middle.y + 10), CGPoint(x: middle.x + 20, y: middle.y + 8))
        try await wait { page.selected.map { close($0.bounds, around.insetBy(dx: -1.5, dy: -1.5).offsetBy(dx: 20, dy: 8), 1.5) } == true && page.elements != nil }
        #expect(kind(page.selected) == .shape(.rectangle))
        #expect(page.elements?.items.first { $0.kind == .text("debajo") }.map { close($0.bounds, text) } == true)
        // Un clic sin mover pasa a lo de debajo.
        let shared = CGPoint(x: text.maxX - 4, y: text.maxY - 2)
        if page.selected?.bounds.contains(shared) == true {
            try drag(shared)
            #expect(model.selection?.element.kind == .text("debajo"))
        } else { Issue.record("el recuadro ya no cubre el texto") }
        #expect(model.errorMessage == nil)
    }
    #endif
}

/// Con PDF reales: dibuja, sella, mueve y lo quita todo.
@Suite struct DrawingSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let clock = ContinuousClock(), engine = try await PDFEngine(data: try Data(contentsOf: file)), count = engine.pageSizes.count
        var bad: [String] = [], done = 0, slowest = Duration.zero
        for page in stride(from: 1, to: count, by: max(1, count / 5)) {
            let box = CGRect(origin: .zero, size: engine.pageSizes[page]), shape = Drawing.Shape.allCases[done % 5]
            guard let drawing = Drawing(.init(shape: shape, color: .red, width: 3), through: [CGPoint(x: 80, y: 100), CGPoint(x: 120, y: 180), CGPoint(x: 200, y: 160)], page: box) else { continue }
            var drawn = engine
            slowest = max(slowest, try await clock.measure { drawn = try await engine.addingDrawing(drawing, page: page) })
            let old = try await engine.render(page: page, scale: 1.5).image, new = try await drawn.render(page: page, scale: 1.5).image
            guard let element = try await drawn.elements(page: page).lastAnnotation else { bad.append("p\(page) no está"); continue }
            let outside = pixelsChanged(old, new, outside: element.bounds.insetBy(dx: -2, dy: -2), scale: 1.5)
            if outside > 0 || pixelsChanged(old, new, outside: .zero, scale: 1.5) < 20 { bad.append("p\(page) \(shape) fuera \(outside)") }
            let target = element.bounds.offsetBy(dx: 60, dy: 90), moved = try await drawn.movingAnnotation(element, page: page, to: target)
            let stamp = try Stamp("COPIA", color: .blue), stamped = try await moved.addingStamp(stamp, page: page, in: CGRect(x: 100, y: 300, width: stamp.size.width, height: stamp.size.height))
            var clean = stamped
            for _ in 0..<2 { if let last = try await clean.elements(page: page).lastAnnotation { clean = try await clean.deleting(last, page: page) } }
            if try await !same(clean, page, engine, page) { bad.append("p\(page) al quitar") }
            done += 1
        }
        print("MUESTRA DIBUJAR \(file.lastPathComponent): \(done) páginas, dibujar ≤ \(slowest), problemas \(bad)")
        #expect(bad.isEmpty && done > 3)
    }
}
