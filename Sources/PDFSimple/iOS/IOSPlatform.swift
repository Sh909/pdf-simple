#if os(iOS)
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lo que cambia entre el Mac y el iPhone o el iPad para las vistas y el modelo que comparten.
@MainActor enum Platform {
    private static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    static var device: String { isPad ? "este iPad" : "este iPhone" }
    static var drawingHint: String { isPad ? "Dibuja aquí con el dedo o el Apple Pencil" : "Dibuja aquí con el dedo" }
    static let recognizeHint = "Para buscar en él, usa Reconocer texto, en el menú Página."

    static func copy(_ text: String) { UIPasteboard.general.string = text }
    static func selectAll() { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }
    static let isShiftPressed = false

    /// Foto o escaneado de la firma; nil si no se elige ninguna.
    static func chooseSignaturePhoto() async -> Data? { await Chooser.photo() }
}

extension View {
    /// Márgenes de una hoja. Se puede desplazar: con el teclado abierto o letra grande no siempre cabe.
    func sheetBody(width: CGFloat) -> some View {
        ScrollView { padding(20).frame(maxWidth: 560) }
            .scrollBounceBehavior(.basedOnSize)
            .presentationDetents([.medium, .large])
    }
    /// En un iPhone el sitio es justo: cada menú ocupa lo que necesita.
    func pickerWidth(_ width: CGFloat) -> some View { fixedSize() }
    func onEscape(_ run: @escaping () -> Void) -> some View { self }
}

/// Unas pocas opciones en un menú, con su título encima.
struct OptionPicker<Value: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Value
    @ViewBuilder let options: Options

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.bold()).accessibilityHidden(true)
            Picker(title, selection: $selection) { options }.pickerStyle(.menu).labelsHidden().padding(.leading, -12)
        }
    }
}
#endif
