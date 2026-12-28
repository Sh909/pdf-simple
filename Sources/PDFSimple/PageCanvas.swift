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
    let isPlacingText: Bool
    let newTextStyle: NewText.Style
    let matches: [PageText.Match]
    let currentMatch: SearchModel.Result?

    func makeNSView(context: Context) -> PageScrollView { PageScrollView(model: model) }
    func updateNSView(_ view: PageScrollView, context: Context) {
        view.show(document, page: page, label: label, zoom: zoom)
        view.pageView.selected = selection?.page == page ? selection?.element : nil
        view.pageView.isPlacingText = isPlacingText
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
        if edited { renderedScale = 0 }
        if changed || edited {
            if pageView.editor != nil { Task { await model.finishTextEditing() } }
            loadElements(document, page)
        }
        if changed || resized {
            self.page = page
            renderedScale = 0
            // La miniatura sirve de vista previa mientras se dibuja la página.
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
            guard let boxes = try? await document.engine.boxes(of: matches, page: page), !Task.isCancelled, let self else { return }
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

    private func loadElements(_ document: OpenDocument, _ page: Int) {
        pageView.elements = nil
        elementsTask?.cancel()
        elementsTask = Task { [weak self] in
            // Al pasar páginas deprisa no se analizan las que solo se cruzan.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let found = try? await document.elements(page), !Task.isCancelled else { return }
            self?.pageView.elements = found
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
final class PageView: NSView {
    enum Content { case loading, image(CGImage), failed }

    var content = Content.loading { didSet { if case .loading = content { isSharp = false }; if drag?.isApplying == true { drag = nil }; needsDisplay = true } }
    var isSharp = false
    var isPlacingText = false {
        didSet {
            guard isPlacingText != oldValue else { return }
            hovered = nil
            if isPlacingText { window?.makeFirstResponder(self) }
        }
    }
    var elements: PageElements? { didSet { hovered = nil; updateHover(); updateAccessibility() } }
    /// Resultados de la búsqueda: los recuadros de cada uno y cuál es el actual.
    var matchBoxes: [[CGRect]] = [] { didSet { if matchBoxes != oldValue { needsDisplay = true } } }
    var currentMatch: Int? { didSet { if currentMatch != oldValue { needsDisplay = true } } }
    var currentMatchBox: CGRect? {
        guard let currentMatch, matchBoxes.indices.contains(currentMatch), let first = matchBoxes[currentMatch].first else { return nil }
        return matchBoxes[currentMatch].dropFirst().reduce(first) { $0.union($1) }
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
            let text = NSAttributedString(string: "No se puede mostrar esta página", attributes: [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.darkGray,
            ])
            text.draw(at: NSPoint(x: (bounds.width - text.size().width) / 2, y: bounds.midY))
        }
        drawMatches()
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
            for box in boxes { context.fill(box.insetBy(dx: -1, dy: -1.5)) }
        }
        context.restoreGState()
    }

    private func outline(_ element: PageElement, isSelected: Bool) {
        let width = (isSelected ? 2 : 1) / (enclosingScrollView?.magnification ?? 1)
        let path = NSBezierPath(rect: element.bounds.insetBy(dx: -1.5, dy: -1.5))
        path.lineWidth = width
        let color = element.isEditable ? NSColor.controlAccentColor : .systemGray
        color.withAlphaComponent(isSelected ? 0.18 : 0.08).setFill()
        path.fill()
        if !element.isEditable { path.setLineDash([4 * width, 3 * width], count: 2, phase: 0) }
        color.setStroke()
        path.stroke()
    }

    // MARK: Ratón y teclado

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        if isPlacingText { NSCursor.iBeam.set(); return }
        let point = convert(event.locationInWindow, from: nil)
        hovered = elements?.element(at: point)
        if let selected, selected.isResizable, !model.isEditingText, let corner = corner(of: selected.bounds, at: point) { corner.cursor.set() }
        else if let selected, selected.isMovable, !model.isEditingText, hovered == selected { NSCursor.openHand.set() }
        else { NSCursor.arrow.set() }
    }
    override func mouseExited(with event: NSEvent) { hovered = nil; NSCursor.arrow.set() }

    private func updateHover() {
        guard let window, window.isKeyWindow, !isPlacingText else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if visibleRect.contains(point) { hovered = elements?.element(at: point) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil), element = elements?.element(at: point)
        window?.makeFirstResponder(self)
        if model.isEditingText {
            Task { await model.finishTextEditing() }
            return
        }
        if isPlacingText { addText(at: point); return }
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
        } else if event.clickCount == 2, elements?.isPicture == true { model.explainPicture(asked: true) }
    }

    // MARK: Mover imágenes

    private var drag: Drag? { didSet { needsDisplay = true } }

    override func mouseDragged(with event: NSEvent) {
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
    func replaceImage() { Task { await model.chooseImageAndReplace() } }
    func resize(_ element: PageElement, by factor: CGFloat) {
        guard let selection = model.selection else { return }
        let box = element.bounds, dx = box.width * (1 - factor) / 2, dy = box.height * (1 - factor) / 2
        Task { await model.moveImage(selection, to: box.insetBy(dx: dx, dy: dy)) }
    }

    /// Tab recorre los elementos de arriba abajo; al pasar del último, el foco sale de la página.
    private func selectNext(_ step: Int) {
        let items = spoken.map(\.element), current = selected.flatMap(items.firstIndex)
        let next = current.map { $0 + step } ?? (step > 0 ? 0 : items.count - 1)
        guard items.indices.contains(next) else {
            model.select(nil)
            if step > 0 { window?.selectKeyView(following: self) } else { window?.selectKeyView(preceding: self) }
            return
        }
        selectFromKeyboard(items[next])
    }

    private func updateAccessibility() {
        spoken = (elements?.items ?? []).sorted { ($0.bounds.minY.rounded(), $0.bounds.minX) < ($1.bounds.minY.rounded(), $1.bounds.minX) }
            .map { ElementAccessibility($0, in: self) }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    override func accessibilityChildren() -> [Any]? { spoken + (editor.map { [$0] } ?? []) }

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
                context.translateBy(x: target.minX, y: target.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(piece, in: CGRect(origin: .zero, size: target.size))
                context.restoreGState()
            }
        }
        let path = NSBezierPath(rect: drag.target)
        path.lineWidth = 2 / magnification
        NSColor.controlAccentColor.setStroke()
        path.stroke()
        if drag.element.isResizable { drawHandles(drag.target) }
    }

    // MARK: Edición de texto

    private(set) var editor: LineEditor?

    /// `point`, en la ventana, es donde queda el cursor; sin él, al final de la línea.
    func beginEditing(_ element: PageElement, at point: NSPoint? = nil) {
        if drag?.isApplying != true { drag = nil }
        guard editor == nil, !model.isEditing, let selection = model.selection, selection.element == element else { return }
        open(LineEditor(selection: selection, in: bounds, finish: finishEditing), at: point)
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

    override func keyDown(with event: NSEvent) {
        if isPlacingText {
            // Con el teclado, el texto nuevo va al centro de lo que se ve.
            switch event.keyCode {
            case 36: addText(at: CGPoint(x: visibleRect.midX, y: visibleRect.midY))
            case 53: model.cancelPlacingText()
            default: super.keyDown(with: event)
            }
            return
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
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
            else if event.keyCode == 53 { if let drag { if !drag.isApplying { nudgeTask?.cancel(); self.drag = nil } } else { model.select(nil) } } else { super.keyDown(with: event) }
        }
    }
}

/// Centra la página cuando es más pequeña que la ventana.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let size = documentView?.frame.size else { return rect }
        if size.width < rect.width { rect.origin.x = (size.width - rect.width) / 2 }
        if size.height < rect.height { rect.origin.y = (size.height - rect.height) / 2 }
        return rect
    }
}

