import PDFEngine
import SwiftUI
import UniformTypeIdentifiers

/// Letra del texto nuevo o de la línea seleccionada. Los botones no quitan el cursor del campo.
struct TextStyleBar: View {
    static let sizes: [CGFloat] = [8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 32, 36, 48, 60, 72]
    let model: EditorModel
    let format: TextFormat

    var body: some View {
        HStack(spacing: 10) {
            Picker("Fuente", selection: style.family) {
                if format.family == nil { Text("Del documento").tag(NewText.Family?.none) }
                ForEach(NewText.Family.allCases, id: \.self) { Text($0.rawValue).tag(NewText.Family?.some($0)) }
            }
            .pickerWidth(150)
            Picker("Tamaño", selection: style.size) {
                // El tamaño puede venir de una línea del documento y no estar en la lista.
                ForEach(Set(Self.sizes + [format.size]).sorted(), id: \.self) { Text(Double($0), format: .number).tag($0) }
            }
            .pickerWidth(70)
            Toggle("Negrita", systemImage: "bold", isOn: style.isBold).keyboardShortcut("b").help("Negrita (⌘B)")
            Toggle("Cursiva", systemImage: "italic", isOn: style.isItalic).keyboardShortcut("i").help("Cursiva (⌘I)")
            Picker("Color", selection: style.color) {
                if format.color == nil { Text("Original").tag(NewText.Color?.none) }
                ForEach(NewText.Color.allCases, id: \.self) { Text($0.name).tag(NewText.Color?.some($0)) }
            }
            .pickerWidth(90)
        }
        .disabled(model.isEditing)
        .labelsHidden()
        .toggleStyle(.button)
        .labelStyle(.iconOnly)
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Formato del texto")
    }

    private var style: Binding<TextFormat> { Binding { format } set: { new in Task { await model.setTextFormat(new) } } }
}

extension NewText.Color {
    var name: String {
        switch self {
        case .black: "Negro"
        case .gray: "Gris"
        case .red: "Rojo"
        case .blue: "Azul"
        case .green: "Verde"
        }
    }
}

/// Acciones sobre una página, por su posición actual, o sobre todas las seleccionadas si es una de ellas. Las comparten el menú Página y el de cada miniatura.
struct PageCommands: View {
    let model: EditorModel
    let position: Int
    var hasShortcuts = false
    /// Es la página que se ve.
    var isCurrentPage = false

    var body: some View {
        let count = model.targets(at: position).count, several = count > 1
        Button("Girar a la izquierda") { rotate(clockwise: false) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("l") : nil).disabled(!model.canRotatePage)
        Button("Girar a la derecha") { rotate(clockwise: true) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("r") : nil).disabled(!model.canRotatePage)
        Divider()
        Button("Mover hacia arriba") { model.movePage(from: position, by: -1) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut(.upArrow, modifiers: [.command, .option]) : nil)
            .disabled(!model.canMovePage(from: position, by: -1))
        Button("Mover hacia abajo") { model.movePage(from: position, by: 1) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut(.downArrow, modifiers: [.command, .option]) : nil)
            .disabled(!model.canMovePage(from: position, by: 1))
        Divider()
        Button("Añadir PDF detrás…") { model.chooseFilesAndAdd(after: position) }.disabled(!model.canAdd || model.isAddingFiles)
        Button(several ? "Extraer \(count) páginas…" : "Extraer página…") { Task { await model.chooseFolderAndExtract(at: position) } }
            .disabled(count == 0 || model.isSaving || model.isEditing)
        Divider()
        // Desde las miniaturas la página puede no ser la que se ve: estas órdenes solo están en el menú Página.
        if isCurrentPage {
            Button(several ? "Reconocer texto en \(count) páginas" : "Reconocer texto en la página") { Task { await model.recognizeText() } }.disabled(!model.canAdd)
            Button("Reconocer texto en todo el documento") { Task { await model.recognizeText(inWholeDocument: true) } }.disabled(!model.canAdd)
        }
        Button(several ? "Copiar el texto de \(count) páginas" : "Copiar el texto de la página") { Task { await model.copyText(at: position) } }.disabled(count == 0)
        Divider()
        Button(several ? "Borrar \(count) páginas" : "Borrar página") { model.deletePage(at: position) }.disabled(!model.canDeletePages(at: position))
    }

    private func rotate(clockwise: Bool) { Task { await model.rotatePage(at: position, clockwise: clockwise) } }
}

/// Pregunta cuántas páginas tendrá cada archivo.
struct SplitSheet: View {
    let model: EditorModel
    let pageCount: Int
    @ViewState private var size = 1
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Dividir en varios PDF").font(.headline)
            HStack {
                TextField("Páginas por archivo", value: $size, format: .number).frame(width: 60).multilineTextAlignment(.trailing)
                Stepper("páginas por archivo", value: $size, in: 1...max(1, pageCount - 1))
            }
            Text(isValid ? "Se crearán \((pageCount + size - 1) / size) archivos en una carpeta nueva. El original no cambia."
                         : "Escribe un número entre 1 y \(pageCount - 1).").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Elegir carpeta…") { [size] in
                    dismiss()
                    Task { await model.chooseFolderAndSplit(every: size) }
                }
                .keyboardShortcut(.defaultAction).disabled(!isValid)
            }
        }
        .sheetBody(width: 380)
    }

    private var isValid: Bool { size >= 1 && size < pageCount }
}

struct Thumbnail: View {
    static let width: CGFloat = 110
    let document: OpenDocument
    let page: Int
    let number: Int
    @ViewState private var image: CGImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let size = document.pageSizes[page]
        VStack(spacing: 4) {
            ZStack {
                Color.white
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            }
            .frame(width: Self.width, height: min(max(Self.width * size.height / size.width, 20), 300))
            .border(.separator)
            Text("\(number)").font(.caption).monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Página \(number)")
        // Se dibuja al aparecer y se cancela si se pasa de largo.
        .task(id: document.thumbnailKey(page), priority: .utility) {
            // Mientras se dibuja la versión nueva sigue a la vista la anterior.
            if let new = await document.thumbnail(page, pixelWidth: Self.width * displayScale) { image = new }
        }
    }
}

/// En el SDK 27, `@State` es una macro que necesita Xcode. Con este alias se usa el tipo directamente.
typealias ViewState = SwiftUI.State

extension URL {
    var isPDF: Bool { UTType(filenameExtension: pathExtension) == .pdf }
}
