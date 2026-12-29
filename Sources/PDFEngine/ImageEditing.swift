import CoreGraphics
import CPDFium
import CQPDF
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Imagen PNG o JPEG lista para incrustarse en un PDF.
public struct NewImage: Sendable {
    let data: Data
    let width: Int, height: Int
    let components: Int
    let isJPEG: Bool
    let profile: Data
    /// Transparencia, un byte por píxel. Vacía si la imagen es opaca.
    let alpha: Data
    /// Orientación EXIF (1...8). Las fotos del móvil suelen guardarse giradas.
    let orientation: Int
    /// Tamaño tal como se ve, con la orientación aplicada.
    var size: CGSize { orientation > 4 ? CGSize(width: height, height: width) : CGSize(width: width, height: height) }

    static let maxPixels: CGFloat = 25_000_000

    public init(data file: Data) throws {
        guard let source = CGImageSourceCreateWithData(file as CFData, nil), let name = CGImageSourceGetType(source) as String?,
              let type = UTType(name), type == .png || type == .jpeg,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > 0, image.height > 0
        else { throw PDFError.unreadableImage }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let tag = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        orientation = (1...8).contains(tag) ? tag : 1

        // Un JPEG normal se incrusta sin volver a comprimirlo.
        let model = image.colorSpace?.model
        if type == .jpeg, model == .rgb || model == .monochrome, image.bitsPerComponent == 8, let clean = Self.withoutMetadata(file) {
            (self.data, width, height, components, isJPEG) = (clean, image.width, image.height, model == .rgb ? 3 : 1, true)
            profile = image.colorSpace?.copyICCData() as Data? ?? Data()
            alpha = Data()
            return
        }

        let scale = min(1, (Self.maxPixels / (CGFloat(image.width) * CGFloat(image.height))).squareRoot())
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw PDFError.unreadableImage }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { throw PDFError.unreadableImage }
        let count = width * height
        var colors = Data(count: count * 3), opacity = Data(count: count), isOpaque = true
        colors.withUnsafeMutableBytes { (rgb: UnsafeMutableRawBufferPointer) in
            opacity.withUnsafeMutableBytes { (mask: UnsafeMutableRawBufferPointer) in
                for i in 0..<count {
                    let a = Int(pixels[i * 4 + 3])
                    mask[i] = UInt8(a)
                    if a < 255 { isOpaque = false }
                    // CoreGraphics multiplica el color por la opacidad; el PDF lo guarda por separado.
                    for k in 0..<3 where a > 0 { rgb[i * 3 + k] = UInt8(min(255, (Int(pixels[i * 4 + k]) * 255 + a / 2) / a)) }
                }
            }
        }
        (self.data, self.width, self.height, components, isJPEG) = (colors, width, height, 3, false)
        profile = space.copyICCData() as Data? ?? Data()
        alpha = isOpaque ? Data() : opacity
    }

    /// Quita del JPEG los datos que no son imagen (lugar de la foto, cámara, comentarios). Conserva el perfil de color y la marca de Adobe.
    static func withoutMetadata(_ file: Data) -> Data? {
        let bytes = [UInt8](file)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var result: [UInt8] = [0xFF, 0xD8], i = 2
        while i + 3 < bytes.count {
            guard bytes[i] == 0xFF else { return nil }
            let marker = bytes[i + 1]
            if marker == 0xFF { i += 1; continue }
            if marker == 0xDA {
                // Detrás de la imagen puede haber otra (vista previa, mapa HDR): se corta en su final.
                guard let end = imageEnd(bytes, from: i) else { return nil }
                return Data(result + bytes[i..<end])
            }
            let length = Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            guard length >= 2, i + 2 + length <= bytes.count else { return nil }
            let isMetadata = marker == 0xFE || ((0xE1...0xEF).contains(marker) && marker != 0xE2 && marker != 0xEE)
            if !isMetadata { result += bytes[i..<(i + 2 + length)] }
            i += 2 + length
        }
        return nil
    }

    /// Posición tras el marcador de fin. Los JPEG progresivos tienen varios tramos de datos.
    private static func imageEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var i = start
        while i + 1 < bytes.count {
            guard bytes[i] == 0xFF, bytes[i + 1] != 0, bytes[i + 1] != 0xFF, !(0xD0...0xD7).contains(bytes[i + 1]) else { i += 1; continue }
            if bytes[i + 1] == 0xD9 { return i + 2 }
            guard i + 3 < bytes.count else { return nil }
            i += 2 + (Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]))
        }
        return nil
    }

    /// Tamaño para una imagen recién añadida: como mucho, media página y un punto por píxel.
    public func initialBox(around center: CGPoint, page: CGSize) -> CGRect {
        let scale = min(1, page.width / 2 / size.width, page.height / 2 / size.height)
        let w = max(8, size.width * scale), h = max(8, size.height * scale)
        return CGRect(x: min(max(center.x - w / 2, 0), max(0, page.width - w)), y: min(max(center.y - h / 2, 0), max(0, page.height - h)), width: w, height: h)
    }

    /// Sitio para una firma: 150 puntos de ancho como mucho, centrada en un punto.
    public func signatureBox(around center: CGPoint, page: CGSize) -> CGRect {
        let scale = min(150, page.width / 2) / size.width, low = min(scale, 90 / size.height)
        let w = max(8, size.width * low), h = max(8, size.height * low)
        return CGRect(x: min(max(center.x - w / 2, 0), max(0, page.width - w)), y: min(max(center.y - h / 2, 0), max(0, page.height - h)), width: w, height: h)
    }

    /// Mayor rectángulo con la proporción de la imagen que cabe centrado en otro.
    func fitted(in box: CGRect) -> CGRect {
        let scale = min(box.width / size.width, box.height / size.height), fit = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: box.midX - fit.width / 2, y: box.midY - fit.height / 2, width: fit.width, height: fit.height)
    }

    /// Transformación del cuadrado unidad al rectángulo de la vista, en coordenadas del PDF.
    func matrix(in box: CGRect, toPage: CGAffineTransform) -> [Double] {
        let c = corners(in: box).map { $0.applying(toPage) }
        return [c[1].x - c[0].x, c[1].y - c[0].y, c[2].x - c[0].x, c[2].y - c[0].y, c[0].x, c[0].y].map(Double.init)
    }

    func withC<T>(_ body: (UnsafePointer<cq_new_image>) throws -> T) throws -> T {
        try data.withUnsafeBytes { data in try alpha.withUnsafeBytes { alpha in try profile.withUnsafeBytes { profile in
            var new = cq_new_image(
                data: data.bindMemory(to: UInt8.self).baseAddress, size: data.count, width: Int32(width), height: Int32(height),
                components: Int32(components), jpeg: isJPEG ? 1 : 0,
                icc: profile.bindMemory(to: UInt8.self).baseAddress, iccSize: profile.count,
                alpha: alpha.bindMemory(to: UInt8.self).baseAddress, alphaSize: alpha.count)
            return try body(&new)
        } } }
    }

    /// Esquinas inferior izquierda, inferior derecha y superior izquierda de los datos guardados, colocados en un rectángulo de la vista.
    func corners(in box: CGRect) -> [CGPoint] {
        // Lado de la vista donde quedan la primera fila y la primera columna.
        let flipsX = [2, 3, 6, 7].contains(orientation), flipsY = [3, 4, 7, 8].contains(orientation)
        return [(0.0, 1.0), (1, 1), (0, 0)].map { column, row in
            var (x, y) = orientation > 4 ? (row, column) : (column, row)
            if flipsX { x = 1 - x }
            if flipsY { y = 1 - y }
            return CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height)
        }
    }
}

