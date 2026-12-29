#if os(macOS)
import AppKit
import SwiftUI

/// Pregunta por los cambios sin guardar al pulsar el botón de cerrar la ventana.
/// No sustituye el delegado de la ventana: SwiftUI lo necesita para abrir archivos.
struct WindowGuard: NSViewRepresentable {
    let model: EditorModel

    func makeNSView(context: Context) -> GuardView { GuardView(model: model) }
    func updateNSView(_ view: GuardView, context: Context) { view.window?.isDocumentEdited = model.hasUnsavedChanges }

    final class GuardView: NSView {
        private let model: EditorModel
        init(model: EditorModel) {
            self.model = model
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let button = window?.standardWindowButton(.closeButton) else { return }
            button.target = self
            button.action = #selector(closeWindow)
        }

        @objc private func closeWindow() {
            guard let window else { return }
            model.confirmAndClose(window)
        }
    }
}

extension EditorModel {
    func confirmAndClose(_ window: NSWindow) {
        guard hasUnsavedChanges || isEditingText else { return window.close() }
        Task {
            guard await confirmDiscardingChanges() else { return }
            close()
            window.close()
        }
    }
}
#endif
