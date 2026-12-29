#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Lo que cambia entre el Mac y el iPhone o el iPad para las vistas y el modelo que comparten.
@MainActor enum Platform {
    static let device = "este Mac"
    static let drawingHint = "Dibuja aquí con el ratón o el trackpad"
    static let recognizeHint = "Para buscar en él, usa Página › Reconocer texto."

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func selectAll() { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
    static var isShiftPressed: Bool { NSApp.currentEvent?.modifierFlags.contains(.shift) == true }

    /// Foto o escaneado de la firma; nil si no se elige ninguna.
    static func chooseSignaturePhoto() async -> Data? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic]
        panel.message = "Elige una foto o un escaneado de tu firma sobre papel blanco."
        panel.prompt = "Usar"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        // Un archivo ilegible llega vacío, para que la hoja lo explique.
        return (try? Data(contentsOf: url)) ?? Data()
    }
}

extension View {
    /// Márgenes y ancho de una hoja.
    func sheetBody(width: CGFloat) -> some View { padding(20).frame(width: width) }
    func pickerWidth(_ width: CGFloat) -> some View { frame(width: width) }
    func onEscape(_ run: @escaping () -> Void) -> some View { onExitCommand(perform: run) }
}

/// Unas pocas opciones, todas a la vista.
struct OptionPicker<Value: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Value
    @ViewBuilder let options: Options

    var body: some View { Picker(title, selection: $selection) { options }.pickerStyle(.radioGroup) }
}
#endif
