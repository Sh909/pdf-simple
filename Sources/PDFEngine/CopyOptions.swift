import CQPDF
import Foundation

/// Cómo se guarda la copia, además de sus páginas.
public struct CopyOptions: Sendable, Equatable {
    public enum Size: Sendable, Equatable, CaseIterable {
        case same
        /// Sin tocar las imágenes: solo quita datos internos y comprime mejor.
        case lossless
        /// Imágenes a 150 y a 96 puntos por pulgada.
        case medium, small

        var dpi: Double { switch self { case .same, .lossless: 0; case .medium: 150; case .small: 96 } }
        var quality: Int32 { self == .small ? 60 : 78 }
    }
    public enum Protection: Sendable, Equatable { case keep, password(String), none }
    public var size = Size.same
    public var protection = Protection.keep
    public init(size: Size = .same, protection: Protection = .keep) {
        self.size = size
        self.protection = protection
    }

    /// Límite del formato, en UTF-8.
    public static func isValid(password: String) -> Bool { !password.isEmpty && password.decomposedStringWithCompatibilityMapping.utf8.count <= 127 }
}

extension PDFEngine {
    /// Con el autor restringiendo la edición, la copia mantiene su protección.
    public nonisolated var canChangeProtection: Bool { !restrictsEditing }

    /// PDF nuevo con esas páginas y esas opciones, ya comprobado.
    public nonisolated func export(pages: [Int], options: CopyOptions) async throws -> Data {
        let plain = try await export(pages: pages)
        guard options != CopyOptions() else { return plain }
        guard options.protection == .keep || canChangeProtection else { throw PDFError.export("El autor ha restringido el documento.") }
        var newPassword: String?, mode = cq_keep_protection
        switch options.protection {
        case .keep: newPassword = password
        case .none: mode = cq_unprotect
        case .password(let text):
            guard CopyOptions.isValid(password: text) else { throw PDFError.export("Contraseña no válida.") }
            // El estándar pide los acentos unidos a su letra. PDFKit (y Vista Previa) los separa: esa forma va como segunda contraseña.
            newPassword = text.precomposedStringWithCompatibilityMapping
            mode = cq_protect
        }
        let wantedByPDFKit = newPassword?.decomposedStringWithCompatibilityMapping
        let source = try await PDFEngine(data: plain, password: password), size = options.size, wanted = newPassword, protection = Int32(mode)
        let result = try await Task.detached(priority: .userInitiated) {
            try source.output { bytes, count, password, out, outSize, error, capacity in
                cq_finish(bytes, count, password, size == .same ? 0 : 1, size.dpi, size.quality, protection, wanted, wantedByPDFKit, out, outSize, error, capacity)
            }
        }.value
        // Un PDF que ya estaba bien comprimido puede salir igual o mayor.
        if options.protection == .keep, result.count >= plain.count { return plain }
        guard let check = try? await PDFEngine(data: result, password: wanted), check.pageSizes == pages.map({ pageSizes[$0] }), !(mode == cq_protect && check.restrictsEditing)
        else { throw PDFError.export("La copia no ha superado la comprobación.") }
        if mode == cq_protect, (try? await PDFEngine(data: result)) != nil { throw PDFError.export("La copia se abre sin contraseña.") }
        return result
    }
}
