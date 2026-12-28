import Foundation

/// Bytes de una versión del documento. Viven en un archivo temporal sin nombre: macOS los lee cuando
/// hacen falta, no ocupan memoria de forma permanente y desaparecen al cerrar, aunque la app falle.
final class DocumentStorage: @unchecked Sendable {
    let pointer: UnsafeMutableRawPointer
    let size: Int
    private let isMapped: Bool

    init(_ data: Data) {
        size = data.count
        if size > 0, let mapped = Self.map(data) {
            pointer = mapped
            isMapped = true
        } else {
            pointer = .allocate(byteCount: max(size, 1), alignment: 16)
            data.copyBytes(to: UnsafeMutableRawBufferPointer(start: pointer, count: size))
            isMapped = false
        }
    }

    deinit { if isMapped { munmap(pointer, size) } else { pointer.deallocate() } }

    private static func map(_ data: Data) -> UnsafeMutableRawPointer? {
        var path = Array((NSTemporaryDirectory() + "pdfsimple.XXXXXX").utf8CString)
        let descriptor = mkstemp(&path)
        guard descriptor >= 0 else { return nil }
        // Sin nombre desde el principio: nadie más puede abrirlo.
        unlink(path)
        defer { close(descriptor) }
        let written = data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        guard written, let address = mmap(nil, data.count, PROT_READ, MAP_PRIVATE, descriptor, 0), address != MAP_FAILED else { return nil }
        return address
    }
}
