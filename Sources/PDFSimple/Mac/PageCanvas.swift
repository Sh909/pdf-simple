#if os(macOS)
import AppKit
import PDFEngine
import SwiftUI

/// Página actual con desplazamiento y zoom.
struct PageCanvas: NSViewRepresentable {
    let model: EditorModel
    let document: OpenDocument
    /// Posición de la página en el archivo original.
    let page: Int
    let label: String
    let zoom: EditorModel.Zoom
    let selection: EditorModel.Selection?
    let tool: EditorModel.Tool
    let mark: Mark
    let markColor: MarkColor
    let redactionMode: EditorModel.RedactionMode
    let drawingStyle: Drawing.Style
    let drafts: [Drawing]
    let newTextStyle: NewText.Style
    let matches: [PageText.Match]
    let currentMatch: SearchModel.Result?

    func makeNSView(context: Context) -> PageScrollView { PageScrollView(model: model) }
    func updateNSView(_ view: PageScrollView, context: Context) {
        view.show(document, page: page, label: label, zoom: zoom)
        view.showGroup(selection?.page == page ? selection?.group : nil, selected: selection?.element)
        view.pageView.selected = selection?.page == page ? selection?.element : nil
        view.pageView.tool = tool
        view.pageView.markStyle = (mark, markColor)
        view.pageView.redactionMode = redactionMode
        view.pageView.drawingStyle = drawingStyle
        view.pageView.drafts = drafts
        view.pageView.editor?.apply(newTextStyle)
        view.showMatches(matches, current: currentMatch.flatMap { $0.page == page ? $0.match : nil })
    }
}

final class PageScrollView: NSScrollView, PageArea {
    private let model: EditorModel
    let pageView: PageView
    private var document: OpenDocument?
    private var page = -1
    private var zoom = EditorModel.Zoom.fit
    private var renderTask: Task<Void, Never>?
    private var elementsTask: Task<Void, Never>?
    private var renderedScale: CGFloat = 0

    init(model: EditorModel) {
        self.model = model
        pageView = PageView(model: model)
        super.init(frame: .zero)
        contentView = CenteringClipView()
        documentView = pageView
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = EditorModel.zoomRange.lowerBound
        maxMagnification = EditorModel.zoomRange.upperBound
        backgroundColor = .underPageBackgroundColor
        model.pageArea = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(pinchEnded), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ document: OpenDocument, page: Int, label: String, zoom: EditorModel.Zoom) {
        guard document.pageSizes.indices.contains(page) else { return }
        let changed = document.fileID != self.document?.fileID || page != self.page
        // La misma página, editada: se mantiene a la vista hasta tener la nueva.
        let edited = !changed && document.thumbnailKey(page) != self.document?.thumbnailKey(page)
        // Girada: la imagen anterior ya no sirve, porque la página tiene otra forma.
        let resized = edited && document.pageSizes[page] != self.document?.pageSizes[page]
        self.zoom = zoom
        pageView.setAccessibilityLabel(label)
        self.document = document
        pageView.pageNumber = { [weak self] in self?.page }
        pageView.findSpan = { [weak self] start, end in
            guard let self, let document = self.document else { return nil }
            let page = self.page
            return try? await document.engine.span(from: start, to: end, page: page).map { ($0, page) }
        }
        if edited { renderedScale = 0 }
        if changed || edited {
            // Al rellenar un formulario, la página cambia mientras ya se escribe en el campo siguiente.
            if pageView.editor != nil || pageView.fieldEditor != nil && (changed || resized) { Task { await model.finishTextEditing() } }
            loadElements(document, page)
        }
        if changed || resized {
            self.page = page
            renderedScale = 0
            // La miniatura sirve de vista previa mientras se dibuja la página.
            pageView.cancelMark()
            pageView.fields = []
            pageView.content = document.cachedThumbnail(page).map { .image($0) } ?? .loading
            pageView.setFrameSize(document.pageSizes[page])
        }
        applyZoom()
        if changed || resized {
            // La página empieza por arriba (la vista está invertida: y = 0 es el borde superior).
            contentView.scroll(to: contentView.constrainBoundsRect(NSRect(origin: .zero, size: contentView.bounds.size)).origin)
            reflectScrolledClipView(contentView)
        }
        renderIfNeeded(edited: edited)
    }

    private struct ShownMatches: Equatable { let version: String, file: UUID, matches: [PageText.Match] }
    private var shownMatches: ShownMatches?
    private var currentMatch: PageText.Match?
    private var matchTask: Task<Void, Never>?
    /// Hay que enseñar el resultado actual en cuanto se sepa dónde está.
    private var needsScroll = false

