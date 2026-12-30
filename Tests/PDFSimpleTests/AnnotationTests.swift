#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PDFKit
import SwiftUI
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// Texto horizontal en dos líneas y otro que sube, con giro de página opcional.
private func notesPDF(rotate: Int = 0) -> Data {
    rawPDF([
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R 6 0 R]/Count 2/MediaBox[0 0 300 200]/Resources 5 0 R/Annots 7 0 R>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)/Annots 7 0 R>>",
        rawStream("BT /F 20 Tf 20 150 Td (primera linea) Tj 0 -30 Td (segunda linea) Tj ET BT /F 20 Tf 0 1 -1 0 280 20 Tm (sube) Tj ET"),
        "<<\(helvetica)>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Annots 7 0 R>>",
        // Lista compartida por las dos páginas.
        "[<</Type/Annot/Subtype/Link/Rect[0 0 5 5]/Border[0 0 0]>>]",
    ])
}
private func rgb(_ image: CGImage, _ p: CGPoint) -> [Int] { pixel(image, Int(p.x), Int(p.y)).prefix(3).map(Int.init) }
private func line(_ engine: PDFEngine, _ text: String) async throws -> PageElement {
    try #require(try await engine.elements(page: 0).items.first { $0.kind == .text(text) })
}
private func annotations(_ found: PageElements) -> [Annotation] {
    found.items.compactMap { if case .annotation(let a) = $0.kind { a } else { nil } }
}

