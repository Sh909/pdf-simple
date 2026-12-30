#if os(iOS)
import ImageIO
import PDFKit
import SwiftUI
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import PDFEngine
@testable import PDFSimple

/// La pantalla de la app, en una ventana de verdad.
@MainActor private final class Screen {
    let model: EditorModel
    let window: UIWindow
    var scroll: PageScrollView? { model.pageArea as? PageScrollView }

    init(_ model: EditorModel) throws {
        self.model = model
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: MainView(model: model))
        window.makeKeyAndVisible()
    }

    func view() throws -> PageScrollView {
        let found = scroll
        return try #require(found)
    }

    func wait(_ what: Comment = "", _ ready: () throws -> Bool) async throws {
        for _ in 0..<500 {
            if try ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(try ready(), what)
    }

    /// Página dibujada y analizada.
    @discardableResult func ready() async throws -> PageView {
        try await wait("la página no aparece") { scroll?.pageView.elements != nil && scroll?.pageView.isSharp == true }
        return try view().pageView
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        model.close()
    }
}

@MainActor private func onScreen(_ data: Data, _ name: String = "doc.pdf", _ run: (Screen, PageView, URL) async throws -> Void) async throws {
    let url = try tempFile(data, name), model = EditorModel(fonts: testFonts)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    await model.open(url)
    let screen = try Screen(model)
    defer { screen.close() }
    try await run(screen, try await screen.ready(), url)
    // Regla 1: el original nunca se modifica.
    #expect(try Data(contentsOf: url) == data)
}

