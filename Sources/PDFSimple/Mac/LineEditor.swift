#if os(macOS)
import AppKit
import PDFEngine

/// Campo para escribir en la página: cambia una línea o añade una nueva.
final class LineEditor: NSTextField, NSTextFieldDelegate, TextEditorSession {
    private enum Purpose {
        case line(EditorModel.Selection)
        /// Texto nuevo; `baseline` es el principio de la base de la línea.
        case new(baseline: CGPoint, page: Int)
    }
    private let purpose: Purpose
    private var style = NewText.Style()
    private let page: CGRect
    /// La línea que se cambia, si está inclinada.
    private var slanted: WritingLine?
    private let finish: (_ cancel: Bool) -> Void
    var onEnd: (() -> Void)?

    convenience init(selection: EditorModel.Selection, in page: CGRect, finish: @escaping (_ cancel: Bool) -> Void) {
        self.init(.line(selection), in: page, finish: finish)
        if case .text(let text) = selection.element.kind { stringValue = text }
        let size = min(max(selection.element.fontSize, 6), 200)
        let base = NSFont(name: selection.element.fontName, size: size) ?? .systemFont(ofSize: size)
        // Si la fuente no está en el Mac, se ajusta el tamaño para que la línea ocupe lo mismo.
        let width = (stringValue as NSString).size(withAttributes: [.font: base]).width, box = selection.element.bounds
        slanted = WritingLine(selection.element.outline)
        let length = slanted?.length ?? (box.width > box.height ? box.width : 0)
        let ratio = width > 0 && length > 0 ? min(max(length / width, 0.75), 1.25) : 1
        font = NSFont(descriptor: base.fontDescriptor, size: size * ratio) ?? base
        setAccessibilityLabel(L("Editar texto"))
        fit()
    }

    /// Texto nuevo: el clic queda a media altura de las letras.
    convenience init(at point: CGPoint, page index: Int, style: NewText.Style, in page: CGRect, finish: @escaping (_ cancel: Bool) -> Void) {
        self.init(.new(baseline: CGPoint(x: point.x, y: point.y + style.size * 0.35), page: index), in: page, finish: finish)
        setAccessibilityLabel(L("Texto nuevo"))
        apply(style)
    }

    private init(_ purpose: Purpose, in page: CGRect, finish: @escaping (_ cancel: Bool) -> Void) {
        self.purpose = purpose
        self.page = page
        self.finish = finish
        super.init(frame: .zero)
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
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Cambia la letra de un texto nuevo, también mientras se escribe.
    func apply(_ style: NewText.Style) {
        guard case .new = purpose, style != self.style || font?.fontName != style.fontName else { return }
        self.style = style
        let font = NSFont(name: style.fontName, size: style.size) ?? .systemFont(ofSize: style.size), rgb = style.color.rgb
        let color = NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        self.font = font
        textColor = color
        if let editor = currentEditor() as? NSTextView {
            editor.font = font
            editor.textColor = color
            editor.typingAttributes = [.font: font, .foregroundColor: color]
        }
        fit()
    }

    /// Al activar un campo ya girado, AppKit crea dentro una zona mucho más alta, que tapa las líneas vecinas: se gira después.
    override func becomeFirstResponder() -> Bool {
        if slanted != nil { frameCenterRotation = 0 }
        defer { if slanted != nil { fit() } }
        return super.becomeFirstResponder()
    }

    func placeCursor(at point: NSPoint?) {
        guard let text = currentEditor() as? NSTextView else { return }
        let index = point.map { text.characterIndexForInsertion(at: text.convert($0, from: nil)) } ?? (text.string as NSString).length
        text.setSelectedRange(NSRange(location: index, length: 0))
    }

    /// Crece con el texto hasta el borde de la página.
    private func fit() {
        // Mientras se escribe, la medida del campo va con retraso: el ancho sale del texto.
        let text = (currentEditor()?.string ?? stringValue) as NSString
        var wanted = cell?.cellSize ?? .zero
        if let font { wanted.width = max(wanted.width, text.size(withAttributes: [.font: font]).width + 4) }
        defer {
            // Si ya cabe entero, se ve desde el principio.
            if wanted.width <= bounds.width { (currentEditor()?.superview as? NSClipView)?.scroll(to: .zero) }
        }
        if case .new(let baseline, _) = purpose {
            let width = min(max(wanted.width + 12, 60), page.width)
            // El texto empieza 2 puntos dentro del campo.
            frame = CGRect(x: max(0, min(baseline.x - 2, page.width - width)), y: baseline.y - (font?.ascender ?? 0), width: width, height: wanted.height)
            frame.origin.y = baseline.y - firstBaselineOffsetFromTop
            return
        }
        guard case .line(let selection) = purpose else { return }
        if let slanted {
            let most = max(slanted.room(in: page), slanted.length + 6)
            let size = CGSize(width: min(max(slanted.length + 12, wanted.width + 12, 60), most), height: max(wanted.height, slanted.height + 2))
            let center = slanted.center(width: size.width, before: 3)
            frameCenterRotation = 0
            frame = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
            frameCenterRotation = slanted.angle * 180 / .pi
            return
        }
        // Una columna se escribe en horizontal, a la altura de su primera letra.
        let box = selection.element.bounds
        let width = min(max(box.width + 12, wanted.width + 12, 60), page.width), height = selection.element.isVertical ? wanted.height : max(wanted.height, box.height + 4)
        frame = CGRect(x: max(0, min(box.minX - 3, page.width - width)), y: selection.element.isVertical ? box.minY - 2 : box.midY - height / 2, width: width, height: height)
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

    func end() -> TextEntry {
        let text = currentEditor()?.string ?? stringValue
        delegate = nil
        removeFromSuperview()
        onEnd?()
        return switch purpose {
        case .line(let selection): .replace(selection, with: text)
        case .new(let baseline, let page): .add(NewText(text: text, style: style, origin: baseline), page: page)
        }
    }
}
#endif
