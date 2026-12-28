import AppKit
import PDFEngine

/// Campo para escribir encima de una línea de la página.
final class LineEditor: NSTextField, NSTextFieldDelegate, TextEditorSession {
    private let selection: EditorModel.Selection
    private let page: CGRect
    private let finish: (_ cancel: Bool) -> Void
    var onEnd: (() -> Void)?

    init(selection: EditorModel.Selection, in page: CGRect, finish: @escaping (_ cancel: Bool) -> Void) {
        self.selection = selection
        self.page = page
        self.finish = finish
        super.init(frame: .zero)
        if case .text(let text) = selection.element.kind { stringValue = text }
        let size = min(max(selection.element.fontSize, 6), 200)
        let base = NSFont(name: selection.element.fontName, size: size) ?? .systemFont(ofSize: size)
        // Si la fuente no está en el Mac, se ajusta el tamaño para que la línea ocupe lo mismo.
        let width = (stringValue as NSString).size(withAttributes: [.font: base]).width, box = selection.element.bounds
        let ratio = width > 0 && box.width > box.height ? min(max(box.width / width, 0.75), 1.25) : 1
        font = NSFont(descriptor: base.fontDescriptor, size: size * ratio) ?? base
        delegate = self
        isBordered = false
        focusRingType = .none
        drawsBackground = true
        backgroundColor = .white
        textColor = .black
        // La página es blanca también en modo oscuro.
        appearance = NSAppearance(named: .aqua)
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        setAccessibilityLabel("Editar texto")
        fit()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func placeCursor(at point: NSPoint?) {
        guard let text = currentEditor() as? NSTextView else { return }
        let index = point.map { text.characterIndexForInsertion(at: text.convert($0, from: nil)) } ?? (text.string as NSString).length
        text.setSelectedRange(NSRange(location: index, length: 0))
    }

    /// Crece con el texto hasta el borde de la página.
    private func fit() {
        let box = selection.element.bounds, wanted = cell?.cellSize ?? box.size
        let width = min(max(box.width + 12, wanted.width + 12, 60), page.width), height = max(wanted.height, box.height + 4)
        frame = CGRect(x: max(0, min(box.minX - 3, page.width - width)), y: box.midY - height / 2, width: width, height: height)
    }

    func controlTextDidChange(_ notification: Notification) { fit() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): finish(false)
        case #selector(NSResponder.cancelOperation(_:)): finish(true)
        default: return false
        }
        return true
    }

    func end() -> (EditorModel.Selection, String) {
        let text = currentEditor()?.string ?? stringValue
        delegate = nil
        removeFromSuperview()
        onEnd?()
        return (selection, text)
    }
}
