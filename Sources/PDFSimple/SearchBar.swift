import SwiftUI

/// Campo de búsqueda sobre la página.
struct SearchBar: View {
    @Bindable var search: SearchModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Buscar en el PDF", text: $search.query)
                .textFieldStyle(.roundedBorder).frame(minWidth: 120, maxWidth: 260).focused($isFocused)
                .onSubmit { search.step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1); isFocused = true }
            if let status = search.status {
                Text(status).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Resultado anterior", systemImage: "chevron.left") { search.step(-1) }.disabled(search.results.isEmpty).help("Resultado anterior (⇧⌘G)")
            Button("Resultado siguiente", systemImage: "chevron.right") { search.step(1) }.disabled(search.results.isEmpty).help("Resultado siguiente (⌘G)")
            Button("Listo") { search.close() }.labelStyle(.titleOnly)
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .onExitCommand { search.close() }
        .onAppear { isFocused = true }
        .onChange(of: search.focusRequests) {
            isFocused = true
            // Con el cursor ya en el campo, ⌘F selecciona lo escrito para sustituirlo.
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
        .onChange(of: search.isRunning ? nil : search.status) { _, status in
            if let status { AccessibilityNotification.Announcement(status).post() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Buscar")
    }
}
