#if os(iOS)
import PDFEngine
import SwiftUI
import UIKit

/// Página actual con desplazamiento y zoom.
struct PageCanvas: UIViewRepresentable {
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

    func makeUIView(context: Context) -> PageScrollView { PageScrollView(model: model) }
    func updateUIView(_ view: PageScrollView, context: Context) {
        view.show(document, page: page, label: label, zoom: zoom)
        view.showGroup(selection?.page == page ? selection?.group : nil, selected: selection?.element)
        view.pageView.selected = selection?.page == page ? selection?.element : nil
        view.tool = tool
        view.pageView.markStyle = (mark, markColor)
        view.pageView.redactionMode = redactionMode
        view.pageView.drawingStyle = drawingStyle
        view.pageView.drafts = drafts
        (view.editor as? LineEditor)?.apply(newTextStyle)
        view.showMatches(matches, current: currentMatch.flatMap { $0.page == page ? $0.match : nil })
    }
}

final class PageScrollView: UIScrollView, UIScrollViewDelegate, PageArea {
    /// Píxeles de la imagen de la página entera. Al ampliar, la parte visible se dibuja aparte.
    private static let basePixels: CGFloat = 8_000_000
    private let model: EditorModel
    let pageView: PageView
    private var document: OpenDocument?
    private var page = -1
    private var zoom = EditorModel.Zoom.fit
    private var renderTask: Task<Void, Never>?
    private var elementsTask: Task<Void, Never>?
    private var renderedScale: CGFloat = 0
    /// Parte dibujada aparte al ampliar.
    private(set) var renderedDetail: CGRect?
    private var detailScale: CGFloat = 0
    private var laidOutSize = CGSize.zero
    private var keyboardHeight: CGFloat = 0
    /// Campo de texto o de formulario abierto.
    private(set) var editor: (any PageEditor)?

    var tool = EditorModel.Tool.none {
        didSet {
            pageView.tool = tool
            // Al marcar, censurar o dibujar, un dedo elige y dos desplazan.
            panGestureRecognizer.minimumNumberOfTouches = [.mark, .redact, .draw].contains(tool) ? 2 : 1
        }
    }

