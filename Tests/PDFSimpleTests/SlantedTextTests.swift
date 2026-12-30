import CoreGraphics
import Foundation
import PDFKit
import Testing
#if os(macOS)
import AppKit
#endif
@testable import PDFEngine
@testable import PDFSimple

private let lines = ["Vecina de arriba, larga", "Linea inclinada entera", "Vecina de abajo, larga"]
/// Tres líneas seguidas en una página cuadrada; la del medio pasa por el centro.
private struct Slanted {
    let degrees: Double, rotate: Int, isGrouped: Bool
    var c: Double { cos(degrees * .pi / 180) }
    var s: Double { sin(degrees * .pi / 180) }
    var x: Double { 200 - 60 * c }
    var y: Double { 200 - 60 * s }
    var data: Data {
        let content = "BT /F 12 Tf \(c) \(s) \(-s) \(c) \(x) \(y) Tm 0 16 Td (\(lines[0])) Tj 0 -16 Td (\(lines[1])) Tj 0 -16 Td (\(lines[2])) Tj ET"
        return rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 400 400]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)/Resources<<\(helvetica)/XObject<</X 5 0 R>>>>>>",
            rawStream(isGrouped ? "/X Do" : content), rawStream(content, "/Type/XObject/Subtype/Form/BBox[0 0 400 400]/Resources<<\(helvetica)>>"),
        ])
    }
    /// Un punto de la página a lo largo de la línea del medio y hacia arriba.
    func at(_ along: Double, _ up: Double) -> CGPoint { CGPoint(x: x + along * c - up * s, y: y + along * s + up * c) }
}

