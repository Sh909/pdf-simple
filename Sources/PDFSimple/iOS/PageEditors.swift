#if os(iOS)
import PDFEngine
import UIKit

/// Campo abierto sobre la página. Vive fuera del zoom, para que las letras se vean nítidas.
@MainActor protocol PageEditor: UIView, TextEditorSession {
    /// Tamaño de letra en puntos de la página.
    var pageFontSize: CGFloat { get }
    /// Dónde está, en puntos de la página.
    var pageBox: CGRect { get }
    var onEnd: (() -> Void)? { get set }
    func place(in scroll: PageScrollView)
    @discardableResult func start() -> Bool
}

private extension UIToolbar {
    /// Barra sobre el teclado. `step` pasa al campo anterior o al siguiente.
    static func editing(cancel: @escaping () -> Void, done: @escaping () -> Void, step: ((Int) -> Void)? = nil) -> UIToolbar {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        var items: [UIBarButtonItem] = []
        if let step {
            items.append(UIBarButtonItem(title: L("Campo anterior"), image: UIImage(systemName: "chevron.up"), primaryAction: UIAction(title: L("Campo anterior"), image: UIImage(systemName: "chevron.up")) { _ in step(-1) }))
            items.append(UIBarButtonItem(title: L("Campo siguiente"), image: UIImage(systemName: "chevron.down"), primaryAction: UIAction(title: L("Campo siguiente"), image: UIImage(systemName: "chevron.down")) { _ in step(1) }))
        }
        items.append(UIBarButtonItem(primaryAction: UIAction(title: L("Cancelar")) { _ in cancel() }))
        items.append(.flexibleSpace())
        items.append(UIBarButtonItem(primaryAction: UIAction(title: L("Listo")) { _ in done() }))
        bar.items = items
        bar.sizeToFit()
        return bar
    }
}

/// Campo para escribir en la página: cambia una línea o añade una nueva.
final class LineEditor: UITextField, UITextFieldDelegate, PageEditor {
    private enum Purpose {
        case line(EditorModel.Selection)
        /// Texto nuevo; `baseline` es el principio de la base de la línea.
        case new(baseline: CGPoint, page: Int)
    }
    private let purpose: Purpose
    private var style = NewText.Style()
    private var pageFont = UIFont.systemFont(ofSize: 12)
    private let finish: (_ cancel: Bool) -> Void
    private weak var scroll: PageScrollView?
    var onEnd: (() -> Void)?

    var pageFontSize: CGFloat { pageFont.pointSize }
    var pageBox: CGRect {
        switch purpose {
        case .line(let selection): selection.element.bounds
        case .new(let baseline, _): CGRect(x: baseline.x, y: baseline.y - pageFont.ascender, width: 60, height: pageFont.lineHeight)
        }
    }

    convenience init(selection: EditorModel.Selection, finish: @escaping (_ cancel: Bool) -> Void) {
        self.init(.line(selection), finish: finish)
        if case .text(let text) = selection.element.kind { self.text = text }
        let size = min(max(selection.element.fontSize, 6), 200)
        let base = UIFont(name: selection.element.fontName, size: size) ?? .systemFont(ofSize: size)
        // Si la fuente no está instalada, se ajusta el tamaño para que la línea ocupe lo mismo.
        let width = ((text ?? "") as NSString).size(withAttributes: [.font: base]).width, box = selection.element.bounds
        let length = WritingLine(selection.element.outline)?.length ?? (box.width > box.height ? box.width : 0)
        let ratio = width > 0 && length > 0 ? min(max(length / width, 0.75), 1.25) : 1
        pageFont = base.withSize(size * ratio)
        accessibilityLabel = L("Editar texto")
    }

    /// Texto nuevo: el toque queda a media altura de las letras.
    convenience init(at point: CGPoint, page: Int, style: NewText.Style, finish: @escaping (_ cancel: Bool) -> Void) {
        self.init(.new(baseline: CGPoint(x: point.x, y: point.y + style.size * 0.35), page: page), finish: finish)
        accessibilityLabel = L("Texto nuevo")
        apply(style)
    }