@Suite struct AnnotationEngineTests {
    /// Texto derecho en pantalla: una página normal y las apaisadas, con el texto y la página girados a la vez.
    @Test(arguments: [(0, "1 0 0 1 20 150"), (90, "0 1 -1 0 150 20"), (180, "-1 0 0 -1 280 50"), (270, "0 -1 1 0 150 180")])
    func selectsAcrossLines(rotate: Int, matrix: String) async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)/Resources<<\(helvetica)>>>>",
            rawStream("BT /F 20 Tf \(matrix) Tm (primera linea) Tj 0 -30 Td (segunda linea) Tj ET"),
        ]))
        let first = try await line(engine, "primera linea").bounds, second = try await line(engine, "segunda linea").bounds
        // Del centro de una línea al centro de la otra: el final de la primera y el principio de la segunda.
        let span = try #require(try await engine.span(from: CGPoint(x: first.midX, y: first.midY), to: CGPoint(x: second.midX, y: second.midY), page: 0))
        #expect(span.boxes.count == 2 && first.insetBy(dx: -2, dy: -2).contains(span.boxes[0]) && second.insetBy(dx: -2, dy: -2).contains(span.boxes[1]))
        #expect(first.width > first.height && first.minY < second.minY)
        #expect(abs(span.boxes[0].maxX - first.maxX) < 2 && abs(span.boxes[1].minX - second.minX) < 2)
        #expect(span.boxes[0].width > 0.35 * first.width && span.boxes[0].width < 0.65 * first.width)
    }

    /// El fondo cambia de color y las letras siguen siendo negras, también con otro motor.
    @Test(arguments: [0, 90]) func highlightKeepsTheTextReadable(rotate: Int) async throws {
        let engine = try await PDFEngine(data: notesPDF(rotate: rotate)), element = try await line(engine, "primera linea")
        let span = try #require(try await engine.span(of: element, page: 0))
        let marked = try await engine.marking(span, as: .highlight, color: .yellow, page: 0)
        let old = try await engine.render(page: 0, scale: 2).image, new = try await marked.render(page: 0, scale: 2).image
        #expect(pixelsChanged(old, new, outside: element.bounds.insetBy(dx: -2, dy: -2), scale: 2) == 0)
        let out = try await marked.export(pages: [0, 1]), page = try #require(PDFDocument(data: out)?.page(at: 0))
        #expect(page.annotations.filter { $0.type == "Highlight" }.count == 1 && page.annotations.contains { $0.type == "Link" })
        let box = page.bounds(for: .mediaBox)
        let size = rotate == 0 ? box.size : CGSize(width: box.height, height: box.width)
        let kit = try #require(page.thumbnail(of: CGSize(width: size.width * 2, height: size.height * 2), for: .mediaBox).pixels)
        for image in [new, kit] {
            var dark = 0, yellow = 0, white = 0
            let k = CGFloat(image.width) / size.width, area = element.bounds.insetBy(dx: 2, dy: 2)
            for x in stride(from: area.minX, to: area.maxX, by: 0.5) { for y in stride(from: area.minY, to: area.maxY, by: 0.5) {
                let c = rgb(image, CGPoint(x: x * k, y: y * k))
                if c.max()! < 90 { dark += 1 } else if c[0] > 220, c[1] > 200, c[2] < 140 { yellow += 1 } else if c.min()! > 245 { white += 1 }
            } }
            #expect(dark > 50 && yellow > 200 && white < yellow / 20, "\(dark) \(yellow) \(white)")
        }
    }

    /// La raya queda debajo de las letras según se leen, también si el texto sube.
    @Test func linesFollowTheText() async throws {
        let engine = try await PDFEngine(data: notesPDF())
        for (text, isVertical) in [("primera linea", false), ("sube", true)] {
            let element = try await line(engine, text), box = element.bounds, span = try #require(try await engine.span(of: element, page: 0))
            for mark in [Mark.underline, .strikeOut] {
                let image = try await engine.marking(span, as: mark, color: .pink, page: 0).render(page: 0, scale: 4).image
                var places: [CGFloat] = []
                for x in stride(from: box.minX - 3, to: box.maxX + 3, by: 0.5) { for y in stride(from: box.minY - 3, to: box.maxY + 3, by: 0.5) {
                    let c = rgb(image, CGPoint(x: x * 4, y: y * 4))
                    // Distancia de la base (0) a lo alto (1).
                    if c[0] > 150, c[1] < 120 { places.append(isVertical ? (box.maxX - x) / box.width : (box.maxY - y) / box.height) }
                } }
                let middle = places.reduce(0, +) / CGFloat(max(1, places.count))
                #expect(places.count > 20 && (mark == .underline ? middle < 0.15 : middle > 0.2 && middle < 0.6), "\(text) \(mark) \(middle)")
            }
        }
    }

    @Test(arguments: [0, 90, 180, 270]) func notes(rotate: Int) async throws {
        let engine = try await PDFEngine(data: notesPDF(rotate: rotate)), text = "Revisar: ¿niño o niña? €\nSegunda línea 😀"
        let point = CGPoint(x: 60, y: 90), noted = try await engine.addingNote(text, at: point, page: 0)
        let element = try #require(try await noted.elements(page: 0).lastAnnotation)
        let all = try await noted.elements(page: 0)
        #expect(element.isNote && annotations(all) == [Annotation(type: .note, text: text)])
        #expect(abs(element.bounds.midX - 60) < 1 && abs(element.bounds.midY - 90) < 1 && abs(element.bounds.width - 20) < 1)
        // El renglón corto queda abajo: el icono se ve derecho.
        let image = try await noted.render(page: 0, scale: 4).image
        #expect(rgb(image, CGPoint(x: 64.5 * 4, y: 85.6 * 4))[2] < 40 && rgb(image, CGPoint(x: 64.5 * 4, y: 94.4 * 4))[2] > 60)
        let kit = try #require(PDFDocument(data: try await noted.export(pages: [0, 1])))
        #expect(kit.page(at: 0)?.annotations.first { $0.type == "Text" }?.contents == text)
        // La lista era compartida: la otra página no recibe la nota.
        #expect(kit.page(at: 1)?.annotations.count == 1)
        let changed = try await noted.changingText(of: element, page: 0, to: "otra"), new = try #require(try await changed.elements(page: 0).lastAnnotation)
        #expect(new.kind == .annotation(Annotation(type: .note, text: "otra")))
        #expect(!everything(in: try await changed.export(pages: [0, 1])).contains("Revisar"))
        #expect(try await same(changed.deleting(new, page: 0), 0, engine, 0))
        // En una esquina, el icono se queda dentro.
        let corner = try #require(try await engine.addingNote("x", at: .zero, page: 0).elements(page: 0).lastAnnotation).bounds
        #expect(corner.minX >= -0.1 && corner.minY >= -0.1)
    }

    /// Dos páginas enseñan la misma nota: lo que se hace en una no cambia la otra.
    @Test(arguments: [false, true]) func sharedBetweenPages(sharesList: Bool) async throws {
        let list = sharesList ? "7 0 R" : "[6 0 R]"
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 5 0 R]/Count 2/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Annots \(list)>>", rawStream("0 0 10 10 re f"), "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Annots \(list)>>",
            "<</Type/Annot/Subtype/Text/Rect[50 50 70 70]/Contents(original)>>", "[6 0 R]",
        ]))
        let note = try #require(try await engine.elements(page: 0).lastAnnotation)
        func texts(_ e: PDFEngine) async throws -> [[String]] {
            let kit = try #require(PDFDocument(data: try await e.export(pages: [0, 1])))
            return (0..<2).map { kit.page(at: $0)!.annotations.filter { $0.type == "Text" }.map { $0.contents ?? "" } }
        }
        #expect(try await texts(engine.deleting(note, page: 0)) == [[], ["original"]])
        #expect(try await texts(engine.changingText(of: note, page: 0, to: "otra")) == [["otra"], ["original"]])
    }

    /// En una línea inclinada, la marca sigue la línea.
    @Test func marksSlantedText() async throws {
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 300]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<<\(helvetica)>>>>", rawStream("BT /F 20 Tf 0.8 0.6 -0.6 0.8 40 40 Tm (una linea inclinada) Tj ET"),
        ]))
        let match = try #require(try await engine.text(page: 0).matches(of: "una linea inclinada").first)
        let span = TextSpan(ranges: [match], boxes: try await engine.boxes(of: [match], page: 0)[0])
        let image = try await engine.marking(span, as: .highlight, color: .yellow, page: 0).render(page: 0, scale: 2).image
        func shown(_ along: CGFloat, _ up: CGFloat) -> [Int] { rgb(image, CGPoint(x: 2 * (40 + along * 0.8 - up * 0.6), y: 2 * (300 - 40 - along * 0.6 - up * 0.8))) }
        #expect(shown(2, -2.5)[2] < 200 && shown(155, -2.5)[2] < 200)
        #expect(shown(80, 22) == [255, 255, 255] && shown(80, -10) == [255, 255, 255])
    }

    /// Hecha con otro programa: ventana de texto, respuesta, texto con formato y estructura que apunta a ella.
    @Test func deletedNoteLeavesNothing() async throws {
        let source = rawPDF([
            "<</Type/Catalog/Pages 2 0 R/StructTreeRoot<</Type/StructTreeRoot/K<</S/Annot/K<</Type/OBJR/Obj 5 0 R>>>>>>>>",
            "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Annots[8 0 R 5 0 R 6 0 R 7 0 R]>>",
            rawStream("0 0 10 10 re f"),
            "<</Type/Annot/Subtype/Text/Rect[50 50 70 70]/Contents(SECRETO-nota)/RC(SECRETO-rico)/Popup 6 0 R>>",
            "<</Type/Annot/Subtype/Popup/Rect[80 50 170 70]/Parent 5 0 R/Contents(SECRETO-ventana)>>",
            "<</Type/Annot/Subtype/Text/Rect[50 50 70 70]/F 2/IRT 5 0 R/Contents(SECRETO-respuesta)>>",
            "<</Type/Annot/Subtype/Square/Rect[100 100 150 150]/Contents(queda)>>",
        ])
        let engine = try await PDFEngine(data: source), found = try await engine.elements(page: 0)
        #expect(annotations(found).map(\.type) == [.shape(.rectangle), .note])
        let note = try #require(found.items.first { $0.isNote })
        let edited = everything(in: try await engine.changingText(of: note, page: 0, to: "nuevo").export(pages: [0]))
        #expect(!edited.contains("SECRETO-nota") && !edited.contains("SECRETO-rico") && !edited.contains("SECRETO-ventana"))
        let out = everything(in: try await engine.deleting(note, page: 0).export(pages: [0]))
        #expect(!out.contains("SECRETO") && out.contains("queda"))
    }

    @Test func protectedFilesToo() async throws {
        let engine = try await PDFEngine(data: makePDF(pages: 2, password: "clave"), password: "clave")
        #expect(try await engine.addingNote("hola", at: CGPoint(x: 50, y: 50), page: 1).elements(page: 1).lastAnnotation?.isNote == true)
    }

    /// Quitar una firma puesta sobre un escaneado no se lleva el texto reconocido del escaneado.
    @Test func removingASignatureKeepsTheScanText() async throws {
        let scan = rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<<\(helvetica)/XObject<</X 5 0 R>>>>>>",
            rawStream("q 300 0 0 200 0 0 cm /X Do Q BT 3 Tr /F 20 Tf 100 100 Td (reconocido) Tj ET"),
            rawStream("0123456789012345", "/Type/XObject/Subtype/Image/Width 4/Height 4/BitsPerComponent 8/ColorSpace/DeviceGray"),
        ])
        let engine = try await PDFEngine(data: scan), png = try #require(SignatureImage.png(strokes: [[CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 40)]], color: .black))
        let signed = try await engine.addingImage(NewImage(data: png), page: 0, in: CGRect(x: 80, y: 60, width: 150, height: 60))
        let signature = try #require(try await signed.elements(page: 0).lastImage)
        let removed = try await signed.deleting(signature, page: 0)
        #expect(try await removed.text(page: 0).matches(of: "reconocido").count == 1)
        // El texto sí se va con su propia imagen.
        let picture = try #require(try await removed.elements(page: 0).items.first { $0.kind == .image })
        #expect(try await removed.deleting(picture, page: 0).text(page: 0).isEmpty)
    }
}