@MainActor private func item(_ page: PageView, _ text: String) throws -> PageElement {
    try #require(page.elements?.items.first { if case .text(let found) = $0.kind { found == text } else { false } }, "no está «\(text)»")
}
@MainActor private func image(_ page: PageView) throws -> PageElement { try #require(page.elements?.items.first { $0.kind == .image }) }
private extension CGRect { var middle: CGPoint { CGPoint(x: midX, y: midY) } }

/// En serie: comparten la pantalla y el teclado.
@Suite(.serialized) enum TouchInterface {}

/// Lo que se hace con el dedo sobre la página.
extension TouchInterface { @MainActor @Suite struct TouchTests {
    /// El panel de impresión del sistema se abre, y cerrarlo devuelve el control a la app.
    @Test func opensThePrintPanel() async throws {
        try await onScreen(makePDF(pages: 3)) { screen, _, _ in
            let root = try #require(screen.window.rootViewController), done = Task { await screen.model.printPages() }
            try await screen.wait("el panel no aparece") { root.presentedViewController != nil }
            try await Task.sleep(for: .seconds(1))
            UIPrintInteractionController.shared.dismiss(animated: false)
            await done.value
            #expect(screen.model.pageCount == 3 && screen.model.canPrint && screen.model.errorMessage == nil)
        }
    }

    /// Un toque selecciona; otro, edita. La copia lleva lo nuevo y no conserva lo anterior.
    @Test func tappingTwiceEditsTheLine() async throws {
        try await onScreen(elementsPDF()) { screen, page, url in
            let model = screen.model, line = try item(page, "SECRETO uno")
            page.tap(at: line.bounds.middle)
            #expect(model.selection?.element == line && screen.scroll?.editor == nil)
            try await screen.wait { page.selected == line }
            page.tap(at: line.bounds.middle)
            let editor = try #require(screen.scroll?.editor as? LineEditor)
            #expect(editor.text == "SECRETO uno" && editor.isFirstResponder && model.isEditingText)
            // Se acerca para que la letra se pueda leer, y el campo cabe en la pantalla.
            let scroll = try screen.view()
            #expect(try #require(editor.font).pointSize >= 13 && editor.frame.width <= scroll.bounds.width)
            editor.text = "Publico uno"
            #expect(!editor.textFieldShouldReturn(editor))
            try await screen.wait { model.canUndo && !model.isEditing && !model.isEditingText }
            #expect(screen.scroll?.editor == nil && model.errorMessage == nil)
            let folder = url.deletingLastPathComponent()
            #expect(await model.saveCopy(in: folder))
            let copy = try Data(contentsOf: try #require(model.savedCopy))
            #expect(PDFDocument(data: copy)?.page(at: 0)?.string?.contains("Publico uno") == true)
            #expect(!everything(in: copy).contains("SECRETO"))
        }
    }

    /// En una línea inclinada, el campo va girado con ella y sigue ahí al acercarse.
    @Test(arguments: [30.0, -60]) func editsASlantedLine(degrees: Double) async throws {
        let a = degrees * .pi / 180, c = cos(a), s = sin(a)
        let data = rawPDF(["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 400 400]>>",
                           "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<<\(helvetica)>>>>", rawStream("BT /F 12 Tf \(c) \(s) \(-s) \(c) 200 200 Tm (inclinada) Tj ET")])
        try await onScreen(data) { screen, page, _ in
            let model = screen.model, line = try item(page, "inclinada"), spot = CGPoint(x: 200 + 27 * c - 3 * s, y: 200 - 27 * s - 3 * c)
            page.tap(at: spot)
            try await screen.wait { page.selected == line }
            page.tap(at: spot)
            let editor = try #require(screen.scroll?.editor as? LineEditor), scroll = try screen.view()
            func covers() -> Bool {
                [2.0, 52].allSatisfy { editor.bounds.contains(editor.convert(CGPoint(x: 200 + $0 * c - 3 * s, y: 200 - $0 * s - 3 * c), from: page)) }
            }
            #expect(abs(atan2(editor.transform.b, editor.transform.a) + a) < 0.02 && covers())
            if let folder = ProcessInfo.processInfo.environment["SLANTED_OUT"] {
                try UIGraphicsImageRenderer(bounds: screen.window.bounds).pngData { _ in screen.window.drawHierarchy(in: screen.window.bounds, afterScreenUpdates: true) }.write(to: URL(fileURLWithPath: folder + "/ios\(Int(degrees)).png"))
            }
            scroll.zoomScale = min(scroll.zoomScale * 1.2, scroll.maximumZoomScale)
            #expect(covers())
            editor.text = "cambiada"
            await model.finishTextEditing()
            #expect(model.errorMessage == nil)
            #expect(try await model.document?.elements(0).items.map(\.kind) == [.text("cambiada")])
        }
    }

    /// En un grupo, el segundo toque cambia el texto que hay debajo del dedo.
    @Test func tapsReachInsideAGroup() async throws {
        let data = rawPDF(["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>",
                           "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</XObject<</G 5 0 R>>>>>>", rawStream("/G Do"),
                           rawStream("BT /F 20 Tf 10 150 Td (dentro) Tj 0 -40 Td (tambien) Tj ET", "/Type/XObject/Subtype/Form/BBox[0 0 300 200]/Resources<<\(helvetica)>>")])
        try await onScreen(data) { screen, page, _ in
            let model = screen.model, spot = CGPoint(x: 30, y: 85)
            page.tap(at: spot)
            #expect(model.selection?.element.kind == .group)
            try await screen.wait { page.selected?.kind == .group }
            page.tap(at: spot)
            try await screen.wait { page.selected?.kind == .text("tambien") }
            #expect(screen.scroll?.editor == nil && model.canDeleteSelection && !model.hasUnsavedChanges)
            page.tap(at: spot)
            try await screen.wait { screen.scroll?.editor != nil }
            let editor = try #require(screen.scroll?.editor as? LineEditor)
            #expect(editor.text == "tambien" && !model.hasUnsavedChanges)
            editor.text = "cambiado"
            await model.finishTextEditing()
            let kinds = try await model.document?.elements(0).items.map(\.kind)
            #expect(kinds == [.text("dentro"), .text("cambiado")] && model.errorMessage == nil)
        }
    }

    /// VoiceOver abre un grupo, recorre sus partes, cambia una y vuelve atrás.
    @Test func voiceOverReachesThePartsOfAGroup() async throws {
        let data = rawPDF(["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>",
                           "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</XObject<</G 5 0 R>>>>>>", rawStream("/G Do"),
                           rawStream("BT /F 20 Tf 10 150 Td (dentro) Tj 0 -40 Td (tambien) Tj ET", "/Type/XObject/Subtype/Form/BBox[0 0 300 200]/Resources<<\(helvetica)>>")])
        try await onScreen(data) { screen, page, _ in
            let model = screen.model
            func spoken() -> [ElementAccessibility] { page.accessibilityElements?.compactMap { $0 as? ElementAccessibility } ?? [] }
            func names() -> [String?] { spoken().map { $0.accessibilityLabel } }
            #expect(names() == ["Contenido agrupado"] && spoken()[0].accessibilityHint == "Toca dos veces para recorrer sus partes.")
            #expect(spoken()[0].accessibilityActivate())
            try await screen.wait { names() == ["dentro", "tambien"] && page.selected != nil }
            #expect(page.selected?.kind == .text("dentro") && spoken()[0].accessibilityTraits.contains(.selected) && !model.hasUnsavedChanges)
            // El gesto de volver atrás.
            #expect(spoken()[1].accessibilityPerformEscape())
            try await screen.wait { names() == ["Contenido agrupado"] }
            #expect(spoken()[0].accessibilityActivate())
            try await screen.wait { names().count == 2 }
            let before = spoken()[1].element.bounds, right = try #require(spoken()[1].accessibilityCustomActions?.first { $0.name == "Mover a la derecha" })
            #expect(right.actionHandler?(right) == true)
            try await screen.wait { model.canUndo && !model.isEditing && model.selection != nil }
            let moved = try #require(model.selection)
            #expect(moved.element.kind == .text("tambien") && moved.group == nil && abs(moved.element.bounds.minX - before.minX - 10) < 0.1 && model.errorMessage == nil)
        }
    }

    @Test func cancellingLeavesTheDocumentAlone() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let line = try item(page, "queda")
            screen.model.select(line)
            page.beginEditing(line)
            let editor = try #require(screen.scroll?.editor as? LineEditor)
            editor.text = "otra cosa"
            await screen.model.finishTextEditing(cancel: true)
            #expect(!screen.model.canUndo && screen.scroll?.editor == nil)
        }
    }

    /// El texto nuevo queda donde se veía el campo, también con la página girada.
    @Test(arguments: [0, 90]) func newTextStaysWhereItWasTouched(rotate: Int) async throws {
        try await onScreen(elementsPDF(rotate: rotate)) { screen, page, _ in
            let model = screen.model
            await model.startPlacingText()
            try await screen.wait { page.tool == .text }
            let spot = CGPoint(x: 60, y: 90)
            page.tap(at: spot)
            let editor = try #require(screen.scroll?.editor as? LineEditor)
            #expect(model.isAddingText)
            editor.text = "Hola"
            var style = NewText.Style()
            (style.size, style.family, style.isBold) = (24, .times, true)
            model.chooseStyle(style)
            try await screen.wait { editor.pageFontSize == 24 }
            await model.finishTextEditing()
            #expect(model.errorMessage == nil)
            let added = try #require(try await model.document?.engine.scan(page: 0).texts.last)
            #expect(added.text == "Hola" && added.size == 24 && added.font.bold && added.font.serif)
            #expect(abs(added.bounds.minX - spot.x) < 3 && added.bounds.minY < spot.y && added.bounds.maxY > spot.y, "\(added.bounds)")
        }
    }

    /// Solo se arrastra lo ya seleccionado. En otro caso el dedo desplaza la página.
    @Test func draggingMovesOnlyTheSelection() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let model = screen.model, before = try image(page).bounds, start = before.middle, end = CGPoint(x: start.x + 60, y: start.y - 30)
            #expect(!page.beginDrag(from: start, to: end))
            page.tap(at: start)
            try await screen.wait { page.selected?.kind == .image }
            #expect(!page.beginDrag(from: CGPoint(x: before.maxX + 80, y: before.midY), to: end))
            #expect(page.beginDrag(from: start, to: start))
            page.dragged(to: end)
            page.endDrag()
            try await screen.wait { model.canUndo && !model.isEditing && page.selected != nil && page.selected?.bounds != before }
            let after = try #require(page.selected).bounds
            #expect(abs(after.minX - before.minX - 60) < 0.1 && abs(after.minY - before.minY + 30) < 0.1 && abs(after.width - before.width) < 0.1)
            // Desde una esquina cambia el tamaño, con la misma proporción.
            let corner = CGPoint(x: after.maxX, y: after.maxY)
            try await screen.wait("no se puede cambiar el tamaño") { page.beginDrag(from: corner, to: corner) }
            page.dragged(to: CGPoint(x: corner.x + 25, y: corner.y + 20))
            page.endDrag()
            try await screen.wait { !model.isEditing && page.selected != nil && page.selected?.bounds != after }
            let bigger = try #require(page.selected).bounds
            #expect(abs(bigger.width / bigger.height - after.width / after.height) < 0.01 && bigger.width > after.width + 20 && abs(bigger.minX - after.minX) < 0.1)
        }
    }

    @Test func tapsNearSmallTextCount() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let line = try item(page, "columna"), zoom = try screen.view().zoomScale
            page.tap(at: CGPoint(x: line.bounds.midX, y: line.bounds.minY - 8 / zoom))
            #expect(screen.model.selection?.element == line)
            page.tap(at: CGPoint(x: line.bounds.midX, y: line.bounds.minY - 40 / zoom))
            #expect(screen.model.selection == nil)
        }
    }

    /// Un dedo marca y dos desplazan. Un toque elige la marca y otro, el texto de debajo.
    @Test func markingWithAFinger() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let model = screen.model, scroll = try screen.view(), line = try item(page, "columna").bounds
            await model.startMarking(.highlight)
            try await screen.wait { page.tool == .mark }
            #expect(scroll.panGestureRecognizer.minimumNumberOfTouches == 2)
            #expect(page.beginDrag(from: CGPoint(x: line.minX + 1, y: line.midY), to: line.middle))
            page.dragged(to: CGPoint(x: line.maxX - 1, y: line.midY))
            page.endDrag()
            func isMark(_ element: PageElement?) -> Bool { if case .annotation = element?.kind { true } else { false } }
            try await screen.wait { page.elements?.items.contains(where: isMark) == true }
            model.cancelTool()
            try await screen.wait { page.tool == .none }
            #expect(scroll.panGestureRecognizer.minimumNumberOfTouches == 1)
            page.tap(at: line.middle)
            #expect(isMark(model.selection?.element))
            try await screen.wait { isMark(page.selected) }
            page.tap(at: line.middle)
            #expect(model.selection?.element.kind == .text("columna"))
        }
    }

    /// Un dedo dibuja y un toque pone un punto. Después, la forma seleccionada se arrastra.
    @Test func drawingWithAFinger() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let model = screen.model, scroll = try screen.view()
            func shapes() -> [Annotation.Kind] { (page.elements?.items ?? []).compactMap { if case .annotation(let a) = $0.kind { a.type } else { nil } } }
            await model.startDrawing()
            try await screen.wait { page.tool == .draw }
            #expect(scroll.panGestureRecognizer.minimumNumberOfTouches == 2)
            #expect(page.beginDrag(from: CGPoint(x: 40, y: 120), to: CGPoint(x: 50, y: 125)))
            page.dragged(to: CGPoint(x: 120, y: 160))
            page.endDrag()
            #expect(model.drafts.count == 1)
            try await screen.wait { shapes() == [.shape(.arrow)] && model.drafts.isEmpty }
            model.drawingStyle.shape = .freehand
            try await screen.wait { page.drawingStyle.shape == .freehand }
            page.tap(at: CGPoint(x: 150, y: 100))
            page.tap(at: CGPoint(x: 160, y: 100))
            #expect(model.drafts.last?.drawing.strokes.count == 2)
            try await screen.wait { shapes() == [.shape(.arrow), .shape(.freehand)] }
            model.cancelTool()
            try await screen.wait { page.tool == .none && page.isSharp }
            #expect(scroll.panGestureRecognizer.minimumNumberOfTouches == 1)
            let arrow = try #require(page.elements?.items.first { $0.kind == .annotation(Annotation(type: .shape(.arrow), text: "")) })
            model.select(arrow)
            try await screen.wait { page.selected == arrow }
            let middle = arrow.bounds.middle
            #expect(page.beginDrag(from: middle, to: middle))
            page.dragged(to: CGPoint(x: middle.x + 30, y: middle.y + 20))
            page.endDrag()
            try await screen.wait { page.selected.map { abs($0.bounds.minX - arrow.bounds.minX - 30) < 1 && abs($0.bounds.minY - arrow.bounds.minY - 20) < 1 } == true }
            #expect(model.errorMessage == nil)
        }
    }

    /// Duplicar desde la barra deja seleccionada la copia. Los botones caben en el iPhone más estrecho.
    @Test func duplicatingAndTheBar() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let model = screen.model, line = try item(page, "columna")
            model.select(line)
            try await screen.wait { page.selected == line }
            #expect(await model.duplicateSelection())
            try await screen.wait { page.selected.map { $0.kind == line.kind && $0.objects != line.objects } == true }
            #expect(model.errorMessage == nil)
            try await screen.wait { page.elements?.items.count { $0.kind == line.kind } == 2 }
        }
        let model = EditorModel(), elements = try await PDFEngine(data: elementsPDF()).elements(page: 0)
        for element in elements.items where element.isEditable {
            let bar = UIHostingController(rootView: SelectionBar(model: model, element: element))
            #expect(bar.sizeThatFits(in: CGSize(width: 320, height: 200)).width <= 320)
        }
        for text in ["", String(repeating: "Un comentario largo. ", count: 8)] {
            let bar = UIHostingController(rootView: AnnotationBar(model: model, annotation: Annotation(type: .note, text: text)))
            #expect(bar.sizeThatFits(in: CGSize(width: 320, height: 300)).width <= 320)
        }
    }

    /// Una columna japonesa se edita en un campo horizontal, y el texto nuevo a su lado también sale vertical.
    @Test func editingAColumn() async throws {
        try await onScreen(downward()) { screen, page, _ in
            let model = screen.model, column = try item(page, "名前はまだ無い。")
            func hasColumn(_ text: String) -> Bool { page.elements?.items.contains { $0.isVertical && $0.kind == .text(text) } == true }
            model.select(column)
            try await screen.wait { page.selected == column }
            page.beginEditing(column)
            let editor = try #require(screen.view().subviews.compactMap { $0 as? LineEditor }.first)
            #expect(editor.text == "名前はまだ無い。" && editor.frame.width > editor.frame.height)
            editor.text = "名前はまだ有る。"
            await model.finishTextEditing()
            try await screen.wait { hasColumn("名前はまだ有る。") }
            #expect(model.errorMessage == nil)
            await model.startPlacingText()
            try await screen.wait { page.tool == .text }
            page.tap(at: CGPoint(x: 60, y: 60))
            try await screen.wait { model.isAddingText }
            #expect(model.isVerticalText)
            let new = try #require(screen.view().subviews.compactMap { $0 as? LineEditor }.first)
            new.text = "追記"
            await model.finishTextEditing()
            try await screen.wait { hasColumn("追記") }
        }
    }

    /// Un dedo censura letras o dibuja un recuadro, y dos desplazan.
    @Test func redactingWithAFinger() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let model = screen.model, scroll = try screen.view(), line = try item(page, "columna").bounds
            func has(_ text: String) -> Bool { page.elements?.items.contains { if case .text(let t) = $0.kind { t.contains(text) } else { false } } == true }
            await model.startRedacting(.text)
            try await screen.wait { page.tool == .redact }
            #expect(scroll.panGestureRecognizer.minimumNumberOfTouches == 2)
            #expect(page.beginDrag(from: CGPoint(x: line.minX + 1, y: line.midY), to: line.middle))
            page.dragged(to: CGPoint(x: line.maxX - 1, y: line.midY))
            page.endDrag()
            try await screen.wait { page.elements != nil && !has("columna") && !model.isEditing }
            model.redactionMode = .area
            try await screen.wait { page.redactionMode == .area }
            #expect(page.beginDrag(from: CGPoint(x: 2, y: 20), to: CGPoint(x: 50, y: 40)))
            page.dragged(to: CGPoint(x: 140, y: 60))
            page.endDrag()
            try await screen.wait { page.elements != nil && !has("SECRETO") && !model.isEditing }
            #expect(has("queda") && model.errorMessage == nil && model.tool == .redact)
            model.cancelTool()
            try await screen.wait { page.tool == .none }
            #expect(scroll.panGestureRecognizer.minimumNumberOfTouches == 1)
        }
    }

    /// Pasar al campo siguiente guarda el anterior, y la página cambia sin cerrar el que se está escribiendo.
    @Test func fillsAFormWithTheKeyboardButtons() async throws {
        let form = rawPDF([
            "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[5 0 R 6 0 R 7 0 R]/DR<<\(helvetica)>>/DA(/F 12 Tf 0 g)>>>>",
            "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 300]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<<\(helvetica)>>/Annots[5 0 R 6 0 R 7 0 R]>>", rawStream("BT /F 10 Tf 20 285 Td (Ficha) Tj ET"),
            "<</Type/Annot/Subtype/Widget/F 4/FT/Tx/T(nombre)/Rect[20 240 180 260]/DA(/F 12 Tf 0 g)>>",
            "<</Type/Annot/Subtype/Widget/F 4/FT/Tx/T(codigo)/MaxLen 3/Rect[20 200 180 220]/DA(/F 12 Tf 0 g)>>",
            "<</Type/Annot/Subtype/Widget/F 4/FT/Btn/T(acepto)/Rect[20 160 34 174]/AS/Off/MK<</BC[0]>>>>",
        ])
        try await onScreen(form, "ficha.pdf") { screen, page, _ in
            let model = screen.model
            @MainActor func line(_ editor: (any PageEditor)?) -> UITextField? {
                for view in editor?.subviews ?? [] { if let field = view as? UITextField { return field } }
                return nil
            }
            @MainActor func button(_ title: String) throws -> UIBarButtonItem {
                let accessory = line(screen.scroll?.editor)?.inputAccessoryView, bar = try #require(accessory as? UIToolbar)
                return try #require(bar.items?.first { $0.title == title || $0.primaryAction?.title == title })
            }
            @MainActor func press(_ title: String) throws { let item = try button(title); try #require(item.primaryAction).performWithSender(item, target: nil) }
            page.tap(at: try #require(page.fields.first { $0.name == "nombre" }).bounds.middle)
            let first = try #require(screen.scroll?.editor)
            line(first)?.text = "Ana"
            try press("Campo siguiente")
            let second = try #require(screen.scroll?.editor)
            #expect(second !== first)
            // Como el teclado: no deja pasar del límite de letras del campo.
            line(second)?.insertText("12345")
            #expect(line(second)?.text == "123")
            try await screen.wait { model.pendingFills == 0 }
            #expect(screen.scroll?.editor === second)
            try press("Listo")
            try await screen.wait { model.pendingFills == 0 && !model.isEditing }
            page.tap(at: try #require(page.fields.first { $0.name == "acepto" }).bounds.middle)
            try await screen.wait { model.pendingFills == 0 && !model.isEditing }
            let engine = try #require(model.document?.engine), fields = try await engine.form().fields
            #expect(fields.first { $0.name == "nombre" }?.values == ["Ana"] && fields.first { $0.name == "acepto" }?.isOn == true)
            #expect(fields.first { $0.name == "codigo" }?.values == ["123"])
        }
    }

    /// Si la vista se retira con un campo abierto, lo escrito no se pierde.
    @Test func leavingTheScreenKeepsWhatWasWritten() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let line = try item(page, "queda")
            screen.model.select(line)
            page.beginEditing(line)
            (screen.scroll?.editor as? LineEditor)?.text = "sigue"
            screen.window.rootViewController = nil
            try await screen.wait { screen.model.canUndo && !screen.model.isEditing }
            let engine = try #require(screen.model.document?.engine), found = try await engine.elements(page: 0).items
            #expect(found.contains { $0.kind == .text("sigue") } && !found.contains { $0.kind == .text("queda") })
        }
    }
} }

