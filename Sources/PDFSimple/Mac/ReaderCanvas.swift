#if os(macOS)
import AppKit
import PDFEngine
import SwiftUI

/// Las páginas que se leen, con desplazamiento y zoom.
struct ReaderCanvas: NSViewRepresentable {
    let model: EditorModel
    let document: OpenDocument
    let pages: [Int]
    let position: Int
    let isRightToLeft: Bool
    let zoom: EditorModel.Zoom
    let matches: [Int: [PageText.Match]]
    let currentMatch: SearchModel.Result?

    func makeNSView(context: Context) -> ReaderScrollView { ReaderScrollView(model: model) }
    func updateNSView(_ view: ReaderScrollView, context: Context) { view.show(self) }
}

final class ReaderScrollView: NSScrollView {
    private let model: EditorModel
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var shown: ReaderCanvas?

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        contentView = CenteringClipView()
        host.sizingOptions = []
        documentView = host
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = EditorModel.zoomRange.lowerBound
        maxMagnification = EditorModel.zoomRange.upperBound
        backgroundColor = .underPageBackgroundColor
        NotificationCenter.default.addObserver(self, selector: #selector(pinchEnded), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ new: ReaderCanvas) {
        let size = SpreadView.size(of: new.pages, in: new.document)
        let isOther = new.pages != shown?.pages || new.document.fileID != shown?.document.fileID || host.frame.size != size
        shown = new
        if isOther { host.setFrameSize(size) }
        applyZoom()
        if isOther {
            // Se empieza a leer por arriba y por el lado de la encuadernación contraria.
            let x = new.isRightToLeft ? size.width : 0
            contentView.scroll(to: contentView.constrainBoundsRect(NSRect(origin: NSPoint(x: x, y: 0), size: contentView.bounds.size)).origin)
            reflectScrolledClipView(contentView)
        }
        draw(new)
    }

    private func draw(_ new: ReaderCanvas) {
        host.rootView = AnyView(SpreadView(model: model, document: new.document, pages: new.pages, position: new.position, isRightToLeft: new.isRightToLeft,
                                           scale: magnification * (window?.backingScaleFactor ?? 2), matches: new.matches, currentMatch: new.currentMatch) { [weak self] box in
            self?.host.scrollToVisible(box.insetBy(dx: -40, dy: -60))
        })
    }

    override func layout() {
        super.layout()
        let before = magnification
        applyZoom()
        if let shown, magnification != before { draw(shown) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let shown { draw(shown) }
    }

    private func applyZoom() {
        guard let shown, contentSize.width > 0, contentSize.height > 0, host.frame.width > 0 else { return }
        let target: CGFloat = switch shown.zoom {
        case .scale(let scale): scale
        case .fit: min((contentSize.width - 32) / host.frame.width, (contentSize.height - 32) / host.frame.height)
        }
        let clamped = min(max(target, minMagnification), maxMagnification)
        if abs(clamped - magnification) > 0.0005 { magnification = clamped }
        let scale = magnification
        // Fuera del ciclo de actualización de SwiftUI.
        if model.visibleScale != scale { Task { [model] in model.visibleScale = scale } }
    }

    @objc private func pinchEnded() { model.zoom = .scale(magnification) }
}
#endif
