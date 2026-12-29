#if os(iOS)
import PDFEngine
import UIKit

/// Texto o imagen de la página, tal como lo anuncia VoiceOver.
final class ElementAccessibility: UIAccessibilityElement {
    let element: PageElement
    private weak var view: PageView?

    init(_ element: PageElement, in view: PageView) {
        self.element = element
        self.view = view
        super.init(accessibilityContainer: view)
        accessibilityFrameInContainerSpace = element.bounds
        accessibilityIdentifier = element.id
        switch element.kind {
        case .text(let text): accessibilityLabel = text
        case .image: accessibilityLabel = L("Imagen")
        case .group: accessibilityLabel = L("Contenido agrupado")
        case .annotation(let annotation):
            accessibilityLabel = annotation.name
            accessibilityValue = annotation.text.isEmpty ? nil : annotation.text
        }
        accessibilityHint = element.kind == .group ? L("Toca dos veces para recorrer sus partes.") : element.isEditable ? L("Toca dos veces para seleccionar. En Acciones está lo que se puede hacer.") : L("No se puede editar")
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get {
            var traits: UIAccessibilityTraits = element.kind == .image ? .image : .staticText
            if view?.selected == element { traits.insert(.selected) }
            return traits
        }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        guard let view else { return false }
        if element.kind == .group { view.openGroup(element) } else { view.selectFromAccessibility(element) }
        return true
    }
    override func accessibilityPerformEscape() -> Bool { view?.accessibilityPerformEscape() ?? false }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard element.isEditable || element.kind == .group else { return nil }
            func action(_ name: String, _ run: @escaping @MainActor (PageView, PageElement) -> Void) -> UIAccessibilityCustomAction {
                UIAccessibilityCustomAction(name: name) { [weak view, element] _ in
                    guard let view else { return false }
                    view.selectFromAccessibility(element)
                    run(view, element)
                    return true
                }
            }
            let remove = action(L("Borrar")) { view, _ in view.deleteSelection() }
            let copy = element.isMovable ? [action(L("Duplicar")) { view, _ in view.duplicateSelection() }] : []
            let moves = [(L("Mover a la izquierda"), -10.0, 0.0), (L("Mover a la derecha"), 10, 0), (L("Subir"), 0, -10), (L("Bajar"), 0, 10)].map { name, dx, dy in
                action(name) { $0.nudge($1, dx, dy) }
            }
            switch element.kind {
            case .text: return [action(L("Editar")) { $0.beginEditing($1) }, remove] + copy + moves
            case .image:
                return [action(L("Reemplazar")) { view, _ in view.replaceImage() },
                        action(L("Ampliar")) { $0.resize($1, by: 1.1) }, action(L("Reducir")) { $0.resize($1, by: 0.9) }, remove] + copy + moves
            case .annotation(let annotation):
                if annotation.isResizable { return [action(L("Ampliar")) { $0.resize($1, by: 1.1) }, action(L("Reducir")) { $0.resize($1, by: 0.9) }, remove] + copy + moves }
                return (annotation.hasComment ? [action(annotation.type == .note ? L("Editar") : L("Comentar")) { view, _ in view.editNote() }] : []) + [remove] + copy + (annotation.isMovable ? moves : [])
            case .group: return [action(L("Desagrupar")) { view, _ in view.ungroupSelection() }]
            }
        }
        set {}
    }
}

/// Campo de formulario, tal como lo anuncia VoiceOver.
final class FieldAccessibility: UIAccessibilityElement {
    private let field: FormField
    private weak var view: PageView?

    init(_ field: FormField, in view: PageView) {
        self.field = field
        self.view = view
        super.init(accessibilityContainer: view)
        accessibilityFrameInContainerSpace = field.bounds
        accessibilityIdentifier = field.id
        accessibilityLabel = field.label.isEmpty ? field.name : field.label
        accessibilityValue = switch field.kind {
        case .check, .radio: field.isOn ? L("Marcado") : L("Sin marcar")
        case .text, .choice, .list: field.shownText
        }
        accessibilityTraits = field.isReadOnly ? [.button, .notEnabled] : .button
        accessibilityHint = field.isReadOnly ? L("Solo lectura") : field.isRequired ? L("Obligatorio") : nil
    }

    override func accessibilityActivate() -> Bool {
        guard let view, !field.isReadOnly else { return false }
        view.press(field)
        return true
    }
}
#endif
