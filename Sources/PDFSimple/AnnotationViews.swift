import PDFEngine
import SwiftUI

extension Mark {
    var name: String {
        switch self {
        case .highlight: "Resaltar"
        case .underline: "Subrayar"
        case .strikeOut: "Tachar"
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
        case .yellow: "Amarillo"
        case .green: "Verde"
        case .blue: "Azul"
        case .pink: "Rosa"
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
        case .mark(.highlight): "Texto resaltado"
        case .mark(.underline): "Texto subrayado"
        case .mark(.strikeOut): "Texto tachado"
        case .note: "Nota"
        case .other: "Anotación"
        }
    }
}

/// Órdenes para anotar y firmar. Las comparten el menú Anotar y el botón de la barra.
struct AnnotationCommands: View {
    let model: EditorModel
    var hasShortcuts = false

    var body: some View {
        Group {
            command("Resaltar texto", "highlighter", "h") { await model.startMarking(.highlight) }
            command("Subrayar texto", "underline", "u") { await model.startMarking(.underline) }
            command("Tachar texto", "strikethrough", "x") { await model.startMarking(.strikeOut) }
            command("Añadir nota", "note.text", "n") { await model.startPlacingNote() }
            Divider()
            Button("Firmar", systemImage: "signature") { Task { await model.sign() } }
            Button("Crear otra firma…") { model.isCreatingSignature = true }.disabled(!model.hasSignature)
        }
        .disabled(!model.canAdd)
        Button("Olvidar la firma guardada") { model.forgetSignature() }.disabled(!model.hasSignature)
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
            Picker("Marca", selection: $model.mark) {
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
            Button("Listo") { model.cancelTool() }
        }
        .labelsHidden()
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Marcar texto")
    }
}

/// Lo que dice la anotación seleccionada y qué se puede hacer con ella.
struct AnnotationBar: View {
    let model: EditorModel
    let annotation: Annotation

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(annotation.name).font(.caption).foregroundStyle(.secondary)
                if !annotation.text.isEmpty { Text(annotation.text).lineLimit(4).textSelection(.enabled) }
            }
            .frame(maxWidth: 380, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if annotation.type != .other {
                Button(annotation.text.isEmpty ? "Comentar…" : "Editar…") { model.editNote() }
            }
            Button("Quitar", systemImage: "trash") { Task { await model.deleteSelection() } }.labelStyle(.titleOnly)
        }
        .disabled(model.isEditing)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.bottom, 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Anotación seleccionada")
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
            Text("Nota").font(.headline)
            TextEditor(text: $text).font(.body).frame(height: 130).focused($isFocused)
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.separator) }
                .accessibilityLabel("Texto de la nota")
            HStack {
                #if os(macOS)
                Text("⌘Intro para guardar").font(.caption).foregroundStyle(.secondary)
                #endif
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar") { [text, request] in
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
