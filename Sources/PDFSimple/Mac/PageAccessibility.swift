#if os(macOS)
import AppKit
import PDFEngine

/// Texto o imagen de la página, tal como lo anuncia VoiceOver.
final class ElementAccessibility: NSAccessibilityElement {
    let element: PageElement
    private weak var view: PageView?

    init(_ element: PageElement, in view: PageView) {
        self.element = element
        self.view = view
        super.init()
    }

    override func accessibilityParent() -> Any? { view }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityIdentifier() -> String { element.id }
    override func accessibilityRole() -> NSAccessibility.Role? {
        switch element.kind {
        case .text: .staticText
        case .image: .image
        case .group: .group
        case .annotation: .staticText
        }
    }
    override func accessibilityValue() -> Any? { 
        switch element.kind {
        case .text(let text): text
        case .annotation(let annotation): annotation.text.isEmpty ? nil : annotation.text
        case .image, .group: nil
        }
    }
    override func accessibilityLabel() -> String? {
        switch element.kind {
        case .text: nil
        case .image: "Imagen"
        case .group: "Contenido agrupado"
        case .annotation(let annotation): annotation.name
        }
    }
    override func accessibilityHelp() -> String? {
        if !element.isEditable { return "No se puede editar" }
        if case .annotation = element.kind { return "Pulsa para seleccionarla. Suprimir la quita." }
        return element.kind == .image ? "Pulsa para seleccionarla. Las flechas la mueven." : "Pulsa para seleccionarlo. Intro lo edita y las flechas lo mueven."
    }
    override func isAccessibilitySelected() -> Bool { view?.selected == element }
    override func accessibilityFrame() -> NSRect {
        guard let view, let window = view.window else { return .zero }
        return window.convertToScreen(view.convert(element.bounds, to: nil))
    }
    override func accessibilityPerformPress() -> Bool { view?.selectFromKeyboard(element); return view != nil }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard element.isEditable else { return nil }
        func action(_ name: String, _ run: @escaping @MainActor (PageView, PageElement) -> Void) -> NSAccessibilityCustomAction {
            NSAccessibilityCustomAction(name: name) { [weak view, element] in
                guard let view else { return false }
                MainActor.assumeIsolated {
                    view.selectFromKeyboard(element)
                    run(view, element)
                }
                return true
            }
        }
        switch element.kind {
        case .text: return [action("Editar") { $0.beginEditing($1) }, action("Borrar") { view, _ in view.deleteSelection() }]
        case .image:
            return [action("Reemplazar") { view, _ in view.replaceImage() },
                    action("Ampliar") { $0.resize($1, by: 1.1) }, action("Reducir") { $0.resize($1, by: 0.9) },
                    action("Borrar") { view, _ in view.deleteSelection() }]
        case .annotation(let annotation):
            let remove = action("Quitar") { view, _ in view.deleteSelection() }
            return annotation.type == .other ? [remove] : [action(annotation.type == .note ? "Editar" : "Comentar") { view, _ in view.editNote() }, remove]
        case .group: return nil
        }
    }
}

/// Campo de formulario, tal como lo anuncia VoiceOver.
final class FieldAccessibility: NSAccessibilityElement {
    private let field: FormField
    private weak var view: PageView?

    init(_ field: FormField, in view: PageView) {
        self.field = field
        self.view = view
        super.init()
    }

    override func accessibilityParent() -> Any? { view }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityIdentifier() -> String { field.id }
    override func accessibilityRole() -> NSAccessibility.Role? {
        switch field.kind {
        case .text: field.isMultiline ? .textArea : .textField
        case .check: .checkBox
        case .radio: .radioButton
        case .choice, .list: .popUpButton
        }
    }
    override func accessibilityLabel() -> String? { field.label.isEmpty ? field.name : field.label }
    override func accessibilityValue() -> Any? {
        switch field.kind {
        case .check, .radio: field.isOn ? 1 : 0
        case .text, .choice, .list: field.shownText
        }
    }
    override func accessibilityHelp() -> String? {
        field.isReadOnly ? "Solo lectura" : field.isRequired ? "Obligatorio" : nil
    }
    override func isAccessibilityEnabled() -> Bool { !field.isReadOnly }
    override func accessibilityFrame() -> NSRect {
        guard let view, let window = view.window else { return .zero }
        return window.convertToScreen(view.convert(field.bounds, to: nil))
    }
    override func accessibilityPerformPress() -> Bool {
        guard let view, !field.isReadOnly else { return false }
        // El menú de opciones espera a que el usuario elija: no puede retener a VoiceOver.
        Task { @MainActor [field] in view.press(field) }
        return true
    }
}
#endif
