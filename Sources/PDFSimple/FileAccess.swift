import Foundation

/// Lectura de archivos elegidos por el usuario.
enum FileAccess {
    /// En iPhone y iPad hay que pedir acceso y coordinarse con iCloud, que puede tener que descargar el archivo.
    static func read(_ url: URL) throws -> Data {
        #if os(iOS)
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        var result: Result<Data, any Error> = .failure(CocoaError(.fileReadUnknown)), problem: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { place in
            result = Result { try Data(contentsOf: place) }
        }
        if let problem { throw problem }
        return try result.get()
        #else
        return try Data(contentsOf: url)
        #endif
    }
}
