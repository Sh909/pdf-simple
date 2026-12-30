#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Lo que cambia entre el Mac y el iPhone o el iPad para las vistas y el modelo que comparten.
@MainActor enum Platform {
    static var privacy: String { L("Todo se hace en tu Mac. El PDF original nunca se modifica.") }
    static var keepSignature: String { L("Guardarla en este Mac para la próxima vez") }
    static var drawingHint: String { L("Dibuja aquí con el ratón o el trackpad") }
    static var groupNotice: String { L("Este contenido está agrupado dentro del PDF. Desagrúpalo para poder editarlo.") + " " + L("Para cambiar solo una parte, vuelve a hacer clic en ella.") }
    static var recognizeHint: String { L("Para buscar en él, usa Página › Reconocer texto.") }

    static let buttonSpacing: CGFloat = 8

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func selectAll() { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
    static var isShiftPressed: Bool { NSApp.currentEvent?.modifierFlags.contains(.shift) == true }

    static func open(_ url: URL) { NSWorkspace.shared.open(url) }
    /// Mano sobre un enlace.
    static func showsHand(_ isOver: Bool) { (isOver ? NSCursor.pointingHand : .arrow).set() }

    /// Foto o escaneado de la firma; nil si no se elige ninguna.
    static func chooseSignaturePhoto() async -> Data? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic]
        panel.message = L("Elige una foto o un escaneado de tu firma sobre papel blanco.")
        panel.prompt = L("Usar")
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

/// Cancelar y aceptar, al pie de una hoja.
struct SheetActions<Action: View>: View {
    var hint: String?
    @ViewBuilder let action: Action
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack {
            if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Button(L("Cancelar"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            action
        }
    }
}

/// Unas pocas opciones, todas a la vista.
struct OptionPicker<Value: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Value
    @ViewBuilder let options: Options

    var body: some View { Picker(title, selection: $selection) { options }.pickerStyle(.radioGroup) }
}
#endif