extension PDFEngine {
    /// Mueve y cambia de tamaño una imagen: lo que ocupaba `element.bounds` pasa a ocupar `target`.
    public nonisolated func moving(_ element: PageElement, page: Int, to target: CGRect) async throws -> PDFEngine {
        let (before, index) = try await image(element, page: page), old = element.bounds
        guard target.width >= 1, target.height >= 1, old.width > 0, old.height > 0 else { throw PDFError.edit("Tamaño no válido.") }
        let view = CGAffineTransform(translationX: -old.minX, y: -old.minY)
            .concatenating(CGAffineTransform(scaleX: target.width / old.width, y: target.height / old.height))
            .concatenating(CGAffineTransform(translationX: target.minX, y: target.minY))
        // La misma transformación, en coordenadas del PDF.
        let toPage = try await viewToPage(page: page)
        var matrix = toPage.inverted().concatenating(view).concatenating(toPage)
        // Las páginas solo giran en ángulo recto: cualquier otra cosa son restos de redondeo, que emborronan la imagen.
        (matrix.b, matrix.c) = (0, 0)
        if abs(matrix.a - 1) < 1e-6 { matrix.a = 1 }
        if abs(matrix.d - 1) < 1e-6 { matrix.d = 1 }
        return try await changingImage(page: page, before: before, index: index, expected: before.images[index].applying(view)) {
            [values = Self.values(matrix)] engine in
            try engine.output { bytes, size, password, out, outSize, error, capacity in
                cq_move_image(bytes, size, password, Int32(page), Int32(index), values, Int32(before.texts), Int32(before.images.count),
                              out, outSize, error, capacity)
            }
        }
    }

    /// Cambia una imagen por otra. La nueva conserva su proporción y queda centrada en el hueco de la anterior.
    public nonisolated func replacingImage(_ element: PageElement, page: Int, with image: NewImage) async throws -> PDFEngine {
        try await deletingHiddenTexts(over: element, page: page).replacingOnlyImage(element, page: page, with: image)
    }