@Suite struct SignatureTests {
    private func alphas(_ png: Data) throws -> (image: CGImage, clear: Double, solid: Double) {
        let image = try #require(SignatureImage.decode(png)), width = image.width, height = image.height
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var clear = 0, solid = 0
        for i in 0..<width * height { if bytes[i * 4 + 3] < 5 { clear += 1 } else if bytes[i * 4 + 3] > 229 { solid += 1 } }
        let total = Double(width * height)
        return (image, Double(clear) / total, Double(solid) / total)
    }

    @Test func drawnSignatureIsTransparentAndCropped() throws {
        #expect(SignatureImage.png(strokes: [], color: .black) == nil)
        #expect(SignatureImage.png(strokes: [[CGPoint(x: 5, y: 5)]], color: .black) != nil) // el punto de una i
        let png = try #require(SignatureImage.png(strokes: [[CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 60), CGPoint(x: 300, y: 100)]], color: .black))
        let (image, clear, solid) = try alphas(png)
        #expect(abs(image.width - 206 * 4) < 8 && image.height < 46 * 4 && clear > 0.6 && solid > 0.02)
    }

    /// Papel con sombra de lado a lado y algo de ruido.
    @Test func photoLosesThePaper() throws {
        let width = 800, height = 500
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for x in 0..<width { for y in stride(from: 0, to: height, by: 4) {
            let v = 0.95 - 0.45 * CGFloat(x) / CGFloat(width) + CGFloat((x * 7 + y * 13) % 5) * 0.008
            context.setFillColor(CGColor(srgbRed: v, green: v * 0.98, blue: v * 0.94, alpha: 1)); context.fill(CGRect(x: x, y: y, width: 1, height: 4))
        } }
        context.setStrokeColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.2, alpha: 1)); context.setLineWidth(6)
        context.move(to: CGPoint(x: 200, y: 200)); context.addCurve(to: CGPoint(x: 600, y: 300), control1: CGPoint(x: 300, y: 400), control2: CGPoint(x: 500, y: 100)); context.strokePath()
        let shaded = try #require(context.makeImage())
        let photo = try #require(encoded(shaded, as: .jpeg))
        let made = try #require(SignatureImage.png(photo: photo, color: .black)), (image, clear, solid) = try alphas(made)
        #expect(abs(image.width - 410) < 25 && image.height < 200 && clear > 0.85 && solid > 0.02, "\(image.width)x\(image.height) \(clear) \(solid)")
        // Un papel en blanco no es una firma.
        context.setFillColor(.white); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let empty = try #require(context.makeImage())
        let blank = try #require(encoded(empty, as: .png))
        #expect(SignatureImage.png(photo: blank, color: .black) == nil)
    }
}

