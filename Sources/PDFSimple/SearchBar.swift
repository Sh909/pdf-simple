import SwiftUI

/// Campo de búsqueda sobre la página.
struct SearchBar: View {
    @Bindable var search: SearchModel
    let model: EditorModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(L("Buscar en el PDF"), text: $search.query)
                .textFieldStyle(.roundedBorder).frame(minWidth: 90, maxWidth: 260).focused($isFocused)
                .onSubmit { search.step(Platform.isShiftPressed ? -1 : 1); isFocused = true }
            if let status = search.status {
                Text(status).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
            Button(L("Resultado anterior"), systemImage: "chevron.left") { search.step(-1) }.disabled(search.results.isEmpty).help(L("Resultado anterior (⇧⌘G)"))
            Button(L("Resultado siguiente"), systemImage: "chevron.right") { search.step(1) }.disabled(search.results.isEmpty).help(L("Resultado siguiente (⌘G)"))
            if !model.isReading {
                Button(L("Editar texto"), systemImage: "pencil") { Task { await model.editResult() } }.disabled(!model.canEditResult).help(L("Editar texto"))
            }
            Button(L("Listo")) { search.close() }.labelStyle(.titleOnly).fixedSize()
        }
        .labelStyle(.iconOnly)
        // Con una letra mayor, el número de resultados no cabe en un iPhone.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .onEscape { search.close() }
        .onAppear { isFocused = true }
        .onChange(of: search.focusRequests) {
            isFocused = true
            // Con el cursor ya en el campo, ⌘F selecciona lo escrito para sustituirlo.
            Platform.selectAll()
        }
        .onChange(of: search.isRunning ? nil : search.status) { _, status in
            if let status { AccessibilityNotification.Announcement(status).post() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Buscar"))
    }
}
