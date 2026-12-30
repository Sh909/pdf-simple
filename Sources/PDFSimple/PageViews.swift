import PDFEngine
import SwiftUI
import UniformTypeIdentifiers

/// Letra del texto nuevo o de la línea seleccionada. Los botones no quitan el cursor del campo.
struct TextStyleBar: View {
    static let sizes: [CGFloat] = [8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 32, 36, 48, 60, 72]
    let model: EditorModel
    let format: TextFormat
    /// En dos filas, para que quepa entera en un iPhone.
    var isCompact = false

    var body: some View {
        Group {
            if isCompact {
                VStack(spacing: 4) {
                    HStack(spacing: 4) { family; color }
                    HStack(spacing: 8) { size; toggles }
                }
            } else {
                HStack(spacing: 10) { family; size; toggles; color }
            }
        }
        .disabled(model.isEditing)
        .labelsHidden()
        .toggleStyle(.button)
        .labelStyle(.iconOnly)
        // Con una letra mayor, no cabe a lo ancho ni en dos filas.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(8)
        .floatingBar(RoundedRectangle(cornerRadius: 10))
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Formato del texto"))
    }

    private var family: some View {
        Picker(L("Fuente"), selection: style.family) {
            if format.family == nil { Text(L("Del documento")).tag(NewText.Family?.none) }
            ForEach(NewText.Family.allCases, id: \.self) { Text($0.rawValue).tag(NewText.Family?.some($0)) }
        }
        .pickerWidth(150)
    }

    private var size: some View {
        Picker(L("Tamaño"), selection: style.size) {
            // El tamaño puede venir de una línea del documento y no estar en la lista.
            ForEach(Set(Self.sizes + [format.size]).sorted(), id: \.self) { Text(Double($0), format: .number).tag($0) }
        }
        .pickerWidth(70)
    }

    private var color: some View {
        Picker(L("Color"), selection: style.color) {
            if format.color == nil { Text(L("Original")).tag(NewText.Color?.none) }
            ForEach(NewText.Color.allCases, id: \.self) { Text($0.name).tag(NewText.Color?.some($0)) }
        }
        .pickerWidth(90)
    }

    @ViewBuilder private var toggles: some View {
        Toggle(L("Negrita"), systemImage: "bold", isOn: style.isBold).keyboardShortcut("b").help(L("Negrita (⌘B)"))
        Toggle(L("Cursiva"), systemImage: "italic", isOn: style.isItalic).keyboardShortcut("i").help(L("Cursiva (⌘I)"))
        if model.isAddingText, model.offersVerticalText {
            Toggle(L("Texto vertical"), systemImage: "arrow.up.and.down.text.horizontal", isOn: Binding { model.isVerticalText } set: { model.chooseVertical($0) }).help(L("Texto vertical"))
        }
        if model.isAddingText, model.hasChosenStyle {
            Button(L("Usar la letra del texto cercano"), systemImage: "wand.and.stars") { model.followNearbyStyle() }.help(L("Usar la letra del texto cercano"))
        }
    }

    private var style: Binding<TextFormat> { Binding { format } set: { new in Task { await model.setTextFormat(new) } } }
}