    /// Resalta los resultados de la búsqueda y lleva la vista al actual cuando cambia.
    func showMatches(_ matches: [PageText.Match], current: PageText.Match?) {
        guard let document else { return }
        let wanted = ShownMatches(version: document.thumbnailKey(page), file: document.fileID, matches: matches)
        if current != currentMatch || wanted.version != shownMatches?.version || wanted.file != shownMatches?.file { needsScroll = current != nil }
        currentMatch = current
        pageView.currentMatch = current.flatMap(matches.firstIndex)
        guard wanted != shownMatches else { scrollToMatch(); return }
        shownMatches = wanted
        matchTask?.cancel()
        pageView.matchBoxes = []
        guard !matches.isEmpty else { return }
        matchTask = Task { [weak self, page] in
            guard let boxes = try? await document.engine.shapes(of: matches, page: page), !Task.isCancelled, let self else { return }
            pageView.matchBoxes = boxes
            scrollToMatch()
        }
    }

    private func scrollToMatch() {
        guard needsScroll, let box = pageView.currentMatchBox else { return }
        needsScroll = false
        pageView.scrollToVisible(box.insetBy(dx: -40, dy: -60))
    }

    var visiblePage: CGRect { pageView.visibleRect }
    func edit(_ selection: EditorModel.Selection) { if selection.page == page { pageView.edit(selection) } }

    /// Lo que hay en la página y, mientras está seleccionada una parte de un grupo, ese grupo abierto.
    private var foundElements: PageElements?
    private var openedGroup: OpenedGroup?

    func showGroup(_ group: OpenedGroup?, selected: PageElement?) {
        guard group != openedGroup else { return }
        let last = openedGroup?.group
        openedGroup = group
        pageView.openedGroup = group
        pageView.elements = group?.elements ?? foundElements
        // VoiceOver sigue donde estaba: en la parte elegida o, al cerrar el grupo, en él.
        if let element = selected ?? last { pageView.speak(element) }
    }

    private func loadElements(_ document: OpenDocument, _ page: Int) {
        (foundElements, openedGroup) = (nil, nil)
        pageView.openedGroup = nil
        pageView.elements = nil
        elementsTask?.cancel()
        elementsTask = Task { [weak self] in
            // Al pasar páginas deprisa no se analizan las que solo se cruzan.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let found = try? await document.elements(page), !Task.isCancelled else { return }
            self?.pageView.fields = found.fields
            self?.foundElements = found
            if self?.openedGroup == nil { self?.pageView.elements = found }
            if found.isPicture { self?.model.explainPicture() }
        }
    }

    override func layout() {
        super.layout()
        applyZoom()
        renderIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        renderIfNeeded()
    }

    private func applyZoom() {
        guard page >= 0, contentSize.width > 0, contentSize.height > 0 else { return }
        let target: CGFloat
        switch zoom {
        case .scale(let scale): target = scale
        case .fit:
            let size = pageView.frame.size, margin: CGFloat = 32
            target = min((contentSize.width - margin) / size.width, (contentSize.height - margin) / size.height)
        }
        let clamped = min(max(target, minMagnification), maxMagnification)
        if abs(clamped - magnification) > 0.0005 { magnification = clamped }
        reportScale()
    }

    private func reportScale() {
        let scale = magnification
        guard model.visibleScale != scale else { return }
        // Fuera del ciclo de actualización de SwiftUI.
        Task { [model] in model.visibleScale = scale }
    }

    @objc private func pinchEnded() {
        model.zoom = .scale(magnification)
    }

    private func renderIfNeeded(edited: Bool = false) {
        guard let document, let window else { return }
        let scale = magnification * window.backingScaleFactor
        guard abs(scale - renderedScale) > 0.001 else { return }
        renderedScale = scale
        renderTask?.cancel()
        let page = page
        renderTask = Task(priority: .userInitiated) { [weak self] in
            // Agrupa los cambios seguidos al redimensionar la ventana.
            if self?.pageView.isSharp == true, !edited { try? await Task.sleep(for: .milliseconds(80)) }
            guard !Task.isCancelled else { return }
            let result = try? await document.engine.render(page: page, scale: scale).image
            guard !Task.isCancelled, let self else { return }
            pageView.isSharp = result != nil
            pageView.content = result.map { .image($0) } ?? .failed
        }
    }
}

/// Dibuja la página en puntos PDF, con el origen arriba a la izquierda, y permite seleccionar sus elementos.
final class PageView: NSView, NSViewToolTipOwner, NSMenuItemValidation {
    enum Content { case loading, image(CGImage), failed }

