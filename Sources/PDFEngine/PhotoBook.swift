import CoreGraphics
import CQPDF
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Tamaño de las páginas de un PDF hecho con fotos.
public enum PhotoPaper: String, CaseIterable, Sendable {
    case a4, letter
    /// La página mide lo mismo que la foto.
    case photo

    /// Lado largo de la página cuando se adapta a la foto: el de un A4.
    static let longSide: CGFloat = 842

    /// Página para una foto. El papel se pone vertical o apaisado, como ella.
    func page(for photo: CGSize) -> CGSize {
        let paper: CGSize
        switch self {
        case .a4: paper = CGSize(width: 595.276, height: 841.89)
        case .letter: paper = CGSize(width: 612, height: 792)
        case .photo:
            let scale = min(1, Self.longSide / max(photo.width, photo.height))
            // Un PDF no admite páginas de menos de 3 puntos.
            return CGSize(width: max(3, photo.width * scale), height: max(3, photo.height * scale))
        }
        return photo.width > photo.height ? CGSize(width: paper.height, height: paper.width) : paper
    }
}

extension NewImage {
    /// Lee una foto en cualquier formato del sistema. Un PDF solo admite JPEG y píxeles sueltos: las demás (HEIC, TIFF, WebP…) se convierten.
    public init(photo file: Data) throws { try self.init(data: Self.compatible(file)) }

    /// PNG y JPEG quedan como están; lo demás pasa a JPEG o, si tiene transparencia, a PNG. Conserva la orientación.
    public static func compatible(_ data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let name = CGImageSourceGetType(source) as String?,
              let type = UTType(name), type != .png, type != .jpeg else { return data }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let target: UTType = properties?[kCGImagePropertyHasAlpha] as? Bool == true ? .png : .jpeg
        let result = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(result, target.identifier as CFString, 1, nil) else { return data }
        CGImageDestinationAddImageFromSource(writer, source, 0, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(writer) ? result as Data : data
    }
}

/// PDF nuevo con una foto por página. Solo se guarda cada foto ya comprimida.
public actor PhotoBook {
    /// qpdf no comparte nada entre documentos, y el actor hace que cada uno se use desde un solo sitio a la vez.
    private final class Handle: @unchecked Sendable {
        let book: OpaquePointer
        init() throws {
            guard let book = cq_book_new() else { throw PDFError.edit("qpdf no ha podido crear el PDF.") }
            self.book = book
        }
        deinit { cq_book_free(book) }
    }

    private let handle: Handle, paper: PhotoPaper
    private var sizes: [CGSize] = [], boxes: [CGRect] = []

    public init(paper: PhotoPaper) throws {
        self.paper = paper
        handle = try Handle()
    }

    /// Añade una página con la foto derecha, centrada, entera y sin deformar.
    public func add(_ file: Data) throws {
        let image = try NewImage(photo: file), page = paper.page(for: image.size)
        let box = image.fitted(in: CGRect(origin: .zero, size: page))
        // El PDF cuenta desde abajo.
        let values = image.matrix(in: box, toPage: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: page.height))
        try image.withC { new in
            try Self.check { cq_book_add(handle.book, new, values, page.width, page.height, $0, $1) }
        }
        sizes.append(page)
        boxes.append(box)
    }

    /// Termina el PDF, lo abre y comprueba que cada foto está en su página.
    public func finish() async throws -> PDFEngine {
        guard !sizes.isEmpty else { throw PDFError.noPages }
        let result = try await PDFEngine(data: Self.write(handle))
        func isClose(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.1 }
        guard result.pageSizes.count == sizes.count, zip(result.pageSizes, sizes).allSatisfy({ isClose($0.width, $1.width) && isClose($0.height, $1.height) })
        else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        for (page, box) in boxes.enumerated() {
            let seen = try await result.scan(page: page)
            guard seen.texts.isEmpty, seen.images.count == 1, let image = seen.images.first,
                  isClose(image.minX, box.minX), isClose(image.minY, box.minY), isClose(image.maxX, box.maxX), isClose(image.maxY, box.maxY)
            else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        }
        return result
    }

    private static func write(_ handle: Handle) throws -> Data {
        var out: UnsafeMutablePointer<UInt8>?, size = 0
        try check { cq_book_write(handle.book, &out, &size, $0, $1) }
        guard let out else { throw PDFError.edit("qpdf no ha devuelto nada.") }
        return Data(bytesNoCopy: out, count: size, deallocator: .custom { pointer, _ in cq_free(pointer.assumingMemoryBound(to: UInt8.self)) })
    }

    private static func check(_ call: (UnsafeMutablePointer<CChar>, Int) -> Int32) throws {
        var message = [CChar](repeating: 0, count: 256)
        let status = message.withUnsafeMutableBufferPointer { buffer in buffer.baseAddress.map { call($0, buffer.count) } ?? 1 }
        guard status == 0 else { throw PDFError.edit(message.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } ?? "" }) }
    }
}