private extension PageElement {
    var isMovable: Bool { kind != .group && isEditable }
    var isResizable: Bool { kind == .image && isEditable }
}
private extension CGRect {
    var area: CGFloat { width * height }
}

/// Texto o imagen que se está moviendo, o imagen que cambia de tamaño.
struct Drag {
    enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }
        func point(in box: CGRect) -> CGPoint { CGPoint(x: isLeft ? box.minX : box.maxX, y: isTop ? box.minY : box.maxY) }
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
    let element: PageElement
    /// Esquina de la que se tira; sin ella, se mueve entera.
    let corner: Corner?
    let start: CGPoint
    var target: CGRect
    var hasMoved = false
    var isApplying = false
    var isFromKeyboard = false

    static let minSide: CGFloat = 8

    /// Al cambiar de tamaño se mantiene la proporción, salvo si `freely`. Siempre queda una parte dentro de la página.
    mutating func update(to point: CGPoint, page: CGRect, freely: Bool) {
        let old = element.bounds, dx = point.x - start.x, dy = point.y - start.y
        guard let corner else {
            let margin = min(Self.minSide, old.width, old.height)
            target = old.offsetBy(dx: min(max(dx, page.minX + margin - old.maxX), page.maxX - margin - old.minX),
                                  dy: min(max(dy, page.minY + margin - old.maxY), page.maxY - margin - old.minY))
            return
        }
        var sx = (old.width + (corner.isLeft ? -dx : dx)) / old.width, sy = (old.height + (corner.isTop ? -dy : dy)) / old.height
        let smallest = (x: min(1, Self.minSide / old.width), y: min(1, Self.minSide / old.height))
        if freely { (sx, sy) = (max(sx, smallest.x), max(sy, smallest.y)) } else {
            sx = max((sx + sy) / 2, smallest.x, smallest.y)
            sy = sx
        }
        let size = CGSize(width: old.width * sx, height: old.height * sy)
        target = CGRect(x: corner.isLeft ? old.maxX - size.width : old.minX, y: corner.isTop ? old.maxY - size.height : old.minY,
                        width: size.width, height: size.height)
    }
}
