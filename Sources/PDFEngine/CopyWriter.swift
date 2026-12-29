import Foundation

/// Escribe copias en disco sin sustituir nunca un archivo existente.
public enum CopyWriter {
    /// «libro.pdf» → «libro - editado.pdf», «libro - editado 2.pdf»… `mark` es esa palabra en el idioma de la app.
    public static func fileName(for original: String, mark: String = "editado", attempt: Int) -> String {
        var base = original
        if base.lowercased().hasSuffix(".pdf") { base.removeLast(4) }
        // Al editar una copia anterior no se repite el añadido.
        if let range = base.range(of: " - \(NSRegularExpression.escapedPattern(for: mark))( \\d+)?$", options: .regularExpression), range.lowerBound > base.startIndex {
            base.removeSubrange(range)
        }
        return fitted(base, " - \(mark)" + (attempt > 1 ? " \(attempt)" : "") + ".pdf")
    }

    /// El sistema no admite nombres de más de 255 unidades: si no cabe, se acorta el principio y no el añadido.
    private static func fitted(_ base: String, _ ending: String) -> String {
        var base = base
        while base.utf16.count + ending.utf16.count > 255, !base.isEmpty { base.removeLast() }
        return base + ending
    }

    public static func write(_ data: Data, copyOf original: String, mark: String = "editado", in folder: URL) throws -> URL {
        try write(data, in: folder) { fileName(for: original, mark: mark, attempt: $0) }
    }

    /// Nombre del original sin la extensión ni el añadido.
    public static func baseName(of original: String, mark: String = "editado") -> String { String(fileName(for: original, mark: mark, attempt: 1).dropLast(" - \(mark).pdf".count)) }

    /// «nombre.pdf», «nombre 2.pdf»…
    public static func write(_ data: Data, named name: String, in folder: URL) throws -> URL {
        try write(data, in: folder) { fitted(name, ($0 > 1 ? " \($0)" : "") + ".pdf") }
    }

    /// Crea una carpeta nueva: «nombre», «nombre 2»…
    public static func makeFolder(named name: String, in folder: URL) throws -> URL {
        for attempt in 1...9999 {
            let url = folder.appendingPathComponent(fitted(name, attempt > 1 ? " \(attempt)" : ""), isDirectory: true)
            if mkdir(url.path, 0o755) == 0 { return url }
            if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        throw POSIXError(.EEXIST)
    }

    private static func write(_ data: Data, in folder: URL, name: (Int) -> String) throws -> URL {
        for attempt in 1...9999 {
            let url = folder.appendingPathComponent(name(attempt))
            // O_EXCL: el propio sistema impide abrir un archivo que ya existe.
            let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if descriptor < 0 {
                if errno == EEXIST { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            do {
                try file.write(contentsOf: data)
                try file.synchronize()
                try file.close()
                return url
            } catch {
                // Solo se borra el archivo a medias que acabamos de crear.
                try? file.close()
                unlink(url.path)
                throw error
            }
        }
        throw POSIXError(.EEXIST)
    }
}