    private nonisolated func replacingOnlyImage(_ element: PageElement, page: Int, with image: NewImage) async throws -> PDFEngine {
        let (before, index) = try await self.image(element, page: page)
        let target = image.fitted(in: element.bounds), values = image.matrix(in: target, toPage: try await viewToPage(page: page))
        return try await changingImage(page: page, before: before, index: index, expected: target) { engine in
            try image.withC { new in
                try engine.output { bytes, size, password, out, outSize, error, capacity in
                    cq_replace_image(bytes, size, password, Int32(page), Int32(index), values, new, Int32(before.texts), Int32(before.images.count),
                                     out, outSize, error, capacity)
                }
            }
        }
    }

    /// Añade una imagen encima de lo que hay, dentro de `box` y sin deformarla.
    public nonisolated func addingImage(_ image: NewImage, page: Int, in box: CGRect) async throws -> PDFEngine {
        guard pageSizes.indices.contains(page), box.width >= 1, box.height >= 1 else { throw PDFError.edit("Tamaño no válido.") }
        let seen = try await scan(page: page), target = image.fitted(in: box)
        let values = image.matrix(in: target, toPage: try await viewToPage(page: page))
        // La nueva es la última de la página.
        let before: Seen = (seen.texts.count, seen.images)
        return try await changingImage(page: page, before: (before.texts, before.images + [target]), index: before.images.count, expected: target) { engine in
            try image.withC { new in
                try engine.output { bytes, size, password, out, outSize, error, capacity in
                    cq_add_image(bytes, size, password, Int32(page), values, new, Int32(before.texts), Int32(before.images.count),
                                 out, outSize, error, capacity)
                }
            }
        }
    }

    private typealias Seen = (texts: Int, images: [CGRect])

    private nonisolated func image(_ element: PageElement, page: Int) async throws -> (before: Seen, index: Int) {
        guard element.kind == .image, element.isEditable, let index = element.objects.first else { throw PDFError.edit("No es una imagen editable.") }
        let seen = try await scan(page: page)
        guard seen.images.indices.contains(index), seen.images[index].insetBy(dx: -0.1, dy: -0.1).contains(element.bounds)
        else { throw PDFError.edit("La imagen ya no está en la página.") }
        return ((seen.texts.count, seen.images), index)
    }

    private nonisolated func changingImage(page: Int, before: Seen, index: Int, expected: CGRect,
                                           _ change: @escaping @Sendable (PDFEngine) throws -> Data) async throws -> PDFEngine {
        let data = try await Task.detached(priority: .userInitiated) { [self] in try change(self) }.value
        let result = try await PDFEngine(data: data, password: password), after = try await result.scan(page: page)
        func isClose(_ a: CGRect, _ b: CGRect, _ margin: CGFloat) -> Bool {
            abs(a.minX - b.minX) < margin && abs(a.minY - b.minY) < margin && abs(a.maxX - b.maxX) < margin && abs(a.maxY - b.maxY) < margin
        }
        // La imagen está donde se ha pedido y las demás no se han movido.
        guard result.pageSizes == pageSizes, after.texts.count == before.texts, after.images.count == before.images.count,
              zip(after.images, before.images).enumerated().allSatisfy({ i, pair in
                  i == index ? isClose(pair.0, expected, 1) : isClose(pair.0, pair.1, 0.05)
              })
        else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        return result
    }

    static nonisolated func values(_ m: CGAffineTransform) -> [Double] { [m.a, m.b, m.c, m.d, m.tx, m.ty].map(Double.init) }

    /// De puntos de la vista a coordenadas del PDF, con la rotación y los márgenes de la página.
    func viewToPage(page index: Int) throws -> CGAffineTransform {
        guard pageSizes.indices.contains(index), let page = FPDF_LoadPage(document, Int32(index)) else { throw PDFError.page(index) }
        defer { FPDF_ClosePage(page) }
        let size = pageSizes[index], precision = Self.precision(for: size)
        let width = Int32((size.width * precision).rounded()), height = Int32((size.height * precision).rounded())
        func point(_ x: Int32, _ y: Int32) -> CGPoint {
            var px = 0.0, py = 0.0
            FPDF_DeviceToPage(page, 0, 0, width, height, 0, x, y, &px, &py)
            return CGPoint(x: px, y: py)
        }
        let o = point(0, 0), x = point(width, 0), y = point(0, height)
        func clean(_ value: CGFloat) -> CGFloat { abs(value) < 1e-4 ? 0 : value }
        return CGAffineTransform(a: clean((x.x - o.x) / size.width), b: clean((x.y - o.y) / size.width),
                                 c: clean((y.x - o.x) / size.height), d: clean((y.y - o.y) / size.height), tx: o.x, ty: o.y)
    }
}
