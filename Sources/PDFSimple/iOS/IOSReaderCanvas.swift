#if os(iOS)
import PDFEngine
import SwiftUI
import UIKit

/// Las páginas que se leen, con desplazamiento y zoom.
struct ReaderCanvas: UIViewRepresentable {
    let model: EditorModel
    let document: OpenDocument
    let pages: [Int]
    let position: Int
    let isRightToLeft: Bool
    let zoom: EditorModel.Zoom
    let matches: [Int: [PageText.Match]]
    let currentMatch: SearchModel.Result?

    func makeUIView(context: Context) -> ReaderScrollView { ReaderScrollView(model: model) }
    func updateUIView(_ view: ReaderScrollView, context: Context) { view.show(self) }
}

final class ReaderScrollView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// Píxeles de cada página: más, con el zoom al máximo, no caben en la memoria de un iPhone.
    private static let maxPixels: CGFloat = 16_000_000
    private let model: EditorModel
    private let host = UIHostingController(rootView: AnyView(EmptyView()))
    private var shown: ReaderCanvas?
    private var laidOutSize = CGSize.zero
    private var pageSize = CGSize.zero

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        delegate = self
        backgroundColor = .secondarySystemBackground
        contentInsetAdjustmentBehavior = .never
        maximumZoomScale = EditorModel.zoomRange.upperBound
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        addSubview(host.view)
        for (direction, action) in [(UISwipeGestureRecognizer.Direction.left, #selector(swipedLeft)), (.right, #selector(swipedRight))] {
            let swipe = UISwipeGestureRecognizer(target: self, action: action)
            swipe.direction = direction
            swipe.delegate = self
            addGestureRecognizer(swipe)
        }
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        twice.numberOfTapsRequired = 2
        addGestureRecognizer(twice)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ new: ReaderCanvas) {
        let size = SpreadView.size(of: new.pages, in: new.document)
        let isOther = new.pages != shown?.pages || new.document.fileID != shown?.document.fileID || size != pageSize
        shown = new
        if isOther {
            pageSize = size
            zoomScale = 1
            host.view.frame = CGRect(origin: .zero, size: size)
            contentSize = size
        }
        applyZoom()
        // Se empieza a leer por arriba y, en los libros japoneses, por la derecha.
        if isOther { contentOffset = CGPoint(x: new.isRightToLeft ? max(-contentInset.left, contentSize.width - bounds.width) : -contentInset.left, y: -contentInset.top) }
        draw()
    }

    private func draw() {
        guard let shown else { return }
        let most = shown.pages.map { shown.document.pageSizes[$0] }.map { (Self.maxPixels / max(1, $0.width * $0.height)).squareRoot() }.min() ?? 1
        host.rootView = AnyView(SpreadView(model: model, document: shown.document, pages: shown.pages, position: shown.position, isRightToLeft: shown.isRightToLeft,
                                           scale: min(zoomScale * traitCollection.displayScale, most), matches: shown.matches, currentMatch: shown.currentMatch) { [weak self] box in
            guard let self else { return }
            scrollRectToVisible(host.view.convert(box.insetBy(dx: -40, dy: -60), to: self), animated: true)
        })
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { host.view }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center(); reportScale() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        model.zoom = scale <= fitScale * 1.01 ? .fit : .scale(scale)
        draw()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        applyZoom()
        draw()
    }

    private var fitScale: CGFloat {
        let margin: CGFloat = traitCollection.horizontalSizeClass == .compact ? 12 : 32
        guard pageSize.width > 0, pageSize.height > 0 else { return 1 }
        return max(0.02, min((bounds.width - margin) / pageSize.width, (bounds.height - margin) / pageSize.height))
    }

    private func applyZoom() {
        guard let shown, bounds.width > 40, bounds.height > 40, !isZooming, !isZoomBouncing else { return }
        minimumZoomScale = min(fitScale, 1)
        let target = switch shown.zoom {
        case .scale(let scale): min(max(scale, minimumZoomScale), maximumZoomScale)
        case .fit: min(fitScale, maximumZoomScale)
        }
        if abs(target - zoomScale) > 0.0005 { zoomScale = target }
        center()
        reportScale()
    }

    private func center() {
        let side = max(0, (bounds.width - contentSize.width) / 2), above = max(0, (bounds.height - contentSize.height) / 2)
        let wanted = UIEdgeInsets(top: above, left: side, bottom: above, right: side)
        if contentInset != wanted { contentInset = wanted }
    }

    private func reportScale() {
        let scale = zoomScale
        // Fuera del ciclo de actualización de SwiftUI.
        if model.visibleScale != scale { Task { [model] in model.visibleScale = scale } }
    }

    // MARK: Teclado

    override var canBecomeFirstResponder: Bool { true }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { becomeFirstResponder() }
    }
    override var keyCommands: [UIKeyCommand]? {
        // Con zoom, las flechas desplazan.
        let keys = [UIKeyCommand.inputPageUp, UIKeyCommand.inputPageDown] + (model.zoom == .fit ? [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow] : [])
        return keys.map { key in
            let command = UIKeyCommand(input: key, modifierFlags: [], action: #selector(pressed))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }
    @objc private func pressed(_ command: UIKeyCommand) {
        let left = shown?.isRightToLeft == true ? 1 : -1
        switch command.input {
        case UIKeyCommand.inputPageUp: model.turnPage(-1)
        case UIKeyCommand.inputPageDown: model.turnPage(1)
        case UIKeyCommand.inputLeftArrow: model.turnPage(left)
        default: model.turnPage(-left)
        }
    }

    // MARK: Gestos

    @objc private func swipedLeft() { swipe(toLeft: true) }
    @objc private func swipedRight() { swipe(toLeft: false) }
    /// Con las páginas enteras a la vista, deslizar pasa a las siguientes: hacia el lado al que se pasa la hoja.
    func swipe(toLeft: Bool) {
        guard contentSize.width <= bounds.width + 1 else { return }
        model.turnPage(toLeft != (shown?.isRightToLeft ?? false) ? 1 : -1)
    }
    @objc private func tappedTwice() { model.zoom = model.zoom == .fit ? .scale(min(fitScale * 2.5, maximumZoomScale)) : .fit }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { gesture is UISwipeGestureRecognizer }
}
#endif