/// Lo que se ve: zoom, giro, búsqueda, miniaturas y VoiceOver.
extension TouchInterface { @MainActor @Suite struct TouchViewTests {
    /// Al ampliar se dibuja aparte lo visible; al editar, también se renueva.
    @Test func zoomDrawsTheVisiblePart() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let scroll = try screen.view(), model = screen.model
            #expect(scroll.renderedDetail == nil && scroll.contentSize.width <= scroll.bounds.width)
            model.setScale(8)
            try await screen.wait("sin detalle") { scroll.renderedDetail?.contains(scroll.visiblePage) == true && scroll.zoomScale == 8 }
            #expect(!scroll.visiblePage.isEmpty && scroll.visiblePage != page.bounds)
            model.zoom = .fit
            try await screen.wait { scroll.renderedDetail == nil && scroll.zoomScale < 8 }
            // La página queda centrada.
            #expect(abs(scroll.contentInset.left - (scroll.bounds.width - scroll.contentSize.width) / 2) < 1)
        }
    }

    @Test func swipingTurnsThePageOnlyWhenItFits() async throws {
        try await onScreen(makePDF(pages: 3)) { screen, _, _ in
            let model = screen.model, scroll = try screen.view()
            scroll.turnPage(1)
            #expect(model.currentPage == 1)
            try await screen.ready()
            model.setScale(6)
            try await screen.wait { scroll.zoomScale == 6 }
            scroll.turnPage(1)
            #expect(model.currentPage == 1)
        }
    }

    @Test func followsTheRotation() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let before = page.bounds.size
            await screen.model.rotatePage(at: 0, clockwise: true)
            try await screen.wait { page.bounds.size == CGSize(width: before.height, height: before.width) && page.isSharp && page.elements != nil }
            let line = try item(page, "columna").bounds
            #expect(line.height > line.width)
        }
    }

    @Test func showsTheMatch() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let model = screen.model, scroll = try screen.view()
            model.setScale(4)
            try await screen.wait { scroll.zoomScale == 4 }
            scroll.contentOffset = .zero
            #expect(!scroll.visiblePage.contains(try item(page, "columna").bounds))
            await model.startSearch()
            model.search.query = "columna"
            try await screen.wait("el resultado no se ve") { page.currentMatchBox.map(scroll.visiblePage.insetBy(dx: -1, dy: -1).contains) == true }
            #expect(page.matchBoxes.count == 1)
            model.search.close()
            try await screen.wait { page.matchBoxes.isEmpty }
        }
    }

    /// Cambiar de documento, borrar y deshacer con las miniaturas a la vista.
    @Test func switchingDocumentsKeepsViewsConsistent() async throws {
        let model = EditorModel(fonts: testFonts), screen = try Screen(model)
        defer { screen.close() }
        for pages in [3, 40, 2, 60] {
            await model.open(try tempFile(makePDF(pages: pages), "\(pages).pdf"))
            try await screen.ready()
            model.goToPage(pages - 1)
            try await Task.sleep(for: .milliseconds(40))
            model.deleteCurrentPage()
            try await Task.sleep(for: .milliseconds(40))
            model.undo()
            try await Task.sleep(for: .milliseconds(40))
            #expect(model.pageCount == pages)
        }
    }

    @Test func voiceOverSeesTheElements() async throws {
        try await onScreen(elementsPDF()) { screen, page, _ in
            let model = screen.model, found = try #require(page.accessibilityElements as? [ElementAccessibility])
            #expect(found.map(\.accessibilityLabel) == ["SECRETO uno", "columna", "queda", "Imagen"])
            #expect(found[0].accessibilityCustomActions?.prefix(2).map(\.name) == ["Editar", "Borrar"])
            #expect(found[3].accessibilityCustomActions?.prefix(4).map(\.name) == ["Reemplazar", "Ampliar", "Reducir", "Borrar"])
            #expect(found[3].accessibilityActivate() && model.selection?.element.kind == .image)
            let before = try #require(model.selection).element.bounds
            let right = try #require(found[3].accessibilityCustomActions?.first { $0.name == "Mover a la derecha" })
            #expect(right.actionHandler?(right) == true)
            try await screen.wait { model.canUndo && !model.isEditing && model.selection != nil }
            #expect(abs(try #require(model.selection).element.bounds.minX - before.minX - 10) < 0.1)
        }
    }
} }