@MainActor @Suite struct AnnotationModelTests {
    private func opened() async throws -> EditorModel {
        let folder = try tempFile(Data(), "x").deletingLastPathComponent().appendingPathComponent("firmas")
        let model = EditorModel(fonts: testFonts, signatures: SignatureStore(folder: folder))
        await model.open(try tempFile(notesPDF(), "libro.pdf"))
        return model
    }

    @Test func marksTheSelectedLineAndManagesNotes() async throws {
        let model = try await opened(), document = try #require(model.document), original = try Data(contentsOf: document.url)
        model.select(try await line(document.engine, "primera linea"))
        await model.startMarking(.underline)
        #expect(model.tool == .none && model.hasUnsavedChanges && model.errorMessage == nil)
        await model.startPlacingNote()
        model.placeNote(at: CGPoint(x: 150, y: 20))
        var request = try #require(model.noteRequest)
        await model.saveNote("  ", for: request)
        var current = try #require(model.document), found = try await current.elements(0)
        #expect(annotations(found).count == 1) // una nota vacía no se añade
        await model.saveNote("una nota", for: request)
        #expect(model.selection?.element.isNote == true && model.canDeleteSelection && !model.canReplaceImage && model.textFormat == nil)
        model.editNote()
        request = try #require(model.noteRequest)
        #expect(request.text == "una nota")
        await model.saveNote("cambiada", for: request)
        #expect(model.selection?.element.kind == .annotation(Annotation(type: .note, text: "cambiada")))
        await model.deleteSelection()
        current = try #require(model.document); found = try await current.elements(0)
        #expect(annotations(found).map(\.type) == [.mark(.underline)])
        for _ in 0..<4 { model.undo() }
        #expect(!model.hasUnsavedChanges)
        #expect(try Data(contentsOf: document.url) == original)
    }

