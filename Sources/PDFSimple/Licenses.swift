import SwiftUI

/// Licencia de una biblioteca o fuente incluida en la app.
/// Enlace a la política de privacidad. La App Store pide que también esté dentro de la app.
struct PrivacyLink: View {
    static let address = "https://github.com/Sh909/pdf-simple/blob/main/docs/privacidad.md"

    var body: some View {
        if let url = URL(string: Self.address) { Link(L("Política de privacidad"), destination: url) }
    }
}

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
        found.append((L("Fuentes Liberation"), resources.appendingPathComponent("Fonts/LICENSE")))
        return found.compactMap { name, file in
            guard let data = try? Data(contentsOf: file) else { return nil }
            return License(name: name, text: String(decoding: data, as: UTF8.self))
        }.sorted { ($0.rank, $0.name.lowercased()) < ($1.rank, $1.name.lowercased()) }
    }

    private static var names: [String: String] { ["PDF Simple": L("PDF Simple"), "pdfium": "PDFium", "qpdf-NOTICE": L("qpdf (avisos)"), "pdfium-binaries": L("PDFium (binarios)")] }
    /// Primero la app y lo principal; después, lo que va dentro de PDFium.
    private var rank: Int { [L("PDF Simple"), "PDFium", L("PDFium (binarios)"), "qpdf", L("qpdf (avisos)"), L("Fuentes Liberation")].firstIndex(of: name) ?? 99 }
}