extension TouchInterface { @MainActor @Suite struct PhotoScreenTests {
    /// Sin documento: la pregunta sale sobre la pantalla vacía y al crear aparece el PDF, listo para tocarlo.
    @Test func createsAPDFFromPhotos() async throws {
        let model = EditorModel(fonts: testFonts), screen = try Screen(model)
        defer { screen.close() }
        let photos = [picture(.heic, orientation: 6, size: (160, 80)), picture(.png, size: (160, 80))].map { file in EditorModel.Photo { file } }
        await model.confirmAndAskAboutPhotos(photos, folder: .documentsDirectory)
        try await screen.wait("no sale la pregunta") { screen.window.rootViewController?.presentedViewController != nil }
        let request = try #require(model.photoRequest)
        model.photoRequest = nil
        try await screen.wait("no se cierra la pregunta") { screen.window.rootViewController?.presentedViewController == nil }
        await model.createPDF(from: request, paper: .a4)
        let page = try await screen.ready()
        #expect(model.pageCount == 2 && model.document?.name == "Fotos.pdf" && model.hasUnsavedChanges)
        #expect(try image(page).bounds.height > 800)
        // Si iOS cierra la app, no se pierde.
        let store = RecoveryStore(folder: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)), again = EditorModel(fonts: testFonts)
        await model.keepRecovery(in: store)
        await again.recover(from: store)
        #expect(again.pageCount == 2 && again.hasUnsavedChanges)
        store.clear()
    }
} }

