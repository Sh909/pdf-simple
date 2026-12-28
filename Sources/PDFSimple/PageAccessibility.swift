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
        }
    }
    override func accessibilityValue() -> Any? { if case .text(let text) = element.kind { text } else { nil } }
    override func accessibilityLabel() -> String? {
        switch element.kind {
        case .text: nil
        case .image: "Imagen"
        case .group: "Contenido agrupado"
        }
    }
    override func accessibilityHelp() -> String? {
        if !element.isEditable { return "No se puede editar" }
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
        case .group: return nil
        }
    }
}
