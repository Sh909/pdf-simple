import AppKit
import SwiftUI

/// Licencia de una biblioteca o fuente incluida en la app.
struct License: Identifiable, Hashable {
    let name: String
    let text: String
    var id: String { name }

    /// Busca los textos en los recursos de la app.
    static func all(in resources: URL? = Bundle.main.resourceURL) -> [License] {
        guard let resources else { return [] }
        let folder = resources.appendingPathComponent("Licenses")
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { ["txt", "md"].contains($0.pathExtension) }
        var found = files.map { file in
            let name = file.deletingPathExtension().lastPathComponent
            return (names[name] ?? name, file)
        }
        found.append(("Fuentes Liberation", resources.appendingPathComponent("Fonts/LICENSE")))
        return found.compactMap { name, file in
            guard let data = try? Data(contentsOf: file) else { return nil }
            return License(name: name, text: String(decoding: data, as: UTF8.self))
        }.sorted { ($0.rank, $0.name.lowercased()) < ($1.rank, $1.name.lowercased()) }
    }

    private static let names = ["pdfium": "PDFium", "qpdf-NOTICE": "qpdf (avisos)", "pdfium-binaries": "PDFium (binarios)"]
    /// Primero la app y lo principal; después, lo que va dentro de PDFium.
    private var rank: Int { ["PDF Simple", "PDFium", "PDFium (binarios)", "qpdf", "qpdf (avisos)", "Fuentes Liberation"].firstIndex(of: name) ?? 99 }
}

struct AboutView: View {
    let licenses: [License]
    @ViewState private var selected: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("PDF Simple").font(.title2.bold())
                    Text("Versión \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "de desarrollo")")
                        .foregroundStyle(.secondary)
                    Text("Todo se hace en tu Mac. El PDF original nunca se modifica.")
                }
                Spacer()
            }
            .padding(20)
            Divider()
            HStack(spacing: 0) {
                List(licenses, selection: $selected) { Text($0.name) }
                    .frame(width: 180)
                    .accessibilityLabel("Licencias")
                Divider()
                ScrollView {
                    Text(licenses.first { $0.id == selected }?.text ?? "PDF Simple incluye software de otros autores. Elige un nombre para leer su licencia.")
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
            new.title = "Acerca de PDF Simple"
            new.contentView = NSHostingView(rootView: AboutView(licenses: License.all()))
            new.isReleasedWhenClosed = false
            new.hidesOnDeactivate = false
            new.center()
            panel = new
        }
        panel?.makeKeyAndOrderFront(nil)
    }
}