extension NewText.Color {
    var name: String {
        switch self {
        case .black: L("Negro")
        case .gray: L("Gris")
        case .red: L("Rojo")
        case .blue: L("Azul")
        case .green: L("Verde")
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
        Button(L("Girar a la izquierda")) { rotate(clockwise: false) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("l") : nil).disabled(!model.canRotatePage)
        Button(L("Girar a la derecha")) { rotate(clockwise: true) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("r") : nil).disabled(!model.canRotatePage)
        Divider()
        Button(L("Mover hacia arriba")) { model.movePage(from: position, by: -1) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut(.upArrow, modifiers: [.command, .option]) : nil)
            .disabled(!model.canMovePage(from: position, by: -1))
        Button(L("Mover hacia abajo")) { model.movePage(from: position, by: 1) }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut(.downArrow, modifiers: [.command, .option]) : nil)
            .disabled(!model.canMovePage(from: position, by: 1))
        Divider()
        Button(L("Añadir PDF detrás…")) { model.chooseFilesAndAdd(after: position) }.disabled(!model.canAdd || model.isAddingFiles)
        Button(several ? L("Extraer \(count) páginas…") : L("Extraer página…")) { Task { await model.chooseFolderAndExtract(at: position) } }
            .disabled(count == 0 || model.isSaving || model.isEditing)
        Button(several ? L("Imprimir \(count) páginas…") : L("Imprimir página…")) { Task { await model.printPages(at: position) } }.disabled(count == 0 || !model.canPrint)
        Divider()
        // Desde las miniaturas la página puede no ser la que se ve: estas órdenes solo están en el menú Página.
        if isCurrentPage {
            Button(several ? L("Reconocer texto en \(count) páginas") : L("Reconocer texto en la página")) { Task { await model.recognizeText() } }.disabled(!model.canAdd)
            Button(L("Reconocer texto en todo el documento")) { Task { await model.recognizeText(inWholeDocument: true) } }.disabled(!model.canAdd)
        }
        Button(several ? L("Copiar el texto de \(count) páginas") : L("Copiar el texto de la página")) { Task { await model.copyText(at: position) } }.disabled(count == 0)
        Divider()
        Button(several ? L("Borrar \(count) páginas") : L("Borrar página")) { model.deletePage(at: position) }.disabled(!model.canDeletePages(at: position))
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
            Text(L("Dividir en varios PDF")).font(.headline)
            HStack {
                // El número va aparte: «1 páginas» estaría mal.
                Text(L("Páginas por archivo")).accessibilityHidden(true)
                Spacer(minLength: 8)
                TextField(L("Páginas por archivo"), value: $size, format: .number).textFieldStyle(.roundedBorder).frame(width: 60).multilineTextAlignment(.trailing)
                Stepper(L("Páginas por archivo"), value: $size, in: 1...max(1, pageCount - 1)).labelsHidden()
            }
            Text(isValid ? L("Se crearán \((pageCount + size - 1) / size) archivos en una carpeta nueva. El original no cambia.")
                         : L("Escribe un número entre 1 y \(pageCount - 1).")).foregroundStyle(.secondary)
            SheetActions {
                Button(L("Elegir carpeta…")) { [size] in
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

/// Pregunta cómo hacer el PDF con las fotos elegidas.
struct PhotoSheet: View {
    let model: EditorModel
    let request: EditorModel.PhotoRequest
    /// El papel de cada país.
    @ViewState private var paper: PhotoPaper = Locale.current.measurementSystem == .us ? .letter : .a4
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Crear PDF con fotos")).font(.headline)
            Text(L("Fotos: \(request.photos.count)")).monospacedDigit()
            OptionPicker(title: L("Tamaño de página"), selection: $paper) {
                Text(L("A4")).tag(PhotoPaper.a4)
                Text(L("Carta")).tag(PhotoPaper.letter)
                Text(L("El de cada foto")).tag(PhotoPaper.photo)
            }
            Text(L("Cada foto ocupa una página, entera y sin deformar. El PDF no incluye el lugar donde se hicieron.")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SheetActions {
                Button(L("Crear")) { [paper] in
                    dismiss()
                    Task { await model.createPDF(from: request, paper: paper) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .sheetBody(width: 380)
    }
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
        .accessibilityLabel(L("Página \(number)"))
        // Se dibuja al aparecer y se cancela si se pasa de largo. Va detrás de la página que se ve,
        // pero no con prioridad «utility»: con el equipo ocupado, el sistema la deja esperando.
        .task(id: document.thumbnailKey(page), priority: .medium) {
            // Mientras se dibuja la versión nueva sigue a la vista la anterior.
            if let new = await document.thumbnail(page, pixelWidth: Self.width * displayScale) { image = new }
        }
    }
}

/// En el SDK 27, `@State` es una macro que necesita Xcode. Con este alias se usa el tipo directamente.
typealias ViewState = SwiftUI.State

extension View {
    /// Fondo de las barras y avisos que flotan sobre la página. El borde y la sombra los separan del papel blanco.
    func floatingBar(_ shape: some InsettableShape) -> some View {
        background { shape.fill(.regularMaterial).shadow(color: .black.opacity(0.18), radius: 6, y: 2) }
            .overlay { shape.strokeBorder(.separator, lineWidth: 0.5).allowsHitTesting(false) }
    }
}

extension URL {
    var isPDF: Bool { UTType(filenameExtension: pathExtension) == .pdf }
    var isPhoto: Bool { UTType(filenameExtension: pathExtension)?.conforms(to: .image) == true }
}
