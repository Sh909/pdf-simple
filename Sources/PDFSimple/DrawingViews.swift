import PDFEngine
import SwiftUI

extension Drawing.Shape {
    var name: String {
        switch self {
        case .arrow: L("Flecha")
        case .line: L("Línea")
        case .rectangle: L("Rectángulo")
        case .ellipse: L("Óvalo")
        case .freehand: L("Dibujo a mano")
        }
    }
    var symbol: String {
        switch self {
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "oval"
        case .freehand: "scribble"
        }
    }
}

extension InkColor {
    var name: String {
        switch self {
        case .red: L("Rojo")
        case .blue: L("Azul")
        case .green: L("Verde")
        case .yellow: L("Amarillo")
        case .black: L("Negro")
        }
    }
    var cgColor: CGColor { CGColor(srgbRed: values[0], green: values[1], blue: values[2], alpha: 1) }
}

/// Un círculo por color.
struct InkPicker: View {
    @Binding var color: InkColor

    var body: some View {
        HStack(spacing: 12) {
            ForEach(InkColor.allCases, id: \.self) { one in
                Button { color = one } label: {
                    Circle().fill(Color(cgColor: one.cgColor)).overlay { Circle().strokeBorder(.secondary, lineWidth: 0.5) }.frame(width: 18, height: 18).padding(3)
                        .overlay { Circle().strokeBorder(.primary, lineWidth: color == one ? 2 : 0) }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).help(one.name).accessibilityLabel(one.name)
                .accessibilityAddTraits(color == one ? .isSelected : [])
            }
        }
    }
}

/// Forma, color y grosor, mientras se dibuja.
struct DrawingBar: View {
    @Bindable var model: EditorModel
    private static let widths: [CGFloat] = [1.5, 3, 6]

    var body: some View {
        // En un iPhone no cabe en una fila.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { shapes; InkPicker(color: $model.drawingStyle.color); widths; done }
            VStack(spacing: 10) {
                shapes
                HStack(spacing: 14) { InkPicker(color: $model.drawingStyle.color); widths; done }
            }
        }
        .labelsHidden()
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Dibujar"))
    }

    private var shapes: some View {
        Picker(L("Forma"), selection: $model.drawingStyle.shape) {
            ForEach(Drawing.Shape.allCases, id: \.self) { Image(systemName: $0.symbol).accessibilityLabel($0.name).help($0.name).tag($0) }
        }
        .pickerStyle(.segmented).fixedSize()
    }

    private var widths: some View {
        Menu {
            Picker(L("Grosor"), selection: $model.drawingStyle.width) {
                ForEach(Self.widths, id: \.self) { Text(name(of: $0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: { Image(systemName: "lineweight") }
        .menuStyle(.borderlessButton).fixedSize()
        .help(L("Grosor")).accessibilityLabel(L("Grosor")).accessibilityValue(name(of: model.drawingStyle.width))
    }

    private func name(of width: CGFloat) -> String { width < 2 ? L("Fino") : width < 5 ? L("Medio") : L("Grueso") }

    private var done: some View { Button(L("Listo")) { model.cancelTool() } }
}

/// Elegir el texto y el color de un sello.
struct StampSheet: View {
    let model: EditorModel
    @ViewState private var text = ""
    @ViewState private var color = InkColor.red
    @ViewState private var hasDate = false
    @Environment(\.dismiss) private var dismiss

    private var ready: [String] {
        [L("APROBADO"), L("REVISADO"), L("RECIBIDO"), L("PAGADO"), L("URGENTE"), L("CONFIDENCIAL"), L("BORRADOR"), L("COPIA"), L("ANULADO")]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Sello")).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                ForEach(ready, id: \.self) { one in
                    Button { text = one } label: {
                        Text(one).font(.callout.bold()).lineLimit(1).minimumScaleFactor(0.5).foregroundStyle(Color(cgColor: color.cgColor))
                            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 34)
                            // El papel es siempre blanco.
                            .background(.white, in: RoundedRectangle(cornerRadius: 6))
                            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(cgColor: color.cgColor), lineWidth: text == one ? 3 : 1) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(text == one ? .isSelected : [])
                }
            }
            TextField(L("O escribe tu texto"), text: $text).textFieldStyle(.roundedBorder).onSubmit(place)
            InkPicker(color: $color)
            Toggle(L("Con la fecha de hoy"), isOn: $hasDate)
            HStack {
                Spacer()
                Button(L("Cancelar"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Poner sello")) { place() }.keyboardShortcut(.defaultAction).disabled(clean.isEmpty)
            }
        }
        .sheetBody(width: 460)
    }

    private var clean: String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)) }

    private func place() {
        guard !clean.isEmpty else { return }
        dismiss()
        Task { [clean, hasDate, color] in await model.addStamp(clean, date: hasDate ? .now : nil, color: color) }
    }
}
