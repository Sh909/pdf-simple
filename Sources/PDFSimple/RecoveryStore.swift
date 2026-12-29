import Foundation

/// Cambios sin guardar de un documento, en la carpeta privada de la app.
struct RecoveryStore: Sendable {
    let folder: URL

    static let standard = RecoveryStore(folder: URL.applicationSupportDirectory.appendingPathComponent("Recuperación", isDirectory: true))

    /// Sustituye lo que hubiera. El archivo conserva el nombre del original.
    func save(_ data: Data, name: String) throws {
        let files = FileManager.default, new = folder.appendingPathExtension("nueva")
        try? files.removeItem(at: new)
        try files.createDirectory(at: new, withIntermediateDirectories: true)
        try data.write(to: new.appendingPathComponent(name))
        try? files.removeItem(at: folder)
        try files.moveItem(at: new, to: folder)
    }

    func load() -> (data: Data, url: URL)? {
        guard let url = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first,
              let data = try? Data(contentsOf: url) else { return nil }
        return (data, url)
    }

    func clear() { try? FileManager.default.removeItem(at: folder) }
}
