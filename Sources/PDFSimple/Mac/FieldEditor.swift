#if os(macOS)
import AppKit
import PDFEngine

/// Campo para escribir en un formulario, encima de su recuadro.
final class FieldEditor: NSTextField, NSTextFieldDelegate, TextEditorSession {
    enum Ending { case done, cancel, next(Int) }
    private let field: FormField
    private let file: UUID?
    private let page: CGRect
    private let finish: (Ending) -> Void
    var onEnd: (() -> Void)?

    init(_ field: FormField, file: UUID?, in page: CGRect, finish: @escaping (Ending) -> Void) {
        self.field = field
        self.file = file
        self.page = page
        self.finish = finish
        super.init(frame: .zero)
        delegate = self
        stringValue = field.shownText
        isBordered = false
        focusRingType = .none
        backgroundColor = NSColor(srgbRed: 0.96, green: 0.98, blue: 1, alpha: 1)
        textColor = .black
        // La página es blanca también en modo oscuro.
        appearance = NSAppearance(named: .aqua)
        alignment = field.isComb ? .left : [.left, .center, .right][min(max(field.alignment, 0), 2)]
        let size = field.fontSize > 0 ? field.fontSize : field.isMultiline ? 12 : 0.7 * field.height
        font = .systemFont(ofSize: min(max(size, 6), 40))
        usesSingleLineMode = !field.isMultiline
        cell?.wraps = field.isMultiline
        cell?.isScrollable = !field.isMultiline
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        setAccessibilityLabel(field.label.isEmpty ? field.name : field.label)
        fit()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Ocupa el recuadro. Si el campo está de lado, se escribe igualmente en horizontal.
    private func fit() {
        let isSideways = abs(field.bounds.width - field.width) > 1
        let width = min(max(isSideways ? field.width : field.bounds.width, 30), page.width)
        var height = isSideways ? field.height : field.bounds.height
        let wanted = cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0
        height = min(max(height, wanted), page.height)
        // Si crece, lo hace hacia abajo cuando tiene varias líneas.
        let y = field.isMultiline && !isSideways ? field.bounds.minY : field.bounds.midY - height / 2
        frame = CGRect(x: min(max(field.bounds.midX - width / 2, 0), page.width - width), y: min(max(y, 0), page.height - height), width: width, height: height)
    }

    func controlTextDidChange(_ notification: Notification) {
        if let editor = currentEditor() as? NSTextView, !editor.hasMarkedText(), field.maxLength > 0, editor.string.count > field.maxLength {
            editor.string = String(editor.string.prefix(field.maxLength))
            NSSound.beep()
        }
        if field.isMultiline { fit() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if field.isMultiline { textView.insertNewlineIgnoringFieldEditor(nil) } else { finish(.done) }
        case #selector(NSResponder.insertTab(_:)): finish(.next(1))
        case #selector(NSResponder.insertBacktab(_:)): finish(.next(-1))
        case #selector(NSResponder.cancelOperation(_:)): finish(.cancel)
        default: return false
        }
        return true
    }

    func end() -> TextEntry {
        let text = currentEditor()?.string ?? stringValue
        delegate = nil
        removeFromSuperview()
        onEnd?()
        return .fill(field, with: text, file: file)
    }
}
#endif