    @Test func signs() async throws {
        let model = try await opened()
        await model.sign()
        #expect(model.isCreatingSignature && !model.hasSignature)
        let png = try #require(SignatureImage.png(strokes: [[CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 40)]], color: .black))
        #expect(await model.addSignature(png, saving: true))
        let first = try #require(model.selection?.element)
        #expect(first.kind == .image && first.bounds.width <= 151 && model.hasSignature)
        await model.sign() // la segunda vez no pregunta
        let signed = try #require(model.document), images = try await signed.elements(0).items.count { $0.kind == .image }
        #expect(images == 2)
        model.forgetSignature()
        #expect(!model.hasSignature)
    }

    #if os(macOS)
    /// Pasar el ratón por el texto lo marca; la herramienta sigue activa. Un clic en la marca la elige y otro, el texto.
    @Test func markingWithTheMouse() async throws {
        let model = try await opened()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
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
        func send(_ type: NSEvent.EventType, _ p: CGPoint) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: page.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type { case .leftMouseDown: page.mouseDown(with: event); case .leftMouseDragged: page.mouseDragged(with: event); default: page.mouseUp(with: event) }
        }
        await model.startMarking(.highlight)
        try await wait { page.tool == .mark }
        let engine = try #require(model.document).engine
        for text in ["primera linea", "segunda linea"] { // la segunda, sin esperar a la primera
            let box = try await line(engine, text).bounds
            try send(.leftMouseDown, CGPoint(x: box.minX + 1, y: box.midY)); try send(.leftMouseDragged, CGPoint(x: box.maxX - 1, y: box.midY)); try send(.leftMouseUp, CGPoint(x: box.maxX - 1, y: box.midY))
            try await Task.sleep(for: .milliseconds(30))
        }
        try await wait { (page.elements.map(annotations) ?? []).count == 2 }
        #expect(model.tool == .mark)
        model.cancelTool()
        try await wait { page.tool == .none }
        let box = try await line(engine, "primera linea").bounds, middle = CGPoint(x: box.midX, y: box.midY)
        try send(.leftMouseDown, middle); try send(.leftMouseUp, middle)
        guard case .annotation = model.selection?.element.kind else { Issue.record("no elige la marca"); return }
        try await wait { page.selected != nil }
        try send(.leftMouseDown, middle); try send(.leftMouseUp, middle)
        #expect(model.selection?.element.kind == .text("primera linea"))

