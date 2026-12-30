#if os(macOS)
import AppKit
import PDFEngine

// AppKit llama a la accesibilidad en el hilo principal, pero no lo declara: por eso `MainActor.assumeIsolated`.

extension PageView {
    /// Sitio de la pantalla en el que está una zona de la página.
    fileprivate func onScreen(_ box: CGRect) -> NSRect { window?.convertToScreen(convert(box, to: nil)) ?? .zero }
}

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
        case .image: L("Imagen")
        case .group: L("Contenido agrupado")
        case .annotation(let annotation): annotation.name
        }
    }
    override func accessibilityHelp() -> String? {
        if element.kind == .group { return L("Pulsa para recorrer sus partes.") }
        if !element.isEditable { return L("No se puede editar") }
        if case .annotation = element.kind { return element.isMovable ? L("Pulsa para seleccionarla. Las flechas la mueven y Suprimir la quita.") : L("Pulsa para seleccionarla. Suprimir la quita.") }
        return element.kind == .image ? L("Pulsa para seleccionarla. Las flechas la mueven.") : L("Pulsa para seleccionarlo. Intro lo edita y las flechas lo mueven.")
    }
    override func isAccessibilitySelected() -> Bool { MainActor.assumeIsolated { [view, element] in view?.selected == element } }
    override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated { [view, element] in view?.onScreen(element.bounds) ?? .zero }
    }
    override func accessibilityPerformPress() -> Bool {
        guard let view else { return false }
        MainActor.assumeIsolated { [element] in
            if element.kind == .group { view.openGroup(element) } else { view.selectFromKeyboard(element) }
        }
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard element.isEditable || element.kind == .group else { return nil }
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
        case .text: return [action(L("Editar")) { $0.beginEditing($1) }, action(L("Duplicar")) { view, _ in view.duplicateSelection() }, action(L("Borrar")) { view, _ in view.deleteSelection() }]
        case .image:
            return [action(L("Reemplazar")) { view, _ in view.replaceImage() },
                    action(L("Ampliar")) { $0.resize($1, by: 1.1) }, action(L("Reducir")) { $0.resize($1, by: 0.9) }, action(L("Duplicar")) { view, _ in view.duplicateSelection() },
                    action(L("Borrar")) { view, _ in view.deleteSelection() }]
        case .annotation(let annotation):
            let remove = action(L("Quitar")) { view, _ in view.deleteSelection() }
            let copy = annotation.isMovable ? [action(L("Duplicar")) { view, _ in view.duplicateSelection() }] : []
            if annotation.isResizable { return [action(L("Ampliar")) { $0.resize($1, by: 1.1) }, action(L("Reducir")) { $0.resize($1, by: 0.9) }] + copy + [remove] }
                return (annotation.hasComment ? [action(annotation.type == .note ? L("Editar") : L("Comentar")) { view, _ in view.editNote() }] : []) + copy + [remove]
        case .group: return [action(L("Desagrupar")) { view, _ in view.ungroupSelection() }]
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
        field.isReadOnly ? L("Solo lectura") : field.isRequired ? L("Obligatorio") : nil
    }
    override func isAccessibilityEnabled() -> Bool { !field.isReadOnly }
    override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated { [view, field] in view?.onScreen(field.bounds) ?? .zero }
    }
    override func accessibilityPerformPress() -> Bool {
        guard let view, !field.isReadOnly else { return false }
        // El menú de opciones espera a que el usuario elija: no puede retener a VoiceOver.
        Task { @MainActor [field] in view.press(field) }
        return true
    }
}
#endif
