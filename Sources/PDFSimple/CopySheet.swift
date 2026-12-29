import PDFEngine
import SwiftUI

/// Tamaño y contraseña de la copia.
struct CopySheet: View {
    enum Protection { case keep, password, none }
    let model: EditorModel
    let engine: PDFEngine
    @ViewState private var size = CopyOptions.Size.same
    @ViewState private var protection = Protection.keep
    @ViewState private var password = ""
    @ViewState private var repeated = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Reducir o proteger la copia").font(.headline)
            Picker("Tamaño", selection: $size) {
                Text("Sin cambios (\(EditorModel.fileSize(engine.byteCount)))").tag(CopyOptions.Size.same)
                Text("Reducir sin tocar las imágenes").tag(CopyOptions.Size.lossless)
                Text("Reducir para pantalla e impresión normal").tag(CopyOptions.Size.medium)
                Text("Lo más pequeño posible, para enviar").tag(CopyOptions.Size.small)
            }
            .pickerStyle(.radioGroup)
            Text(sizeHelp).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if engine.canChangeProtection {
                Picker("Contraseña", selection: $protection) {
                    Text(engine.isProtected ? "Mantener la actual" : "Sin contraseña").tag(Protection.keep)
                    Text(engine.isProtected ? "Cambiarla" : "Pedir una contraseña para abrirla").tag(Protection.password)
                    if engine.isProtected { Text("Quitarla").tag(Protection.none) }
                }
                .pickerStyle(.radioGroup)
                if protection == .password {
                    Grid(alignment: .leadingFirstTextBaseline) {
                        GridRow { Text("Nueva").gridColumnAlignment(.trailing); SecureField("Contraseña nueva", text: $password) }
                        GridRow { Text("Repetir"); SecureField("Repetir la contraseña", text: $repeated) }
                    }
                    .labelsHidden()
                    Text(passwordHelp).font(.callout).foregroundStyle(problem == nil ? .secondary : Color.red).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("El autor de este PDF ha restringido su edición: la copia mantiene la misma protección.").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Elegir carpeta…") { [options] in
                    dismiss()
                    Task { await model.chooseFolderAndSave(options: options) }
                }
                .keyboardShortcut(.defaultAction).disabled(options == CopyOptions() || !isValid)
            }
        }
        .padding(20).frame(width: 420)
    }

    private var options: CopyOptions {
        switch protection {
        case .keep: CopyOptions(size: size)
        case .password: CopyOptions(size: size, protection: .password(password))
        case .none: CopyOptions(size: size, protection: .none)
        }
    }

    private var isValid: Bool { protection != .password || (CopyOptions.isValid(password: password) && password == repeated) }

    private var sizeHelp: String {
        switch size {
        case .same: "La copia conserva todo como está."
        case .lossless: "Quita datos internos de otros programas y comprime mejor. Se ve igual."
        case .medium: "Además, baja las imágenes a 150 puntos por pulgada. Apenas se nota."
        case .small: "Además, baja las imágenes a 96 puntos por pulgada. Se nota al ampliar o imprimir."
        }
    }

    private var problem: String? {
        if !password.isEmpty, !CopyOptions.isValid(password: password) { return "La contraseña es demasiado larga." }
        return !repeated.isEmpty && !password.hasPrefix(repeated) ? "Las contraseñas no coinciden." : nil
    }
    private var passwordHelp: String { problem ?? "Guárdala bien: sin ella no se podrá abrir la copia, y PDF Simple no puede recuperarla." }
}
