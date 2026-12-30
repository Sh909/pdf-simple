#if os(iOS)
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lo que cambia entre el Mac y el iPhone o el iPad para las vistas y el modelo que comparten.
@MainActor enum Platform {
    private static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    static var privacy: String {
        isPad ? L("Todo se hace en tu iPad. El PDF original nunca se modifica.") : L("Todo se hace en tu iPhone. El PDF original nunca se modifica.")
    }
    static var keepSignature: String { isPad ? L("Guardarla en este iPad para la próxima vez") : L("Guardarla en este iPhone para la próxima vez") }
    static var drawingHint: String { isPad ? L("Dibuja aquí con el dedo o el Apple Pencil") : L("Dibuja aquí con el dedo") }
    static var groupNotice: String { L("Este contenido está agrupado dentro del PDF. Desagrúpalo para poder editarlo.") + " " + L("Para cambiar solo una parte, tócala otra vez.") }
    static var recognizeHint: String { L("Para buscar en él, usa Reconocer texto, en el menú Página.") }

    static let buttonSpacing: CGFloat = 20

    static func copy(_ text: String) { UIPasteboard.general.string = text }
    static func selectAll() { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }
    static let isShiftPressed = false

    static func open(_ url: URL) { UIApplication.shared.open(url) }
    static func showsHand(_ isOver: Bool) {}

    /// Foto o escaneado de la firma; nil si no se elige ninguna.
    static func chooseSignaturePhoto() async -> Data? { await Chooser.photo() }
}

extension View {
    /// Márgenes de una hoja. Se puede desplazar: con el teclado abierto o letra grande no siempre cabe.
    func sheetBody(width: CGFloat) -> some View {
        modifier(FittedSheet())
    }
    /// En un iPhone el sitio es justo: cada menú ocupa lo que necesita.
    func pickerWidth(_ width: CGFloat) -> some View { fixedSize() }
    func onEscape(_ run: @escaping () -> Void) -> some View { self }
}

/// Hoja tan alta como su contenido, y opaca: con la página detrás, el texto no se lee bien.
private struct FittedSheet: ViewModifier {
    @ViewState private var height: CGFloat = 400

    func body(content: Content) -> some View {
        ScrollView {
            content.padding(20).padding(.top, 8).frame(maxWidth: 560)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }
}

/// Cancelar y aceptar, al pie de una hoja. Uno encima del otro si no caben.
struct SheetActions<Action: View>: View {
    /// Solo se enseña en el Mac: es un atajo de teclado.
    var hint: String?
    @ViewBuilder let action: Action
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { Spacer(minLength: 0); cancel; main }
            VStack(alignment: .trailing, spacing: 12) { main; cancel }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .lineLimit(1).controlSize(.large).padding(.top, 4)
    }

    private var cancel: some View { Button(L("Cancelar"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered) }
    private var main: some View { action.buttonStyle(.borderedProminent) }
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