extension TouchInterface { @MainActor @Suite struct ReaderScreenTests {
    private func reader(_ screen: Screen) -> ReaderScrollView? {
        func find(_ view: UIView) -> ReaderScrollView? { view as? ReaderScrollView ?? view.subviews.lazy.compactMap(find).first }
        return find(screen.window)
    }

    /// Leer, pasar las hojas de un libro japonés con el dedo, ampliar y volver a editar.
    @Test func readsABook() async throws {
        let settings = try #require(UserDefaults(suiteName: "local.pdfsimple.tests." + UUID().uuidString)), model = EditorModel(fonts: testFonts, settings: settings)
        await model.open(try tempFile(bookPDF(), "libro.pdf"))
        let screen = try Screen(model)
        defer { screen.close() }
        try await screen.ready()
        await model.setReading(true)
        model.showsTwoPages = true
        try await screen.wait("no aparece el lector") { reader(screen)?.contentSize.width ?? 0 > 0 }
        let scroll = try #require(reader(screen))
        // La hoja siguiente está a la izquierda: se trae deslizando hacia la derecha.
        scroll.swipe(toLeft: false)
        #expect(model.spread == 1..<3)
        try await screen.wait("no se ven dos páginas") { abs(scroll.contentSize.width / scroll.contentSize.height - 400.0 / 300) < 0.01 }
        #expect(scroll.contentSize.width <= scroll.bounds.width && scroll.contentSize.height <= scroll.bounds.height)
        // Las dos se dibujan: hay letras oscuras en cada mitad.
        try await screen.wait("no se dibujan") {
            let box = CGRect(origin: .zero, size: scroll.contentSize), format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let shown = UIGraphicsImageRenderer(size: box.size, format: format).image { _ in scroll.subviews.first?.drawHierarchy(in: box, afterScreenUpdates: false) }
            guard let image = shown.cgImage else { return false }
            let half = image.width / 2
            return [0, half].allSatisfy { left in
                stride(from: 0, to: image.height / 4, by: 1).contains { y in stride(from: left + 4, to: left + half - 4, by: 1).contains { pixel(image, $0, y).prefix(3).allSatisfy { $0 < 120 } } }
            }
        }
        model.isRightToLeft = false
        try await Task.sleep(for: .milliseconds(100))
        scroll.swipe(toLeft: true)
        #expect(model.spread == 3..<5)
        // Con zoom, deslizar desplaza en vez de pasar la hoja.
        model.setScale(4)
        try await screen.wait("no amplía") { abs(scroll.zoomScale - 4) < 0.01 }
        scroll.swipe(toLeft: true)
        #expect(model.spread == 3..<5)
        await model.setReading(false)
        try await screen.wait("no vuelve a editar") { reader(screen) == nil && screen.scroll?.pageView.elements != nil }
        #expect(model.currentPage == 3 && !model.hasUnsavedChanges)
    }
} }