    init(model: EditorModel) {
        self.model = model
        pageView = PageView(model: model)
        super.init(frame: .zero)
        delegate = self
        backgroundColor = .secondarySystemBackground
        contentInsetAdjustmentBehavior = .never
        maximumZoomScale = EditorModel.zoomRange.upperBound
        addSubview(pageView)
        pageView.scroll = self
        model.pageArea = self
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        gestureRecognizers?.last?.delegate = pageView
        for (direction, action) in [(UISwipeGestureRecognizer.Direction.left, #selector(swipedForward)), (.right, #selector(swipedBack))] {
            let swipe = UISwipeGestureRecognizer(target: self, action: action)
            swipe.direction = direction
            swipe.delegate = pageView
            addGestureRecognizer(swipe)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved), name: UIResponder.keyboardWillHideNotification, object: nil)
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
        // Ha cambiado el idioma: lo que dice VoiceOver se rehace.
        if !changed, pageView.accessibilityLabel != label { pageView.updateAccessibility() }
        pageView.accessibilityLabel = label
        self.document = document
        pageView.pageNumber = { [weak self] in self?.page }
        pageView.findSpan = { [weak self] start, end in
            guard let self, let document = self.document else { return nil }
            let page = self.page
            return try? await document.engine.span(from: start, to: end, page: page).map { ($0, page) }
        }
        if changed || edited {
            renderedScale = 0
            // Al rellenar un formulario, la página cambia mientras ya se escribe en el campo siguiente.
            if editor is LineEditor || editor is FieldEditor && (changed || resized) { Task { await model.finishTextEditing() } }
            loadElements(document, page)
        }
        if changed || resized {
            self.page = page
            pageView.cancelMark()
            pageView.fields = []
            // La miniatura sirve de vista previa mientras se dibuja la página.
            pageView.show(document.cachedThumbnail(page).map { .image($0) } ?? .loading)
            zoomScale = 1
            pageView.frame = CGRect(origin: .zero, size: document.pageSizes[page])
            contentSize = pageView.frame.size
        }
        applyZoom()
        if changed || resized { contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top) }
        renderIfNeeded(edited: edited)
    }

    // MARK: Búsqueda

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
        reveal(box.insetBy(dx: -40, dy: -60))
    }

    // MARK: Zoom y posición

    /// Parte visible, sin lo que tapa el teclado.
    var visiblePage: CGRect {
        var seen = bounds
        seen.size.height -= keyboardHeight
        return pageView.convert(seen, from: self).intersection(pageView.bounds)
    }

    /// Lleva a la vista una parte de la página.
    func reveal(_ box: CGRect, animated: Bool = true) {
        scrollRectToVisible(pageView.convert(box.intersection(pageView.bounds), to: self), animated: animated)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { pageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        center()
        pageView.updateLines()
        editor?.place(in: self)
        reportScale()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        model.zoom = scale <= fitScale * 1.01 ? .fit : .scale(scale)
        renderIfNeeded()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { if !isZooming { renderIfNeeded() } }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        applyZoom()
        editor?.place(in: self)
        renderIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            // La vista se retira con un campo abierto: lo escrito no se pierde.
            if let editor { Task { [model] in await model.finishTextEditing(); _ = editor } }
        } else { renderIfNeeded() }
    }

    private var fitScale: CGFloat {
        let size = pageView.bounds.size, margin: CGFloat = traitCollection.horizontalSizeClass == .compact ? 12 : 32
        guard size.width > 0, size.height > 0 else { return 1 }
        return max(0.02, min((bounds.width - margin) / size.width, (bounds.height - margin) / size.height))
    }

    private func applyZoom() {
        guard page >= 0, bounds.width > 40, bounds.height > 40, !isZooming, !isZoomBouncing else { return }
        minimumZoomScale = min(fitScale, 1)
        let target = switch zoom {
        case .scale(let scale): min(max(scale, minimumZoomScale), maximumZoomScale)
        case .fit: min(fitScale, maximumZoomScale)
        }
        if abs(target - zoomScale) > 0.0005 { zoomScale = target }
        center()
        pageView.updateLines()
        reportScale()
    }

    /// Centra la página cuando es más pequeña que la pantalla y deja sitio al teclado y a la barra de formato.
    private func center() {
        let isWriting = editor != nil, top: CGFloat = isWriting ? 72 : 0
        let free = CGSize(width: bounds.width - contentSize.width, height: bounds.height - contentSize.height)
        let side = max(0, free.width / 2), above = max(top, free.height / 2, 0)
        let wanted = UIEdgeInsets(top: above, left: side, bottom: max(free.height / 2, 0, isWriting ? keyboardHeight + 16 : 0), right: side)
        if contentInset != wanted { contentInset = wanted }
    }

    private func reportScale() {
        let scale = zoomScale
        guard model.visibleScale != scale else { return }
        // Fuera del ciclo de actualización de SwiftUI.
        Task { [model] in model.visibleScale = scale }
    }

    @objc private func keyboardMoved(_ notification: Notification) {
        guard let window, let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let area = convert(bounds, to: window), keyboard = window.convert(frame, from: window.screen.coordinateSpace)
        keyboardHeight = notification.name == UIResponder.keyboardWillHideNotification ? 0 : max(0, area.maxY - keyboard.minY)
        center()
        showEditor()
    }

    // MARK: Dibujo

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

    /// Dibuja la página entera hasta un tamaño razonable y, si se ha ampliado más, la parte visible con todo detalle.
    private func renderIfNeeded(edited: Bool = false) {
        guard let document, let window, bounds.width > 40, page >= 0 else { return }
        let wanted = zoomScale * window.screen.scale, size = pageView.bounds.size
        let base = min(wanted, (Self.basePixels / max(1, size.width * size.height)).squareRoot())
        let needsBase = abs(base - renderedScale) > 0.001
        var detail: CGRect?
        if wanted > base * 1.05 {
            let seen = visiblePage
            if seen.isEmpty { return }
            let known = renderedDetail.map { $0.contains(seen) } ?? false
            if needsBase || !known || abs(detailScale - wanted) > 0.001 {
                // Un margen alrededor evita volver a dibujar con cada pequeño movimiento.
                detail = seen.insetBy(dx: -seen.width * 0.25, dy: -seen.height * 0.25).intersection(pageView.bounds)
            }
        } else if renderedDetail != nil { renderedDetail = nil; pageView.showDetail(nil, in: .zero) }
        guard needsBase || detail != nil else { return }
        renderTask?.cancel()
        let page = page
        renderTask = Task(priority: .userInitiated) { [weak self] in
            // Agrupa los cambios seguidos al ampliar o desplazar.
            if self?.pageView.isSharp == true, !edited { try? await Task.sleep(for: .milliseconds(80)) }
            guard !Task.isCancelled else { return }
            let full = needsBase ? try? await document.engine.render(page: page, scale: base).image : nil
            var part: CGImage?
            if let detail, !Task.isCancelled { part = try? await document.engine.render(page: page, scale: wanted, area: detail).image }
            guard !Task.isCancelled, let self else { return }
            // Las dos a la vez: nunca se mezcla la página de antes con la de después.
            if needsBase {
                renderedScale = base
                pageView.isSharp = full != nil
                pageView.show(full.map { .image($0) } ?? .failed)
            }
            if let detail, let part {
                (renderedDetail, detailScale) = (detail, wanted)
                pageView.showDetail(part, in: detail)
            } else if needsBase { renderedDetail = nil; pageView.showDetail(nil, in: .zero) }
        }
    }

    // MARK: Gestos

    @objc private func tapped(_ tap: UITapGestureRecognizer) { pageView.tap(at: tap.location(in: pageView)) }

    /// Con la página entera a la vista, deslizar pasa de página.
    @objc private func swipedForward() { turnPage(1) }
    @objc private func swipedBack() { turnPage(-1) }
    func turnPage(_ step: Int) {
        guard contentSize.width <= bounds.width + 1, tool == .none, editor == nil else { return }
        model.turnPage(step)
    }

    /// Desplaza la vista si el dedo está junto a un borde. Devuelve si se ha movido.
    func follow(_ finger: CGPoint) -> Bool {
        let edge: CGFloat = 44, x = finger.x - bounds.minX, y = finger.y - bounds.minY
        func speed(_ v: CGFloat, _ length: CGFloat) -> CGFloat { v < edge ? -(edge - max(v, 0)) / 5 : v > length - edge ? (edge - max(length - v, 0)) / 5 : 0 }
        let least = CGPoint(x: -contentInset.left, y: -contentInset.top)
        let most = CGPoint(x: max(least.x, contentSize.width + contentInset.right - bounds.width), y: max(least.y, contentSize.height + contentInset.bottom - bounds.height))
        let next = CGPoint(x: min(max(contentOffset.x + speed(x, bounds.width), least.x), most.x), y: min(max(contentOffset.y + speed(y, bounds.height), least.y), most.y))
        guard next != contentOffset else { return false }
        contentOffset = next
        return true
    }

    // MARK: Edición de texto

    /// Edita la línea seleccionada.
    func edit(_ selection: EditorModel.Selection) {
        guard editor == nil, selection.page == page else { return }
        pageView.edit(selection)
    }
    func editSelection() { if let element = pageView.selected { pageView.beginEditing(element) } }

    func open(_ editor: any PageEditor, isNew: Bool = false) {
        guard self.editor == nil else { return }
        self.editor = editor
        editor.onEnd = { [weak self] in
            self?.editor = nil
            self?.pageView.updateAccessibility()
            self?.pageView.updateLines()
            UIView.animate(withDuration: 0.2) { self?.center() }
        }
        // En un iPhone la página entera se ve muy pequeña para escribir.
        let readable = min(15 / max(editor.pageFontSize, 1), 3)
        if zoomScale < readable * 0.9 {
            zoom = .scale(readable)
            model.zoom = zoom
            applyZoom()
        }
        addSubview(editor)
        center()
        editor.place(in: self)
        pageView.updateLines()
        editor.start()
        model.beginTextEditing(editor, isNew: isNew)
        showEditor()
        renderIfNeeded()
    }

    private func showEditor() {
        guard let editor else { return }
        // Encima queda sitio para la barra de formato.
        var box = editor.frame.insetBy(dx: -8, dy: -12)
        box.origin.y -= 60
        box.size.height += 60
        scrollRectToVisible(box, animated: false)
    }
}

