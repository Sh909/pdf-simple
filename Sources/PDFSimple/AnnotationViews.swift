import PDFEngine
import SwiftUI

extension Mark {
    var name: String {
        switch self {
        case .highlight: L("Resaltar")
        case .underline: L("Subrayar")
        case .strikeOut: L("Tachar")
        }
    }
    var symbol: String {
        switch self {
        case .highlight: "highlighter"
        case .underline: "underline"
        case .strikeOut: "strikethrough"
        }
    }
}

extension MarkColor {
    var name: String {
        switch self {
        case .yellow: L("Amarillo")
        case .green: L("Verde")
        case .blue: L("Azul")
        case .pink: L("Rosa")
        }
    }
    func cgColor(for mark: Mark) -> CGColor {
        let v = values(for: mark)
        return CGColor(srgbRed: v[0], green: v[1], blue: v[2], alpha: 1)
    }
}

extension Annotation {
    var name: String {
        switch type {
        case .mark(.highlight): L("Texto resaltado")
        case .mark(.underline): L("Texto subrayado")
        case .mark(.strikeOut): L("Texto tachado")
        case .note: L("Nota")
        case .shape(let shape): shape.name
        case .stamp: L("Sello")
        case .other: L("Anotación")
        }
    }
}

/// Órdenes para anotar y firmar. Las comparten el menú Anotar y el botón de la barra.
struct AnnotationCommands: View {
    let model: EditorModel
    var hasShortcuts = false

    var body: some View {
        Group {
            command(L("Resaltar texto"), "highlighter", "h") { await model.startMarking(.highlight) }
            command(L("Subrayar texto"), "underline", "u") { await model.startMarking(.underline) }
            command(L("Tachar texto"), "strikethrough", "x") { await model.startMarking(.strikeOut) }
            command(L("Añadir nota"), "note.text", "n") { await model.startPlacingNote() }
            command(L("Dibujar flechas y formas"), "pencil.and.outline", "a") { await model.startDrawing() }
            Button(L("Poner un sello…"), systemImage: "seal") { model.isChoosingStamp = true }
            Divider()
            command(L("Censurar texto"), "text.redaction", "r") { await model.startRedacting(.text) }
            command(L("Censurar zona"), "rectangle.fill", "z") { await model.startRedacting(.area) }
            Divider()
            Button(L("Firmar"), systemImage: "signature") { Task { await model.sign() } }
            Button(L("Crear otra firma…")) { model.isCreatingSignature = true }.disabled(!model.hasSignature)
        }
        .disabled(!model.canAdd)
        Button(L("Olvidar la firma guardada")) { model.forgetSignature() }.disabled(!model.hasSignature)
    }

    private func command(_ name: String, _ symbol: String, _ key: KeyEquivalent, _ run: @escaping @MainActor () async -> Void) -> some View {
        Button(name, systemImage: symbol) { Task { await run() } }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut(key, modifiers: [.command, .control]) : nil)
    }
}

/// Tipo de marca y color, mientras se marca texto.
struct MarkBar: View {
    @Bindable var model: EditorModel

    var body: some View {
        HStack(spacing: 12) {
            Picker(L("Marca"), selection: $model.mark) {
                ForEach(Mark.allCases, id: \.self) { Image(systemName: $0.symbol).accessibilityLabel($0.name).help($0.name).tag($0) }
            }
            .pickerStyle(.segmented).fixedSize()
            ForEach(MarkColor.allCases, id: \.self) { color in
                Button { model.markColor = color } label: {
                    Circle().fill(Color(cgColor: color.cgColor(for: model.mark))).frame(width: 18, height: 18)
                        .overlay { Circle().strokeBorder(.primary, lineWidth: model.markColor == color ? 2 : 0) }
                }
                .buttonStyle(.plain).help(color.name).accessibilityLabel(color.name)
                .accessibilityAddTraits(model.markColor == color ? .isSelected : [])
            }
            Button(L("Listo")) { model.cancelTool() }
        }
        .labelsHidden()
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Marcar texto"))
    }
}

/// Qué se censura al arrastrar.
struct RedactionBar: View {
    @Bindable var model: EditorModel

    var body: some View {
        HStack(spacing: 12) {
            Picker(L("Censurar"), selection: $model.redactionMode) {
                Text(L("Texto")).tag(EditorModel.RedactionMode.text)
                Text(L("Zona")).tag(EditorModel.RedactionMode.area)
            }
            .pickerStyle(.segmented).fixedSize()
            Button(L("Listo")) { model.cancelTool() }
        }
        .labelsHidden()
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Censurar"))
    }
}

/// Lo que dice la anotación seleccionada y qué se puede hacer con ella.
struct AnnotationBar: View {
    let model: EditorModel
    let annotation: Annotation

    var body: some View {
        // En un iPhone, los botones van debajo si no caben al lado del texto.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { description; buttons }
            VStack(alignment: .leading, spacing: 10) { description; buttons }
        }
        .disabled(model.isEditing)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.bottom, 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Anotación seleccionada"))
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(annotation.name).font(.caption).foregroundStyle(.secondary)
            if !annotation.text.isEmpty { Text(annotation.text).lineLimit(4).textSelection(.enabled) }
        }
        .frame(maxWidth: 380, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            if annotation.hasComment {
                Button(annotation.text.isEmpty ? L("Comentar…") : L("Editar…")) { model.editNote() }
            }
            if annotation.isMovable { Button(L("Duplicar")) { Task { await model.duplicateSelection() } } }
            Button(L("Quitar")) { Task { await model.deleteSelection() } }
        }
        .fixedSize()
    }
}

struct NoteSheet: View {
    let model: EditorModel
    let request: EditorModel.NoteRequest
    @ViewState private var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: EditorModel, request: EditorModel.NoteRequest) {
        self.model = model
        self.request = request
        _text = ViewState(initialValue: request.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Nota")).font(.headline)
            TextEditor(text: $text).font(.body).frame(height: 130).focused($isFocused)
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.separator) }
                .accessibilityLabel(L("Texto de la nota"))
            HStack {
                #if os(macOS)
                Text(L("⌘Intro para guardar")).font(.caption).foregroundStyle(.secondary)
                #endif
                Spacer()
                Button(L("Cancelar"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Guardar")) { [text, request] in
                    dismiss()
                    Task { await model.saveNote(text, for: request) }
                }
                .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent).disabled(isEmpty)
            }
        }
        .sheetBody(width: 400)
        .onAppear { isFocused = true }
    }

    /// El comentario de una marca se puede dejar vacío; una nota, no.
    private var isEmpty: Bool {
        if case .existing(let element) = request.target, !element.isNote { return false }
        return text.allSatisfy(\.isWhitespace)
    }
}