    var content = Content.loading { didSet { if case .loading = content { isSharp = false }; if drag?.isApplying == true { drag = nil }; if marking?.isApplying == true { marking = nil }; model.forgetAppliedDrafts(); needsDisplay = true } }
    var isSharp = false
    var tool = EditorModel.Tool.none {
        didSet {
            guard tool != oldValue else { return }
            hovered = nil
            stroke = nil
            if tool != .none { window?.makeFirstResponder(self) }
        }
    }
    var markStyle: (mark: Mark, color: MarkColor) = (.highlight, .yellow)
    /// Texto entre dos puntos de la página, y la página a la que pertenece.
    var findSpan: (CGPoint, CGPoint) async -> (TextSpan, Int)? = { _, _ in nil }
    var pageNumber: () -> Int? = { nil }
    var redactionMode = EditorModel.RedactionMode.text { didSet { if redactionMode != oldValue { cancelMark() } } }
    var drawingStyle = Drawing.Style()
    /// Dibujos que aún no están en la imagen de la página.
    var drafts: [Drawing] = [] { didSet { if drafts != oldValue { needsDisplay = true } } }
    private var isRedactingArea: Bool { tool == .redact && redactionMode == .area }
    var elements: PageElements? { didSet { hovered = nil; updateHover(); updateAccessibility() } }
    /// Resultados de la búsqueda: los recuadros de cada uno y cuál es el actual.
    var matchBoxes: [[TextShape]] = [] { didSet { if matchBoxes != oldValue { needsDisplay = true } } }
    var currentMatch: Int? { didSet { if currentMatch != oldValue { needsDisplay = true } } }
    var currentMatchBox: CGRect? {
        guard let currentMatch, matchBoxes.indices.contains(currentMatch), let first = matchBoxes[currentMatch].first else { return nil }
        return matchBoxes[currentMatch].dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
    }
    var selected: PageElement? { didSet { if selected != oldValue { needsDisplay = true } } }
    private var hovered: PageElement? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private let model: EditorModel

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        switch content {
        case .loading: break
        case .image(let image):
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: bounds)
            context.restoreGState()
        case .failed:
            let text = NSAttributedString(string: L("No se puede mostrar esta página"), attributes: [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.darkGray,
            ])
            text.draw(at: NSPoint(x: (bounds.width - text.size().width) / 2, y: bounds.midY))
        }
        drawFields()
        drawMatches()
        drawMarking()
        drawDrafts()
        if let drag, drag.hasMoved { draw(drag); return }
        if let hovered, hovered != selected { outline(hovered, isSelected: false) }
        if let selected {
            outline(selected, isSelected: true)
            if selected.isResizable { drawHandles(selected.bounds) }
        }
    }

    /// Como un rotulador: el texto se sigue leyendo debajo.
    private func drawMatches() {
        guard !matchBoxes.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setBlendMode(.multiply)
        for (index, boxes) in matchBoxes.enumerated() {
            context.setFillColor(index == currentMatch ? CGColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1) : CGColor(srgbRed: 1, green: 0.93, blue: 0.45, alpha: 1))
            for box in boxes { context.fill(box.grown(1, 1.5)) }
        }
        context.restoreGState()
    }

    private func outline(_ element: PageElement, isSelected: Bool) {
        let width = (isSelected ? 2 : 1) / (enclosingScrollView?.magnification ?? 1)
        let path = NSBezierPath()
        for shape in element.outline { path.append(NSBezierPath(cgPath: shape.grown(1.5, 1.5).path)) }
        path.lineWidth = width
        let color = element.isEditable ? NSColor.controlAccentColor : .systemGray
        color.withAlphaComponent(isSelected ? 0.18 : 0.08).setFill()
        path.fill()
        if !element.isEditable { path.setLineDash([4 * width, 3 * width], count: 2, phase: 0) }
        color.setStroke()
        path.stroke()
    }

    // MARK: Marcar texto

    /// Marca que se está haciendo con el ratón.
    private struct Marking {
        let start: CGPoint
        var end: CGPoint
        var boxes: [TextShape] = []
        var isApplying = false

        func area(in page: CGRect) -> CGRect {
            let area = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y)).intersection(page)
            return area.isNull ? .zero : area
        }
    }
    private var marking: Marking? { didSet { needsDisplay = true } }
    private var spanTask: Task<Void, Never>?

    func cancelMark() {
        spanTask?.cancel()
        spanTask = nil
        marking = nil
    }

    /// Busca el texto bajo el ratón, de uno en uno: si llegan varios movimientos, solo cuenta el último.
    private func updateMarking() {
        if isRedactingArea {
            if let area = marking?.area(in: bounds) { marking?.boxes = [TextShape(area)] }
            return
        }
        guard spanTask == nil else { return }
        spanTask = Task { [weak self] in
            while let self, let marking = self.marking, !marking.isApplying {
                let found = await findSpan(marking.start, marking.end)
                guard !Task.isCancelled else { return }
                guard self.marking?.isApplying == false else { break }
                self.marking?.boxes = found?.0.shapes ?? []
                if self.marking?.end == marking.end { break }
            }
            self?.spanTask = nil
        }
    }

    private func finishMarking() {
        guard var marking, !marking.isApplying else { return }
        guard hypot(marking.end.x - marking.start.x, marking.end.y - marking.start.y) * magnification > 3 else { cancelMark(); return }
        let isRedacting = tool == .redact, area = isRedactingArea ? marking.area(in: bounds) : nil
        if let area, min(area.width, area.height) < 2 { cancelMark(); return }
        marking.isApplying = true
        if let area { marking.boxes = [TextShape(area)] }
        self.marking = marking
        Task {
            if let area {
                if let page = pageNumber(), await model.redact(.area(area), page: page) { return }
                cancelMark()
                return
            }
            guard let (span, page) = await findSpan(marking.start, marking.end) else { cancelMark(); model.explainNothingToMark(); return }
            if self.marking?.isApplying == true { self.marking?.boxes = span.shapes }
            let isDone = isRedacting ? await model.redact(.text(span), page: page) : await model.addMark(span, page: page)
            if !isDone { cancelMark() }
        }
    }

    private func drawMarking() {
        guard let marking, let context = NSGraphicsContext.current?.cgContext else { return }
        if tool == .redact {
            NSColor.black.withAlphaComponent(0.55).setFill()
            marking.boxes.forEach { context.fill($0) }
            return
        }
        context.saveGState()
        context.setBlendMode(.multiply)
        context.setFillColor(markStyle.color.cgColor(for: markStyle.mark))
        for box in marking.boxes {
            switch markStyle.mark {
            case .highlight: context.fill(box)
            case .underline: context.fill(box.line(at: 1))
            case .strikeOut: context.fill(box.line(at: 0.5))
            }
        }
        context.restoreGState()
    }

    // MARK: Dibujar

    /// Por donde ha pasado el ratón en el trazo actual.
    private var stroke: [CGPoint]? { didSet { needsDisplay = true } }
    private var isRegular = false
    private func drawing(_ points: [CGPoint]) -> Drawing? { Drawing(drawingStyle, through: points, page: bounds, isRegular: isRegular) }

    private func drawDrafts() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for one in drafts + [stroke.flatMap(drawing)].compactMap({ $0 }) {
            context.setFillColor(one.style.color.cgColor)
            context.addPath(one.outline)
            context.fillPath()
        }
    }

    private func finishStroke() {
        guard let stroke else { return }
        if let drawing = drawing(stroke), let page = pageNumber() { model.addDrawing(drawing, page: page) }
        self.stroke = nil
    }

    // MARK: Ratón y teclado

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        if tool != .none { (tool == .note || tool == .draw || isRedactingArea ? NSCursor.crosshair : .iBeam).set(); return }
        let point = convert(event.locationInWindow, from: nil)
        if let field = field(at: point) {
            hovered = nil
            (field.kind == .text ? NSCursor.iBeam : .pointingHand).set()
            return
        }
        hovered = elements?.element(at: point)
        if let selected, selected.isResizable, !model.isEditingText, let corner = corner(of: selected.bounds, at: point) { corner.cursor.set() }
        else if let selected, selected.isMovable, !model.isEditingText, hovered == selected { NSCursor.openHand.set() }
        else { NSCursor.arrow.set() }
    }
    override func mouseExited(with event: NSEvent) { hovered = nil; NSCursor.arrow.set() }

    private func updateHover() {
        guard let window, window.isKeyWindow, tool == .none else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if visibleRect.contains(point) { hovered = field(at: point) != nil ? nil : elements?.element(at: point) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)
        focusedField = nil
        if fieldEditor != nil {
            model.finishField()
            if let field = field(at: point) { activate(field) }
            return
        }
        if model.isEditingText {
            Task { await model.finishTextEditing() }
            return
        }
        switch tool {
        case .text: addText(at: point); return
        case .note: model.placeNote(at: point); return
        case .draw:
            model.holdDrawing()
            isRegular = event.modifierFlags.contains(.shift)
            stroke = [point]
            return
        case .mark:
            // La marca anterior puede seguir aplicándose: no hay que esperarla.
            if marking?.isApplying != false { cancelMark(); marking = Marking(start: point, end: point) }
            return
        case .redact:
            // Las letras se numeran de nuevo tras cada cambio: hay que esperar a que termine el anterior.
            if !model.isEditing, marking?.isApplying != false { cancelMark(); marking = Marking(start: point, end: point) }
            return
        case .none: break
        }
        if let field = field(at: point) {
            model.select(nil)
            activate(field)
            return
        }
        var element = target(at: point, clicks: event.clickCount)
        let wasSelected = element != nil && element == selected
        clickedBelow = nil
        // Lo que ya está seleccionado se arrastra; lo de debajo espera a que sea solo un clic.
        if event.clickCount == 1, let selected, element != selected, selected.isMovable, case .annotation = selected.kind, elements?.element(at: point) == selected {
            clickedBelow = element
            element = selected
        }
        if !model.isEditing, drag == nil {
            if let selected, selected.isResizable, let corner = corner(of: selected.bounds, at: point) {
                drag = Drag(element: selected, corner: corner, start: point, target: selected.bounds)
                return
            }
            // Un fondo de página completa hay que seleccionarlo antes: así no se mueve sin querer.
            if let element, element.isMovable, element == selected || element.bounds.area < 0.8 * bounds.area {
                drag = Drag(element: element, corner: nil, start: point, target: element.bounds)
            }
        }
        model.select(element)
        if event.clickCount == 2, let element, element.isEditable, case .text = element.kind {
            beginEditing(element, at: event.locationInWindow)
        } else if element?.kind == .group, wasSelected || event.clickCount == 2 {
            // Otro clic en un grupo selecciona la parte pulsada; el doble clic va directo a cambiar su texto.
            drag = nil
            let isDouble = event.clickCount == 2
            Task { await model.openPart(at: point, editing: isDouble) }
        } else if event.clickCount == 2, element?.isNote == true { model.editNote()
        } else if event.clickCount == 2, elements?.isPicture == true { model.explainPicture(asked: true) }
    }

    /// Un clic elige la marca y otro, el texto que tiene debajo. El doble clic va directo al texto.
    private func target(at point: CGPoint, clicks: Int) -> PageElement? {
        guard let top = elements?.element(at: point), case .annotation = top.kind, !top.isNote,
              let below = elements?.element(at: point, below: true) else { return elements?.element(at: point) }
        return selected == top || selected == below || clicks > 1 ? below : top
    }

    // MARK: Mover imágenes

    private var drag: Drag? { didSet { needsDisplay = true } }
    /// Lo que hay debajo de la anotación seleccionada donde se ha pulsado.
    private var clickedBelow: PageElement?

    override func mouseDragged(with event: NSEvent) {
        if stroke != nil {
            isRegular = event.modifierFlags.contains(.shift)
            stroke?.append(convert(event.locationInWindow, from: nil))
            return
        }
        if tool == .mark || tool == .redact, marking?.isApplying == false {
            marking?.end = convert(event.locationInWindow, from: nil)
            updateMarking()
            autoscroll(with: event)
            return
        }
        guard var drag, !drag.isApplying else { return }
        let point = convert(event.locationInWindow, from: nil)
        // Un temblor al hacer clic no mueve la imagen.
        guard drag.hasMoved || hypot(point.x - drag.start.x, point.y - drag.start.y) * magnification > 3 else { return }
        drag.hasMoved = true
        drag.update(to: point, page: bounds, freely: event.modifierFlags.contains(.shift))
        self.drag = drag
        if drag.corner == nil { NSCursor.closedHand.set() }
        autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if stroke != nil { finishStroke(); return }
        if marking?.isApplying == false { finishMarking(); return }
        if let below = clickedBelow {
            clickedBelow = nil
            if drag?.hasMoved != true { drag = nil; model.select(below); return }
        }
        guard let drag, !drag.isApplying else { return }
        apply(drag)
    }

    private func apply(_ moved: Drag) {
        var drag = moved
        guard drag.hasMoved, drag.target != drag.element.bounds, let selection = model.selection, selection.element == drag.element
        else { self.drag = nil; return }
        // Se ve en su sitio nuevo hasta que llega la página cambiada.
        drag.isApplying = true
        self.drag = drag
        Task {
            if await !model.move(selection, to: drag.target) { self.drag = nil }
        }
    }

    // MARK: Teclado y accesibilidad

    private var offset = CGPoint.zero
    private var nudgeTask: Task<Void, Never>?
    private var spoken: [ElementAccessibility] = []

    /// Mueve lo seleccionado. Las pulsaciones seguidas forman un solo cambio.
    private func nudge(_ element: PageElement, _ dx: CGFloat, _ dy: CGFloat) {
        guard !model.isEditing, drag.map({ $0.isFromKeyboard && !$0.isApplying }) ?? true else { return }
        var drag = drag ?? Drag(element: element, corner: nil, start: .zero, target: element.bounds, isFromKeyboard: true)
        offset = drag.hasMoved ? CGPoint(x: offset.x + dx, y: offset.y + dy) : CGPoint(x: dx, y: dy)
        drag.hasMoved = true
        drag.update(to: offset, page: bounds, freely: false)
        self.drag = drag
        scrollToVisible(drag.target)
        nudgeTask?.cancel()
        nudgeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, let drag = self.drag, drag.isFromKeyboard, !drag.isApplying else { return }
            apply(drag)
        }
    }

    func selectFromKeyboard(_ element: PageElement) {
        window?.makeFirstResponder(self)
        model.select(element)
        scrollToVisible(element.bounds.insetBy(dx: -20, dy: -20))
    }
    func deleteSelection() { Task { await model.deleteSelection() } }
    func duplicateSelection() { Task { await model.duplicateSelection() } }
    func ungroupSelection() { Task { await model.ungroupSelection() } }
    func editNote() { model.editNote() }
    func replaceImage() { Task { await model.chooseImageAndReplace() } }
    func resize(_ element: PageElement, by factor: CGFloat) {
        guard let selection = model.selection else { return }
        let box = element.bounds, dx = box.width * (1 - factor) / 2, dy = box.height * (1 - factor) / 2
        Task { _ = await model.move(selection, to: box.insetBy(dx: dx, dy: dy)) }
    }

    /// Tab recorre los campos del formulario y luego los elementos de arriba abajo; al pasar del último, el foco sale de la página.
    private func selectNext(_ step: Int) {
        let items = spoken.map(\.element), open = fields.filter { !$0.isReadOnly }, count = open.count + items.count
        let current = focusedField.flatMap { field in open.firstIndex { $0.isSame(as: field) } } ?? selected.flatMap(items.firstIndex).map { $0 + open.count }
        let next = current.map { $0 + step } ?? (step > 0 ? 0 : count - 1)
        focusedField = nil
        if open.indices.contains(next) {
            model.select(nil)
            focus(open[next])
            return
        }
        guard (0..<count).contains(next) else {
            model.select(nil)
            if step > 0 { window?.selectKeyView(following: self) } else { window?.selectKeyView(preceding: self) }
            return
        }
        selectFromKeyboard(items[next - open.count])
    }

    private func updateAccessibility() {
        spoken = (elements?.items ?? []).filter { openedGroup?.isRemainder($0) != true }.sorted { ($0.bounds.minY.rounded(), $0.bounds.minX) < ($1.bounds.minY.rounded(), $1.bounds.minX) }
            .map { ElementAccessibility($0, in: self) }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    /// Grupo del que se enseñan las partes.
    var openedGroup: OpenedGroup?

    /// Lleva VoiceOver a un elemento, si no se está escribiendo.
    func speak(_ element: PageElement) {
        guard editor == nil, fieldEditor == nil, let found = spoken.first(where: { $0.element == element }) else { return }
        NSAccessibility.post(element: found, notification: .focusedUIElementChanged)
    }

    func openGroup(_ element: PageElement) {
        window?.makeFirstResponder(self)
        AccessibilityNotification.Announcement(L("Abriendo el grupo…")).post()
        Task {
            await model.openGroup(element)
            if let part = model.selection, part.group != nil { scrollToVisible(part.element.bounds.insetBy(dx: -20, dy: -20)) }
        }
    }

    override var accessibilityFocusedUIElement: Any? {
        nonisolated(unsafe) var found: ElementAccessibility?
        MainActor.assumeIsolated { found = spoken.first { $0.element == selected } }
        return found ?? super.accessibilityFocusedUIElement
    }

    override func accessibilityChildren() -> [Any]? { fields.map { FieldAccessibility($0, in: self) } + spoken + (editor.map { [$0] } ?? []) + (fieldEditor.map { [$0] } ?? []) }

    private var magnification: CGFloat { enclosingScrollView?.magnification ?? 1 }

    private func corner(of box: CGRect, at point: CGPoint) -> Drag.Corner? {
        Drag.Corner.allCases.map { ($0, $0.point(in: box)) }
            .map { ($0.0, max(abs($0.1.x - point.x), abs($0.1.y - point.y)) * magnification) }
            .filter { $0.1 <= 8 }.min { $0.1 < $1.1 }?.0
    }

    private func drawHandles(_ box: CGRect) {
        let side = 8 / magnification
        for corner in Drag.Corner.allCases {
            let point = corner.point(in: box)
            let path = NSBezierPath(rect: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side))
            path.lineWidth = 1 / magnification
            NSColor.white.setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.stroke()
        }
    }

    /// Enseña en el sitio nuevo lo que se ve ahora en el recuadro de la imagen.
    private func draw(_ drag: Drag) {
        if case .image(let page) = content, let context = NSGraphicsContext.current?.cgContext {
            let scale = CGFloat(page.width) / bounds.width, box = drag.element.bounds, target = drag.target
            if let piece = page.cropping(to: box.applying(CGAffineTransform(scaleX: scale, y: scale))) {
                context.saveGState()
                context.setAlpha(0.8)
                // De un texto inclinado, sin las líneas de al lado.
                if drag.outline.contains(where: \.isSlanted) {
                    for shape in drag.outline { context.addPath(shape.grown(1.5, 1.5).path) }
                    context.clip()
                }
                context.translateBy(x: target.minX, y: target.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(piece, in: CGRect(origin: .zero, size: target.size))
                context.restoreGState()
            }
        }
        let path = NSBezierPath()
        for shape in drag.outline { path.append(NSBezierPath(cgPath: shape.path)) }
        path.lineWidth = 2 / magnification
        NSColor.controlAccentColor.setStroke()
        path.stroke()
        if drag.element.isResizable { drawHandles(drag.target) }
    }

    // MARK: Formularios

    /// Se conservan mientras se vuelve a leer la página, para poder seguir rellenando.
    var fields: [FormField] = [] {
        didSet {
            guard fields != oldValue else { return }
            needsDisplay = true
            removeAllToolTips()
            for field in fields where !field.label.isEmpty { addToolTip(field.bounds, owner: self, userData: nil) }
        }
    }
    /// Campo elegido con el teclado.
    private var focusedField: FormField? { didSet { if focusedField != oldValue { needsDisplay = true } } }
    private(set) var fieldEditor: FieldEditor?

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        fields.first { $0.bounds.contains(point) }?.label ?? ""
    }

    /// Lo seleccionado manda: una firma recién puesta encima de un campo se tiene que poder mover.
    private func field(at point: CGPoint) -> FormField? {
        if let selected, selected.bounds.insetBy(dx: -6, dy: -6).contains(point) { return nil }
        return fields.first { !$0.isReadOnly && $0.bounds.contains(point) }
    }

    private func drawFields() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setBlendMode(.multiply)
        context.setFillColor(CGColor(srgbRed: 0.86, green: 0.92, blue: 1, alpha: 1))
        for field in fields where !field.isReadOnly { context.fill(field.bounds) }
        context.restoreGState()
        guard let focusedField else { return }
        let path = NSBezierPath(rect: focusedField.bounds.insetBy(dx: -1.5, dy: -1.5))
        path.lineWidth = 2 / magnification
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }

    /// Con el teclado, los de texto se abren al llegar; los demás esperan a la barra espaciadora.
    private func focus(_ field: FormField) {
        scrollToVisible(field.bounds.insetBy(dx: -20, dy: -20))
        if field.isWritable { openEditor(field) } else {
            window?.makeFirstResponder(self)
            focusedField = field
        }
    }

    func activate(_ field: FormField) {
        guard !field.isReadOnly else { return }
        switch field.kind {
        case .text: openEditor(field)
        case .check: model.fill(field) { $0.isOn ? [] : [$0.state] }
        case .radio: model.fill(field) { [$0.state] }
        case .choice, .list: showOptions(field)
        }
    }

    /// Desde VoiceOver.
    func press(_ field: FormField) {
        if fieldEditor != nil { model.finishField() }
        guard tool == .none, !model.isEditingText else { return }
        activate(field)
    }

    private func showOptions(_ field: FormField) {
        let menu = NSMenu(), model = model
        menu.autoenablesItems = false
        func add(_ title: String, isOn: Bool = false, _ run: @escaping @MainActor () -> Void) {
            let item = ActionItem(title: title, run: run)
            item.state = isOn ? .on : .off
            menu.addItem(item)
        }
        for option in field.options {
            add(option.label, isOn: field.values.contains(option.value)) {
                model.fill(field) { field in
                    guard field.allowsMultiple else { return [option.value] }
                    // En el orden de la lista.
                    return field.options.map(\.value).filter { ($0 == option.value) != field.values.contains($0) }
                }
            }
        }
        menu.addItem(.separator())
        if field.isEditable { add(L("Escribir otro valor…")) { [weak self] in self?.openEditor(field) } }
        add(L("Quitar selección")) { model.fill(field) { _ in [] } }
        menu.items.last?.isEnabled = !field.values.isEmpty
        menu.popUp(positioning: nil, at: NSPoint(x: field.bounds.minX, y: field.bounds.maxY + 2), in: self)
    }

    private func openEditor(_ field: FormField) {
        if drag?.isApplying != true { drag = nil }
        guard editor == nil, fieldEditor == nil else { return }
        let editor = FieldEditor(field, file: model.document?.fileID, in: bounds) { [weak self] ending in
            guard let self else { return }
            switch ending {
            case .cancel: Task { [model] in await model.finishTextEditing(cancel: true) }
            case .done: model.finishField()
            case .next(let step):
                model.finishField()
                focusedField = field
                selectNext(step)
            }
        }
        editor.onEnd = { [weak self] in
            self?.fieldEditor = nil
            self?.window?.makeFirstResponder(self)
        }
        fieldEditor = editor
        addSubview(editor)
        window?.makeFirstResponder(editor)
        model.beginTextEditing(editor)
        scrollToVisible(editor.frame.insetBy(dx: -20, dy: -20))
    }

    // MARK: Edición de texto

    private(set) var editor: LineEditor?

    /// `point`, en la ventana, es donde queda el cursor; sin él, al final de la línea.
    func beginEditing(_ element: PageElement, at point: NSPoint? = nil) {
        if drag?.isApplying != true { drag = nil }
        guard editor == nil, !model.isEditing, let selection = model.selection, selection.element == element else { return }
        open(LineEditor(selection: selection, in: bounds, finish: finishEditing), at: point)
    }

    func edit(_ selection: EditorModel.Selection) {
        if drag?.isApplying != true { drag = nil }
        guard editor == nil, fieldEditor == nil, !model.isEditing else { return }
        let editor = LineEditor(selection: selection, in: bounds, finish: finishEditing)
        open(editor, at: nil)
        scrollToVisible(editor.frame.insetBy(dx: -20, dy: -20))
    }

    /// Abre un campo vacío en ese punto de la página.
    private func addText(at point: CGPoint) {
        guard editor == nil, let page = model.placeText(at: point, in: elements) else { return }
        open(LineEditor(at: point, page: page, style: model.newTextStyle, in: bounds, finish: finishEditing), at: nil, isNew: true)
    }

    private func finishEditing(cancel: Bool) { Task { [model] in await model.finishTextEditing(cancel: cancel) } }

    private func open(_ editor: LineEditor, at point: NSPoint?, isNew: Bool = false) {
        editor.onEnd = { [weak self] in
            self?.editor = nil
            self?.window?.makeFirstResponder(self)
        }
        self.editor = editor
        addSubview(editor)
        window?.makeFirstResponder(editor)
        editor.placeCursor(at: point)
        model.beginTextEditing(editor, isNew: isNew)
    }

    /// ⌘C con una línea seleccionada.
    @objc func copy(_ sender: Any?) {
        guard case .text(let text)? = selected?.kind else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(copy(_:)) else { return true }
        if case .text? = selected?.kind { return true }
        return false
    }

    override func keyDown(with event: NSEvent) {
        if tool != .none {
            // Con el teclado, lo nuevo va al centro de lo que se ve.
            let center = CGPoint(x: visibleRect.midX, y: visibleRect.midY)
            switch event.keyCode {
            case 36 where tool == .text: addText(at: center)
            case 36 where tool == .note: model.placeNote(at: center)
            case 36 where tool == .draw && drawingStyle.shape != .freehand:
                let half = min(60, bounds.width / 4, bounds.height / 4)
                isRegular = false
                if let drawing = drawing([CGPoint(x: center.x - half, y: center.y + half / 2), CGPoint(x: center.x + half, y: center.y - half / 2)]), let page = pageNumber() { model.addDrawing(drawing, page: page) }
            case 53 where stroke != nil: stroke = nil
            case 53: cancelMark(); model.cancelTool()
            default: super.keyDown(with: event)
            }
            return
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        if let focusedField, event.keyCode == 49 || event.keyCode == 36 {
            activate(fields.first { $0.isSame(as: focusedField) } ?? focusedField)
            return
        }
        if focusedField != nil, event.keyCode == 53 { focusedField = nil; return }
        let movable = selected.flatMap { $0.isMovable ? $0 : nil }
        switch event.specialKey {
        case .tab?: selectNext(1)
        case .backTab?: selectNext(-1)
        case .leftArrow? where movable != nil: movable.map { nudge($0, -step, 0) }
        case .rightArrow? where movable != nil: movable.map { nudge($0, step, 0) }
        case .upArrow? where movable != nil: movable.map { nudge($0, 0, -step) }
        case .downArrow? where movable != nil: movable.map { nudge($0, 0, step) }
        case .delete?, .deleteForward?, .backspace?: Task { await model.deleteSelection() }
        default:
            if event.keyCode == 36, let selected, selected.isEditable, case .text = selected.kind { beginEditing(selected) }
            else if event.keyCode == 36, let selected, selected.kind == .group { openGroup(selected) }
            else if event.keyCode == 36, selected?.isNote == true { model.editNote() }
            else if event.keyCode == 53 { if let drag { if !drag.isApplying { nudgeTask?.cancel(); self.drag = nil } } else { model.select(nil) } } else { super.keyDown(with: event) }
        }
    }
}

/// Opción de menú que ejecuta una función.
private final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @MainActor @objc private func choose() { run() }
}

/// Centra la página cuando es más pequeña que la ventana.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let size = documentView?.frame.size else { return rect }
        if size.width < rect.width { rect.origin.x = (size.width - rect.width) / 2 }
        if size.height < rect.height { rect.origin.y = (size.height - rect.height) / 2 }
        return rect
    }
}

private extension Drag.Corner {
    @MainActor var cursor: NSCursor {
        guard #available(macOS 15, *) else { return .crosshair }
        let position: NSCursor.FrameResizePosition = switch self {
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
        return .frameResize(position: position, directions: .all)
    }
}
#endif