/// Dibuja la página en puntos PDF, con el origen arriba a la izquierda, y permite tocar sus elementos.
final class PageView: UIView, UIGestureRecognizerDelegate {
    enum Content { case loading, image(CGImage), failed }

    private let model: EditorModel
    weak var scroll: PageScrollView?
    private let imageLayer = CALayer(), detailLayer = CALayer(), dragLayer = CALayer()
    private let fieldLayer = CAShapeLayer(), matchLayer = CAShapeLayer(), currentMatchLayer = CAShapeLayer(), markLayer = CAShapeLayer(), draftLayer = CALayer()
    private let outlineLayer = CAShapeLayer(), handleLayer = CAShapeLayer()
    private let failure = UILabel()
    private lazy var dragPan = UIPanGestureRecognizer(target: self, action: #selector(panned))

    var isSharp = false
    var tool = EditorModel.Tool.none { didSet { if tool != oldValue { cancelMark(); stroke = nil } } }
    var markStyle: (mark: Mark, color: MarkColor) = (.highlight, .yellow)
    /// Texto entre dos puntos de la página, y la página a la que pertenece.
    var findSpan: (CGPoint, CGPoint) async -> (TextSpan, Int)? = { _, _ in nil }
    var pageNumber: () -> Int? = { nil }
    var redactionMode = EditorModel.RedactionMode.text { didSet { if redactionMode != oldValue { cancelMark() } } }
    var drawingStyle = Drawing.Style()
    /// Dibujos que aún no están en la imagen de la página.
    var drafts: [Drawing] = [] { didSet { if drafts != oldValue { drawDrafts() } } }
    private var isRedactingArea: Bool { tool == .redact && redactionMode == .area }
    var elements: PageElements? { didSet { updateAccessibility() } }
    /// Se conservan mientras se vuelve a leer la página, para poder seguir rellenando.
    var fields: [FormField] = [] { didSet { if fields != oldValue { updateFields(); updateAccessibility() } } }
    /// Resultados de la búsqueda: los recuadros de cada uno y cuál es el actual.
    var matchBoxes: [[TextShape]] = [] { didSet { if matchBoxes != oldValue { updateMatches() } } }
    var currentMatch: Int? { didSet { if currentMatch != oldValue { updateMatches() } } }
    var currentMatchBox: CGRect? {
        guard let currentMatch, matchBoxes.indices.contains(currentMatch), let first = matchBoxes[currentMatch].first else { return nil }
        return matchBoxes[currentMatch].dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
    }
    var selected: PageElement? { didSet { if selected != oldValue { updateLines() } } }

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .white
        overrideUserInterfaceStyle = .light
        clipsToBounds = true
        for one in [imageLayer, detailLayer, fieldLayer, matchLayer, currentMatchLayer, markLayer, draftLayer, dragLayer, outlineLayer, handleLayer] { layer.addSublayer(one) }
        for one in [imageLayer, detailLayer] { one.minificationFilter = .trilinear }
        fieldLayer.fillColor = CGColor(srgbRed: 0.2, green: 0.5, blue: 1, alpha: 0.16)
        matchLayer.fillColor = CGColor(srgbRed: 1, green: 0.85, blue: 0, alpha: 0.4)
        currentMatchLayer.fillColor = CGColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 0.5)
        dragLayer.opacity = 0.8
        handleLayer.fillColor = UIColor.white.cgColor
        failure.text = L("No se puede mostrar esta página")
        failure.textColor = .darkGray
        failure.textAlignment = .center
        failure.adjustsFontSizeToFitWidth = true
        failure.isHidden = true
        addSubview(failure)
        dragPan.maximumNumberOfTouches = 1
        dragPan.delegate = self
        addGestureRecognizer(dragPan)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var zoom: CGFloat { max(scroll?.zoomScale ?? 1, 0.01) }