@Suite struct SlantedTextTests {
    @Test(arguments: [2.0, 10, 37, 45, 100, 215], [(0, false), (90, false), (0, true)])
    func shapesFollowTheLine(degrees: Double, place: (rotate: Int, isGrouped: Bool)) async throws {
        let page = Slanted(degrees: degrees, rotate: place.rotate, isGrouped: place.isGrouped), engine = try await PDFEngine(data: page.data)
        let toView = try await engine.viewToPage(page: 0).inverted(), text = try await engine.text(page: 0)
        func at(_ along: Double, _ up: Double) -> CGPoint { page.at(along, up).applying(toView) }
        func check(_ shapes: [TextShape], from: Double, to: Double) throws {
            #expect(shapes.count == 1)
            let shape = try #require(shapes.first)
            #expect(shape.isSlanted && shape.contains(at(from + 1, 4)) && shape.contains(at(to - 1, 4)))
            // Ni las líneas vecinas ni más allá de los extremos.
            for along in [from + 1, (from + to) / 2, to - 1] { #expect(!shape.contains(at(along, 14)) && !shape.contains(at(along, -6))) }
            #expect(!shape.contains(at(from - 2, 4)) && !shape.contains(at(to + 3, 4)))
        }
        // La fuente de los tests avanza medio tamaño en cada letra.
        let width = 6 * Double(lines[1].count)
        let match = try #require(text.matches(of: lines[1]).first)
        try check(try await engine.shapes(of: [match], page: 0)[0], from: 0, to: width)
        // Con el ratón, de punta a punta de la línea.
        let span = try #require(try await engine.span(from: at(2, 4), to: at(width - 2, 4), page: 0))
        #expect(span.ranges == [match])
        try check(span.shapes, from: 0, to: width)
        guard !place.isGrouped else { return }
        // Al tocar cada línea se selecciona esa, aunque sus recuadros derechos se solapen.
        let found = try await engine.elements(page: 0)
        for along in [3, width / 2, width - 3] {
            for (i, up) in [20.0, 4, -12].enumerated() { #expect(found.element(at: at(along, up))?.kind == .text(lines[i])) }
        }
        try check(try #require(found.element(at: at(width / 2, 4))).outline, from: 0, to: width)
        // Una marca se selecciona por su línea.
        let marked = try await engine.marking(span, as: .highlight, color: .yellow, page: 0), mark = try #require(try await marked.elements(page: 0).lastAnnotation)
        try check(mark.outline, from: 0, to: width)
    }

    @Test func straightTextKeepsItsBox() async throws {
        let engine = try await PDFEngine(data: Slanted(degrees: 0, rotate: 0, isGrouped: false).data), found = try await engine.elements(page: 0)
        #expect(found.items.count == 3 && found.items.allSatisfy { $0.outline == [TextShape($0.bounds)] })
        let match = try #require(try await engine.text(page: 0).matches(of: lines[1]).first)
        #expect(try await engine.shapes(of: [match], page: 0)[0].allSatisfy { !$0.isSlanted })
    }

    @Test func dragKeepsTheShape() async throws {
        let page = Slanted(degrees: 30, rotate: 0, isGrouped: false), found = try await PDFEngine(data: page.data).elements(page: 0)
        let line = try #require(found.items.first { $0.kind == .text(lines[1]) })
        var drag = Drag(element: line, corner: nil, start: .zero, target: line.bounds)
        drag.update(to: CGPoint(x: 10, y: -7), page: CGRect(x: 0, y: 0, width: 400, height: 400), freely: false)
        for (a, b) in zip(drag.outline[0].corners, line.outline[0].corners) { #expect(abs(a.x - b.x - 10) < 0.01 && abs(a.y - b.y + 7) < 0.01) }
        #expect(!line.touches(CGPoint(x: line.bounds.minX + 2, y: line.bounds.minY + 2), margin: 3))
    }

    @Test(arguments: [2.0, 30, 80, 100, 180.5, 215, 330]) func writingLineIsNeverUpsideDown(degrees: Double) async throws {
        let page = Slanted(degrees: degrees, rotate: 0, isGrouped: false), found = try await PDFEngine(data: page.data).elements(page: 0)
        let element = try #require(found.items.first { $0.kind == .text(lines[1]) }), line = try #require(WritingLine(element.outline))
        #expect(abs(line.angle) <= .pi / 2 && abs(sin(2 * line.angle) + sin(2 * degrees * .pi / 180)) < 0.02)
        #expect(abs(line.length - 132) < 2 && abs(line.height - 11.4) < 0.5)
        // El centro del campo queda en el centro de la línea si mide lo mismo.
        let middle = page.at(66, 3.3), center = line.center(width: line.length, before: 0)
        #expect(hypot(center.x - middle.x, center.y - (400 - middle.y)) < 1)
        #expect(WritingLine([TextShape(element.bounds)]) == nil)
    }

    #if os(macOS)
    /// El campo se abre girado sobre la línea, crece con ella y guarda lo escrito.
    @MainActor @Test(arguments: [30.0, -50, 215]) func editsOnTheLine(degrees: Double) async throws {
        let page = Slanted(degrees: degrees, rotate: 0, isGrouped: false), file = try tempFile(page.data, "inclinado.pdf"), model = EditorModel(fonts: testFonts)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        await model.open(file)
        let found = try #require(try await model.document?.elements(0)), element = try #require(found.items.first { $0.kind == .text(lines[1]) })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = PageView(model: model)
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        window.contentView?.addSubview(view)
        view.content = .image(try #require(try await model.document?.engine.render(page: 0, scale: 2).image))
        view.elements = found
        model.select(element)
        view.selected = element
        view.beginEditing(element)
        let editor = try #require(view.editor)
        func at(_ along: Double, _ up: Double) -> CGPoint { let p = page.at(along, up); return editor.convert(CGPoint(x: p.x, y: 400 - p.y), from: view) }
        // Cubre la línea de punta a punta, y no el centro de las vecinas.
        func check(_ name: String) throws {
            #expect(editor.bounds.contains(at(1, 3)) && editor.bounds.contains(at(131, 3)))
            // La zona donde se escribe, dentro del campo, no se sale de él: taparía la página.
            let inside = try #require(editor.currentEditor()?.superview)
            #expect(editor.bounds.insetBy(dx: -1, dy: -1).contains(inside.frame) && inside.frame.height > 10)
            #expect(!editor.bounds.contains(at(66, 18.5)) && !editor.bounds.contains(at(66, -12.5)))
            guard let folder = ProcessInfo.processInfo.environment["SLANTED_OUT"] else { return }
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/campo\(Int(degrees))\(name).png"))
        }
        try check("")
        let before = editor.bounds.width
        editor.currentEditor()?.string = "Linea inclinada entera, larga"
        editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: editor))
        #expect(editor.bounds.width > before)
        try check("-largo")
        await model.finishTextEditing()
        #expect(view.editor == nil && model.errorMessage == nil)
        #expect(try await model.document?.elements(0).items.contains { $0.kind == .text("Linea inclinada entera, larga") && $0.outline[0].isSlanted } == true)
    }

    /// Lo que se dibuja de verdad en la página.
    @MainActor @Test func theViewDrawsIt() async throws {
        let page = Slanted(degrees: 30, rotate: 0, isGrouped: false), file = try tempFile(page.data, "inclinado.pdf"), model = EditorModel(fonts: testFonts)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        await model.open(file)
        let engine = try #require(model.document?.engine), match = try #require(try await engine.text(page: 0).matches(of: lines[1]).first)
        let view = PageView(model: model)
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        func drawn(_ name: String) throws -> CGImage {
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let folder = ProcessInfo.processInfo.environment["SLANTED_OUT"] { try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/\(name).png")) }
            return try #require(bitmap.cgImage)
        }
        func isWhite(_ image: CGImage, _ along: Double, _ up: Double) -> Bool {
            let p = page.at(along, up), k = Double(image.width) / 400
            return pixel(image, Int(p.x * k), Int((400 - p.y) * k)).prefix(3).allSatisfy { $0 > 250 }
        }
        view.content = .image(try await engine.render(page: 0, scale: 2).image)
        view.matchBoxes = try await engine.shapes(of: [match], page: 0)
        view.currentMatch = 0
        var image = try drawn("busqueda")
        #expect(!isWhite(image, 1, -1.8) && !isWhite(image, 110, -1.8) && isWhite(image, 60, 12.6) && isWhite(image, 60, -5.6))
        view.matchBoxes = []
        view.selected = try await engine.elements(page: 0).items.first { $0.kind == .text(lines[1]) }
        image = try drawn("seleccion")
        #expect(!isWhite(image, 1, -1.8) && !isWhite(image, 110, -1.8) && isWhite(image, 60, 12.6))
    }
    #endif
}