@MainActor @Suite struct IOSFileTests {
    /// Las fotos del iPhone son HEIC: se añaden como JPEG, sin perder la orientación.
    @Test func heicPhotosBecomeJPEG() throws {
        let context = try #require(CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        let picture = try #require(context.makeImage()), heic = try #require(encoded(picture, as: .heic, orientation: 6))
        #expect(throws: (any Error).self) { try NewImage(data: heic) }
        let jpeg = NewImage.compatible(heic), image = try NewImage(data: jpeg)
        #expect(image.width == 64 && image.height == 32)
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        #expect((CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int == 6)
        // PNG y JPEG no se tocan, y lo que no es una imagen tampoco.
        for data in [try #require(encoded(picture, as: .png)), jpeg, Data("no".utf8)] { #expect(NewImage.compatible(data) == data) }
    }

    @Test func readsChosenFilesAndNamesFolders() throws {
        let url = try tempFile(Data("hola".utf8), "a.pdf")
        #expect(try FileAccess.read(url) == Data("hola".utf8))
        #expect(throws: (any Error).self) { try FileAccess.read(url.appendingPathExtension("no")) }
        #expect(EditorModel.shownName(of: .documentsDirectory) == "PDF Simple")
        #expect(EditorModel.shownName(of: URL(fileURLWithPath: "/x/File Provider Storage")).hasPrefix("En mi i"))
    }
}
#endif