    /// Los cambios de las capas no se animan.
    private func now(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        now { imageLayer.frame = bounds }
        failure.frame = bounds.insetBy(dx: 20, dy: 20)
    }

    private var pageImage: CGImage?

    func show(_ content: Content) {
        if case .loading = content { isSharp = false }
        if drag?.isApplying == true { drag = nil }
        if marking?.isApplying == true { marking = nil }
        model.forgetAppliedDrafts()
        if case .image(let image) = content { pageImage = image } else { pageImage = nil }
        if case .failed = content { failure.isHidden = false } else { failure.isHidden = true }
        now { imageLayer.contents = pageImage }
        if !isSharp { showDetail(nil, in: .zero) }
    }

    func showDetail(_ image: CGImage?, in area: CGRect) {
        now {
            detailLayer.contents = image
            detailLayer.frame = area
        }
    }

    // MARK: Recuadros

    private func updateFields() {
        let path = CGMutablePath()
        for field in fields where !field.isReadOnly { path.addRect(field.bounds) }
        now { fieldLayer.path = path }
    }

    private func updateMatches() {
        let others = CGMutablePath(), current = CGMutablePath()
        for (index, boxes) in matchBoxes.enumerated() {
            for box in boxes { (index == currentMatch ? current : others).addPath(box.grown(1, 1.5).path) }
        }
        now {
            matchLayer.path = others
            currentMatchLayer.path = current
        }
    }

