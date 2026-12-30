#if os(macOS)
import AppKit
import SwiftUI

struct AboutView: View {
    let licenses: [License]
    @ViewState private var selected: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("PDF Simple")).font(.title2.bold())
                    Text(L("Versión \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? L("de desarrollo"))"))
                        .foregroundStyle(.secondary)
                    Text(Platform.privacy)
                    PrivacyLink()
                }
                Spacer()
            }
            .padding(20)
            Divider()
            HStack(spacing: 0) {
                List(licenses, selection: $selected) { Text($0.name) }
                    .frame(width: 180)
                    .accessibilityLabel(L("Licencias"))
                Divider()
                ScrollView {
                    Text(licenses.first { $0.id == selected }?.text ?? L("PDF Simple incluye software de otros autores. Elige un nombre para leer su licencia."))
                        .font(selected == nil ? .body : .caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .id(selected)
            }
        }
        .frame(minWidth: 620, minHeight: 440)
    }
}

/// Ventana «Acerca de». Es un panel: Cmd+W la cierra sin preguntar por el documento.
@MainActor final class AboutPanel {
    private var panel: NSPanel?

    func show() {
        if panel == nil {
            let new = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 660, height: 480),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            new.isReleasedWhenClosed = false
            new.hidesOnDeactivate = false
            new.center()
            panel = new
        }
        // El idioma ha podido cambiar desde la última vez.
        panel?.title = L("Acerca de PDF Simple")
        panel?.contentView = NSHostingView(rootView: AboutView(licenses: License.all()))
        panel?.makeKeyAndOrderFront(nil)
    }
}
#endif