    private init(_ purpose: Purpose, finish: @escaping (_ cancel: Bool) -> Void) {
        self.purpose = purpose
        self.finish = finish
        super.init(frame: .zero)
        delegate = self
        // La página es blanca también en modo oscuro.
        overrideUserInterfaceStyle = .light
        backgroundColor = .white
        textColor = .black
        returnKeyType = .done
        // Nada de cambios que el usuario no ha escrito.
        autocorrectionType = .no
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        if case .line = purpose { autocapitalizationType = .none }
        layer.borderWidth = 1
        layer.borderColor = UIColor.tintColor.resolvedColor(with: traitCollection).cgColor
        inputAccessoryView = UIToolbar.editing(cancel: { finish(true) }, done: { finish(false) })
        addAction(UIAction { [weak self] _ in self?.fit() }, for: .editingChanged)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Cambia la letra de un texto nuevo, también mientras se escribe.
    func apply(_ style: NewText.Style) {
        guard case .new = purpose, style != self.style || pageFont.fontName != style.fontName else { return }
        self.style = style
        pageFont = UIFont(name: style.fontName, size: style.size) ?? .systemFont(ofSize: style.size)
        let rgb = style.color.rgb
        textColor = UIColor(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        fit()
    }

    func place(in scroll: PageScrollView) {
        self.scroll = scroll
        fit()
    }
    func start() -> Bool { becomeFirstResponder() }

    override func textRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 3, dy: 0) }
    override func editingRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 3, dy: 0) }

    /// Crece con el texto, sin pasar de lo que se ve.
    private func fit() {
        guard let scroll else { return }
        let zoom = scroll.zoomScale, font = pageFont.withSize(pageFont.pointSize * zoom)
        if self.font != font { self.font = font }
        let text = ((text ?? "") as NSString).size(withAttributes: [.font: font]), most = scroll.bounds.width - 16
        let box = scroll.pageView.convert(pageBox, to: scroll)
        switch purpose {
        case .new:
            frame = CGRect(x: box.minX - 3, y: box.minY, width: min(max(text.width + 24, 80), most), height: max(font.lineHeight, 20))
        case .line(let selection):
            if let line = WritingLine(selection.element.outline, map: { scroll.pageView.convert($0, to: scroll) }) {
                // Lo más largo que cabe en la pantalla con esa inclinación.
                let seen = scroll.bounds.inset(by: scroll.adjustedContentInset)
                let longest = min(most / max(cos(line.angle), 0.001), max(seen.height - 16, 80) / max(abs(sin(line.angle)), 0.001))
                let size = CGSize(width: min(max(text.width + 24, line.length + 6, 80), longest), height: max(font.lineHeight, line.height + 2))
                transform = .identity
                bounds = CGRect(origin: .zero, size: size)
                center = line.center(width: size.width, before: 3)
                transform = CGAffineTransform(rotationAngle: line.angle)
                return
            }
            // Una columna se escribe en horizontal, a la altura de su primera letra.
            let isVertical = selection.element.isVertical, height = isVertical ? font.lineHeight + 4 : max(font.lineHeight, box.height + 4)
            frame = CGRect(x: box.minX - 3, y: isVertical ? box.minY - 2 : box.midY - height / 2, width: min(max(text.width + 24, box.width + 6, 80), most), height: height)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool { finish(false); return false }

    override var keyCommands: [UIKeyCommand]? { [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))] }
    @objc private func escape() { finish(true) }

    func end() -> TextEntry {
        // Confirma lo que el teclado tenga a medias, como un acento.
        unmarkText()
        let text = text ?? ""
        delegate = nil
        resignFirstResponder()
        removeFromSuperview()
        onEnd?()
        return switch purpose {
        case .line(let selection): .replace(selection, with: text)
        case .new(let baseline, let page): .add(NewText(text: text, style: style, origin: baseline), page: page)
        }
    }
}

/// Campo para escribir en un formulario, encima de su recuadro.
final class FieldEditor: UIView, UITextFieldDelegate, UITextViewDelegate, PageEditor {
    enum Ending { case done, cancel, next(Int) }
    private let field: FormField
    private let file: UUID?
    private let finish: (Ending) -> Void
    private var line: UITextField?
    private var area: UITextView?
    private weak var scroll: PageScrollView?
    var onEnd: (() -> Void)?

    let pageFontSize: CGFloat
    var pageBox: CGRect { field.bounds }