    /// Selección, esquinas y arrastre. El grosor se compensa con el zoom.
    func updateLines() {
        let path = CGMutablePath(), handles = CGMutablePath(), tint = UIColor.tintColor.resolvedColor(with: traitCollection)
        var color = tint, fill: CGFloat = 0.18, dash: [NSNumber]?
        var corners: CGRect?
        if let drag, drag.hasMoved {
            drag.outline.forEach { path.addPath($0.path) }
            fill = 0
            corners = drag.element.isResizable ? drag.target : nil
        } else if let selected, scroll?.editor == nil {
            for shape in selected.outline { path.addPath(shape.grown(1.5, 1.5).path) }
            if !selected.isEditable { (color, dash) = (.systemGray, [8, 6].map { NSNumber(value: $0 / zoom) }) }
            corners = selected.isResizable ? selected.bounds : nil
        }
        if let corners {
            let side = 12 / zoom
            for corner in Drag.Corner.allCases {
                let point = corner.point(in: corners)
                handles.addEllipse(in: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side))
            }
        }
        now {
            (outlineLayer.path, outlineLayer.lineWidth, outlineLayer.lineDashPattern) = (path, 2 / zoom, dash)
            (outlineLayer.strokeColor, outlineLayer.fillColor) = (color.cgColor, color.withAlphaComponent(fill).cgColor)
            (handleLayer.path, handleLayer.lineWidth, handleLayer.strokeColor) = (handles, 1.5 / zoom, tint.cgColor)
        }
    }

    // MARK: Toques

    override var canBecomeFirstResponder: Bool { true }

    /// Lo que hay bajo el dedo. Las letras pequeñas y las casillas admiten un toque cercano.
    private func near<T>(_ point: CGPoint, _ find: (CGPoint) -> T?) -> T? {
        if let exact = find(point) { return exact }
        for distance in [5.0, 10, 15] {
            for turn in 0..<8 {
                let angle = Double(turn) * .pi / 4
                if let found = find(CGPoint(x: point.x + distance / zoom * cos(angle), y: point.y + distance / zoom * sin(angle))) { return found }
            }
        }
        return nil
    }

    func tap(at point: CGPoint) {
        if scroll?.editor is FieldEditor {
            model.finishField()
            if let field = near(point, field) { activate(field) }
            return
        }
        if model.isEditingText {
            Task { await model.finishTextEditing() }
            return
        }
        becomeFirstResponder()
        let isInside = bounds.contains(point)
        switch tool {
        case .text: if isInside { addText(at: point) }; return
        case .note: if isInside { model.placeNote(at: point) }; return
        case .draw:
            // Un toque a mano alzada es un punto, como el de una i.
            if isInside, drawingStyle.shape == .freehand { stroke = [point]; finishStroke() }
            return
        case .mark, .redact: return
        case .none: break
        }
        guard isInside else { model.select(nil); return }
        if let field = field(at: point) ?? (elements?.element(at: point) == nil ? near(point, field) : nil) {
            model.select(nil)
            activate(field)
            return
        }
        guard let element = near(point, target) else { model.select(nil); return }
        // Un toque selecciona; otro sobre lo mismo, edita. En un grupo, el segundo selecciona la parte tocada.
        if element == selected, element.kind == .group { Task { await model.openPart(at: point) }; return }
        guard element == selected, element.isEditable else { model.select(element); return }
        if case .text = element.kind { beginEditing(element) }
        else if element.isNote { model.editNote() }
        else if elements?.isPicture == true { model.explainPicture(asked: true) }
    }

    /// Un toque elige la marca y otro, el texto que tiene debajo.
    private func target(at point: CGPoint) -> PageElement? {
        guard let top = elements?.element(at: point), case .annotation = top.kind, !top.isNote,
              let below = elements?.element(at: point, below: true) else { return elements?.element(at: point) }
        return selected == top || selected == below ? below : top
    }

    // MARK: Arrastrar

    private var drag: Drag? {
        didSet {
            now {
                if let drag, drag.hasMoved {
                    if oldValue?.hasMoved != true { dragLayer.contents = picture(of: drag.element) }
                    dragLayer.frame = drag.target
                    // De un texto inclinado, sin las líneas de al lado.
                    let mask = CAShapeLayer(), path = CGMutablePath()
                    drag.outline.forEach { path.addPath($0.offset(dx: -drag.target.minX, dy: -drag.target.minY).grown(1.5, 1.5).path) }
                    mask.path = path
                    dragLayer.mask = drag.outline.contains(where: \.isSlanted) ? mask : nil
                } else { dragLayer.contents = nil }
            }
            updateLines()
        }
    }

    /// Lo que se ve ahora en el recuadro del elemento.
    private func picture(of element: PageElement) -> CGImage? {
        guard let pageImage, bounds.width > 0 else { return nil }
        let scale = CGFloat(pageImage.width) / bounds.width
        return pageImage.cropping(to: element.bounds.applying(CGAffineTransform(scaleX: scale, y: scale)))
    }

    private func corner(of box: CGRect, at point: CGPoint) -> Drag.Corner? {
        // En una imagen pequeña las esquinas no ocupan el centro: desde ahí se mueve.
        let reach = max(min(22 / zoom, min(box.width, box.height) * 0.3), 10 / zoom)
        return Drag.Corner.allCases.map { ($0, $0.point(in: box)) }.map { ($0.0, max(abs($0.1.x - point.x), abs($0.1.y - point.y))) }
            .filter { $0.1 <= reach }.min { $0.1 < $1.1 }?.0
    }

    /// El arrastre propio solo empieza sobre lo seleccionado, o marcando texto. En otro caso, se desplaza la página.
    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === dragPan else { return true }
        let now = dragPan.location(in: self), moved = dragPan.translation(in: self)
        return beginDrag(from: CGPoint(x: now.x - moved.x, y: now.y - moved.y), to: now)
    }

    /// Devuelve si el arrastre es para lo seleccionado o para marcar, y no para desplazar la página.
    func beginDrag(from start: CGPoint, to now: CGPoint) -> Bool {
        guard !model.isEditingText else { return false }
        if tool == .draw {
            model.holdDrawing()
            stroke = [start, now]
            return true
        }
        if tool == .mark {
            guard marking?.isApplying != false else { return false }
            marking = Marking(start: start, end: now)
            return true
        }
        if tool == .redact {
            // Las letras se numeran de nuevo tras cada cambio: hay que esperar a que termine el anterior.
            guard !model.isEditing, marking?.isApplying != false else { return false }
            marking = Marking(start: start, end: now)
            return true
        }
        guard tool == .none, !model.isEditing, drag == nil, let selected, selected.isMovable else { return false }
        let corner = selected.isResizable ? corner(of: selected.bounds, at: start) : nil
        guard corner != nil || selected.touches(start, margin: 10 / zoom) else { return false }
        drag = Drag(element: selected, corner: corner, start: start, target: selected.bounds)
        return true
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // El campo abierto se ocupa de sus propios toques.
        if let editor = scroll?.editor, touch.view?.isDescendant(of: editor) == true { return false }
        return true
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gesture === dragPan && other === scroll?.panGestureRecognizer
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gesture is UISwipeGestureRecognizer && other === scroll?.panGestureRecognizer
    }

    private var followTask: Task<Void, Never>?

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began, .changed:
            dragged(to: pan.location(in: self))
            guard followTask == nil, stroke == nil else { return }
            // Junto a un borde la página sigue desplazándose aunque el dedo esté quieto.
            followTask = Task { [weak self] in
                while !Task.isCancelled, let self, let scroll {
                    if scroll.follow(dragPan.location(in: scroll)) { dragged(to: dragPan.location(in: self)) }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
        case .ended:
            stopFollowing()
            endDrag()
        default:
            stopFollowing()
            stroke = nil
            if marking?.isApplying == false { cancelMark() }
            if drag?.isApplying == false { drag = nil }
        }
    }

    private func stopFollowing() {
        followTask?.cancel()
        followTask = nil
    }

    func endDrag() {
        if stroke != nil { finishStroke() } else if marking?.isApplying == false { finishMarking() } else if let drag, !drag.isApplying { apply(drag) }
    }

    func dragged(to point: CGPoint) {
        if stroke != nil { stroke?.append(point) } else if marking?.isApplying == false {
            marking?.end = point
            updateMarking()
        } else if var drag, !drag.isApplying {
            drag.hasMoved = true
            drag.update(to: point, page: bounds, freely: false)
            self.drag = drag
        }
    }

    private func apply(_ moved: Drag) {
        var drag = moved
        guard drag.hasMoved, drag.target != drag.element.bounds, let selection = model.selection, selection.element == drag.element
        else { self.drag = nil; return }
        // Se ve en su sitio nuevo hasta que llega la página cambiada.
        drag.isApplying = true
        self.drag = drag
        Task { if await !model.move(selection, to: drag.target) { self.drag = nil } }
    }

    private var offset = CGPoint.zero
    private var nudgeTask: Task<Void, Never>?

    /// Mueve lo seleccionado desde el teclado o VoiceOver. Las pulsaciones seguidas forman un solo cambio.
    func nudge(_ element: PageElement, _ dx: CGFloat, _ dy: CGFloat) {
        guard !model.isEditing, element.isMovable, drag.map({ $0.isFromKeyboard && !$0.isApplying }) ?? true else { return }
        var drag = drag ?? Drag(element: element, corner: nil, start: .zero, target: element.bounds, isFromKeyboard: true)
        offset = drag.hasMoved ? CGPoint(x: offset.x + dx, y: offset.y + dy) : CGPoint(x: dx, y: dy)
        drag.hasMoved = true
        drag.update(to: offset, page: bounds, freely: false)
        self.drag = drag
        scroll?.reveal(drag.target)
        nudgeTask?.cancel()
        nudgeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, let drag = self.drag, drag.isFromKeyboard, !drag.isApplying else { return }
            apply(drag)
        }
    }

    // MARK: Dibujar

    /// Por donde ha pasado el dedo en el trazo actual.
    private var stroke: [CGPoint]? { didSet { if stroke != oldValue { drawDrafts() } } }
    private func drawing(_ points: [CGPoint]) -> Drawing? { Drawing(drawingStyle, through: points, page: bounds) }

    private func drawDrafts() {
        now {
            draftLayer.sublayers = (drafts + [stroke.flatMap(drawing)].compactMap { $0 }).map { one in
                let layer = CAShapeLayer()
                (layer.path, layer.fillColor, layer.contentsScale) = (one.outline, one.style.color.cgColor, self.layer.contentsScale)
                return layer
            }
        }
    }

    private func finishStroke() {
        guard let stroke else { return }
        if let drawing = drawing(stroke), let page = pageNumber() { model.addDrawing(drawing, page: page) }
        self.stroke = nil
    }

    // MARK: Marcar texto

    /// Marca que se está haciendo con el dedo.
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
    private var marking: Marking? { didSet { drawMarking() } }
    private var spanTask: Task<Void, Never>?

    func cancelMark() {
        spanTask?.cancel()
        spanTask = nil
        marking = nil
    }

    /// Busca el texto bajo el dedo, de uno en uno: si llegan varios movimientos, solo cuenta el último.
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
        let path = CGMutablePath()
        if tool == .redact {
            marking?.boxes.forEach { path.addPath($0.path) }
            now { markLayer.path = path; markLayer.fillColor = CGColor(gray: 0, alpha: 0.55) }
            return
        }
        for box in marking?.boxes ?? [] {
            switch markStyle.mark {
            case .highlight: path.addPath(box.path)
            case .underline: path.addPath(box.line(at: 1).path)
            case .strikeOut: path.addPath(box.line(at: 0.5).path)
            }
        }
        now {
            markLayer.path = path
            markLayer.fillColor = markStyle.color.cgColor(for: markStyle.mark).copy(alpha: markStyle.mark == .highlight ? 0.5 : 1)
        }
    }

    // MARK: Formularios

    /// Lo seleccionado manda: una firma recién puesta encima de un campo se tiene que poder mover.
    private func field(at point: CGPoint) -> FormField? {
        if let selected, selected.bounds.insetBy(dx: -6, dy: -6).contains(point) { return nil }
        return fields.first { !$0.isReadOnly && $0.bounds.contains(point) }
    }

    func activate(_ field: FormField) {
        guard !field.isReadOnly else { return }
        switch field.kind {
        case .text: openEditor(field)
        case .check: model.fill(field) { $0.isOn ? [] : [$0.state] }
        case .radio: model.fill(field) { [$0.state] }
        case .choice, .list: Task { await showOptions(field) }
        }
    }

    /// Desde VoiceOver.
    func press(_ field: FormField) {
        if scroll?.editor is FieldEditor { model.finishField() }
        guard tool == .none, !model.isEditingText else { return }
        activate(field)
    }

    private func showOptions(_ field: FormField) async {
        let file = model.document?.fileID
        var options = field.options.map { (title: $0.label, isOn: field.values.contains($0.value)) }
        let other = field.isEditable ? options.count : nil
        if field.isEditable { options.append((L("Escribir otro valor…"), false)) }
        if !field.values.isEmpty { options.append((L("Quitar selección"), false)) }
        guard let choice = await Chooser.menu(options, title: field.label, from: self, at: field.bounds), model.document?.fileID == file else { return }
        if choice == other { openEditor(field); return }
        guard field.options.indices.contains(choice) else { model.fill(field) { _ in [] }; return }
        let value = field.options[choice].value
        model.fill(field) { field in
            guard field.allowsMultiple else { return [value] }
            // En el orden de la lista.
            return field.options.map(\.value).filter { ($0 == value) != field.values.contains($0) }
        }
    }

    private func openEditor(_ field: FormField) {
        guard let scroll, scroll.editor == nil else { return }
        if drag?.isApplying != true { drag = nil }
        scroll.open(FieldEditor(field, file: model.document?.fileID) { [weak self, model] ending in
            switch ending {
            case .cancel: Task { await model.finishTextEditing(cancel: true) }
            case .done: model.finishField()
            case .next(let step):
                model.finishField()
                self?.openNext(field, step)
            }
        })
    }

    /// Pasa al campo de texto anterior o siguiente de la página.
    private func openNext(_ field: FormField, _ step: Int) {
        let open = fields.filter(\.isWritable)
        guard let index = open.firstIndex(where: { $0.isSame(as: field) }), open.indices.contains(index + step) else { return }
        openEditor(open[index + step])
    }

    // MARK: Edición de texto

    func beginEditing(_ element: PageElement) {
        if drag?.isApplying != true { drag = nil }
        guard let scroll, scroll.editor == nil, !model.isEditing, let selection = model.selection, selection.element == element,
              element.isEditable, case .text = element.kind else { return }
        scroll.open(LineEditor(selection: selection, finish: finishEditing))
    }

    func edit(_ selection: EditorModel.Selection) {
        if drag?.isApplying != true { drag = nil }
        guard let scroll, scroll.editor == nil, !model.isEditing else { return }
        scroll.open(LineEditor(selection: selection, finish: finishEditing))
    }

    /// Abre un campo vacío en ese punto de la página.
    private func addText(at point: CGPoint) {
        guard let scroll, scroll.editor == nil, let page = model.placeText(at: point, in: elements) else { return }
        scroll.open(LineEditor(at: point, page: page, style: model.newTextStyle, finish: finishEditing), isNew: true)
    }

    private func finishEditing(cancel: Bool) { Task { [model] in await model.finishTextEditing(cancel: cancel) } }

    // MARK: Teclado y accesibilidad

    override var keyCommands: [UIKeyCommand]? {
        var commands = [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape)),
                        UIKeyCommand(input: UIKeyCommand.inputPageUp, modifierFlags: [], action: #selector(pageUp)),
                        UIKeyCommand(input: UIKeyCommand.inputPageDown, modifierFlags: [], action: #selector(pageDown))]
        if selected?.kind == .group { commands.append(UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(enter))) }
        if selected?.isEditable == true {
            commands.append(UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(enter)))
            for key in ["\u{8}", UIKeyCommand.inputDelete] { commands.append(UIKeyCommand(input: key, modifierFlags: [], action: #selector(erase))) }
        }
        if selected?.isMovable == true {
            for key in [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow] {
                commands.append(UIKeyCommand(input: key, modifierFlags: [], action: #selector(arrow)))
                commands.append(UIKeyCommand(input: key, modifierFlags: .shift, action: #selector(arrow)))
            }
        }
        for command in commands { command.wantsPriorityOverSystemBehavior = true }
        return commands
    }
    @objc private func escape() {
        if tool != .none { cancelMark(); model.cancelTool() }
        else if let drag { if !drag.isApplying { nudgeTask?.cancel(); self.drag = nil } } else { model.select(nil) }
    }
    @objc private func pageUp() { model.turnPage(-1) }
    @objc private func pageDown() { model.turnPage(1) }
    @objc private func enter() { if let selected { if selected.kind == .group { openGroup(selected) } else if selected.isNote { model.editNote() } else { beginEditing(selected) } } }
    @objc private func erase() { deleteSelection() }
    @objc private func arrow(_ command: UIKeyCommand) {
        guard let selected else { return }
        let step: CGFloat = command.modifierFlags.contains(.shift) ? 10 : 1
        switch command.input {
        case UIKeyCommand.inputLeftArrow: nudge(selected, -step, 0)
        case UIKeyCommand.inputRightArrow: nudge(selected, step, 0)
        case UIKeyCommand.inputUpArrow: nudge(selected, 0, -step)
        default: nudge(selected, 0, step)
        }
    }

    /// ⌘C con una línea seleccionada.
    override func copy(_ sender: Any?) { if case .text(let text)? = selected?.kind { Platform.copy(text) } }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(copy(_:)) { if case .text? = selected?.kind { return true } else { return false } }
        return super.canPerformAction(action, withSender: sender)
    }

    func selectFromAccessibility(_ element: PageElement) {
        model.select(element)
        scroll?.reveal(element.bounds.insetBy(dx: -20, dy: -20))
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

    /// Grupo del que se enseñan las partes.
    var openedGroup: OpenedGroup?

    /// Lleva VoiceOver a un elemento, si no se está escribiendo.
    func speak(_ element: PageElement) {
        guard scroll?.editor == nil, let found = accessibilityElements?.lazy.compactMap({ $0 as? ElementAccessibility }).first(where: { $0.element == element }) else { return }
        UIAccessibility.post(notification: .layoutChanged, argument: found)
    }

    func openGroup(_ element: PageElement) {
        AccessibilityNotification.Announcement(L("Abriendo el grupo…")).post()
        Task {
            await model.openGroup(element)
            if let part = model.selection, part.group != nil { scroll?.reveal(part.element.bounds.insetBy(dx: -20, dy: -20)) }
        }
    }

    /// El gesto de VoiceOver para volver atrás sale del grupo.
    override func accessibilityPerformEscape() -> Bool {
        guard openedGroup != nil, scroll?.editor == nil else { return super.accessibilityPerformEscape() }
        model.select(nil)
        return true
    }

    func updateAccessibility() {
        let items = (elements?.items ?? []).filter { openedGroup?.isRemainder($0) != true }.sorted { ($0.bounds.minY.rounded(), $0.bounds.minX) < ($1.bounds.minY.rounded(), $1.bounds.minX) }
        accessibilityElements = fields.map { FieldAccessibility($0, in: self) } + items.map { ElementAccessibility($0, in: self) }
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }
}
#endif