        // Censurar: primero letras y después un recuadro, con la misma herramienta.
        await model.startRedacting(.text)
        #expect(model.tool == .none && model.hint != nil) // había una línea seleccionada
        try await wait { page.elements?.items.contains { $0.kind == .text("primera linea") } == false }
        await model.startRedacting(.text)
        try await wait { page.tool == .redact }
        let second = try await line(engine, "segunda linea").bounds
        try send(.leftMouseDown, CGPoint(x: second.minX + 1, y: second.midY)); try send(.leftMouseDragged, CGPoint(x: second.midX, y: second.midY)); try send(.leftMouseUp, CGPoint(x: second.midX, y: second.midY))
        try await wait { page.elements?.items.contains { $0.kind == .text("segunda linea") } == false }
        #expect(model.tool == .redact)
        model.redactionMode = .area
        try await wait { page.redactionMode == .area && !model.isEditing }
        let before = model.document?.engine
        try send(.leftMouseDown, CGPoint(x: 270, y: 90)); try send(.leftMouseDragged, CGPoint(x: 299, y: 190)); try send(.leftMouseUp, CGPoint(x: 250, y: 195))
        try await wait { model.document?.engine !== before && page.elements?.items.contains { $0.kind == .text("sube") } == false }
        #expect(model.errorMessage == nil)
        let left = try await #require(model.document).engine.plainText(page: 0)
        #expect(!left.contains("primera") && !left.contains("segunda") && left.contains("linea") && !left.contains("sube"))
        model.undo()
        #expect(model.document?.engine === before)
    }
    #endif
}

/// Con PDF reales: marca una línea y pone una nota en varias páginas, y lo quita todo.
@Suite struct AnnotationSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let clock = ContinuousClock(), engine = try await PDFEngine(data: try Data(contentsOf: file)), count = engine.pageSizes.count
        var bad: [String] = [], marks = 0, slowest = Duration.zero
        for page in stride(from: 1, to: count, by: max(1, count / 6)) {
            let found = try await engine.elements(page: page)
            guard let element = found.items.filter({ if case .text(let t) = $0.kind { t.count > 8 } else { false } }).randomElement(),
                  let span = try await engine.span(of: element, page: page) else { continue }
            let old = try await engine.render(page: page, scale: 1.5).image, mark = Mark.allCases[marks % 3]
            var marked = engine
            slowest = max(slowest, try await clock.measure { marked = try await engine.marking(span, as: mark, color: .pink, page: page) })
            marks += 1
            let area = span.boxes.reduce(element.bounds) { $0.union($1) }.insetBy(dx: -3, dy: -3)
            let new = try await marked.render(page: page, scale: 1.5).image
            let outside = pixelsChanged(old, new, outside: area, scale: 1.5), all = pixelsChanged(old, new, outside: .zero, scale: 1.5)
            if outside > 0 || all < 5 { bad.append("p\(page) \(mark) fuera \(outside) total \(all)") }
            let noted = try await marked.addingNote("nota", at: CGPoint(x: 100, y: 100), page: page), after = try await noted.elements(page: page)
            guard let note = after.lastAnnotation, note.isNote, after.textCount == found.textCount else { bad.append("p\(page) nota"); continue }
            let removed = try await noted.deleting(note, page: page)
            guard let left = try await removed.elements(page: page).lastAnnotation else { bad.append("p\(page) marca"); continue }
            if try await !same(removed.deleting(left, page: page), page, engine, page) { bad.append("p\(page) al quitar") }
        }
        print("MUESTRA ANOTAR \(file.lastPathComponent): \(marks) páginas, marcar ≤ \(slowest), problemas \(bad)")
        #expect(bad.isEmpty && marks > 3)
    }
}