    init(_ field: FormField, file: UUID?, finish: @escaping (Ending) -> Void) {
        self.field = field
        self.file = file
        self.finish = finish
        pageFontSize = min(max(field.fontSize > 0 ? field.fontSize : field.isMultiline ? 12 : 0.7 * field.height, 6), 40)
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .light
        backgroundColor = UIColor(red: 0.96, green: 0.98, blue: 1, alpha: 1)
        layer.borderWidth = 1
        layer.borderColor = UIColor.tintColor.resolvedColor(with: traitCollection).cgColor
        clipsToBounds = true
        let bar = UIToolbar.editing(cancel: { finish(.cancel) }, done: { finish(.done) }, step: { finish(.next($0)) })
        let alignment: NSTextAlignment = field.isComb ? .left : [.left, .center, .right][min(max(field.alignment, 0), 2)]
        let label = field.label.isEmpty ? field.name : field.label
        if field.isMultiline {
            let area = UITextView()
            (area.text, area.textColor, area.backgroundColor, area.textAlignment) = (field.shownText, .black, .clear, alignment)
            area.textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
            (area.delegate, area.inputAccessoryView, area.accessibilityLabel) = (self, bar, label)
            addSubview(area)
            self.area = area
        } else {
            let line = UITextField()
            (line.text, line.textColor, line.textAlignment, line.returnKeyType) = (field.shownText, .black, alignment, .done)
            (line.delegate, line.inputAccessoryView, line.accessibilityLabel) = (self, bar, label)
            (line.autocorrectionType, line.smartQuotesType, line.smartDashesType) = (.no, .no, .no)
            line.addAction(UIAction { [weak self] _ in self?.limit() }, for: .editingChanged)
            addSubview(line)
            self.line = line
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func start() -> Bool { (line ?? area)?.becomeFirstResponder() ?? false }

    /// Ocupa el recuadro. Si el campo está de lado, se escribe igualmente en horizontal.
    func place(in scroll: PageScrollView) {
        self.scroll = scroll
        let zoom = scroll.zoomScale, font = UIFont.systemFont(ofSize: pageFontSize * zoom), box = scroll.pageView.convert(field.bounds, to: scroll)
        line?.font = font
        area?.font = font
        let isSideways = abs(field.bounds.width - field.width) > 1
        let width = min(max((isSideways ? field.width : field.bounds.width) * zoom, 44), scroll.bounds.width - 16)
        let height = max((isSideways ? field.height : field.bounds.height) * zoom, font.lineHeight + 4)
        let page = scroll.pageView.frame
        // Lo que crece no se sale de la página.
        // Con el principio del recuadro a la vista: ahí quedará lo escrito.
        frame = CGRect(x: min(max(isSideways ? box.midX - width / 2 : box.minX, page.minX), max(page.minX, page.maxX - width)),
                       y: field.isMultiline && !isSideways ? box.minY : box.midY - height / 2, width: width, height: height)
        line?.frame = bounds.insetBy(dx: 3, dy: 0)
        area?.frame = bounds
    }

    private var isComposing: Bool { line?.markedTextRange != nil || area?.markedTextRange != nil }

    private func limit() {
        guard field.maxLength > 0, !isComposing else { return }
        if let text = line?.text, text.count > field.maxLength { line?.text = String(text.prefix(field.maxLength)) }
        if let text = area?.text, text.count > field.maxLength { area?.text = String(text.prefix(field.maxLength)) }
    }

    func textViewDidChange(_ textView: UITextView) { limit() }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool { finish(.done); return false }

    override var keyCommands: [UIKeyCommand]? {
        let commands = [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape)),
                        UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(next as () -> Void)),
                        UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(previous))]
        for command in commands { command.wantsPriorityOverSystemBehavior = true }
        return commands
    }
    @objc private func escape() { finish(.cancel) }
    @objc private func next() { finish(.next(1)) }
    @objc private func previous() { finish(.next(-1)) }

    func end() -> TextEntry {
        line?.unmarkText()
        area?.unmarkText()
        limit()
        let text = line?.text ?? area?.text ?? ""
        line?.delegate = nil
        area?.delegate = nil
        endEditing(true)
        removeFromSuperview()
        onEnd?()
        return .fill(field, with: text, file: file)
    }
}
#endif
