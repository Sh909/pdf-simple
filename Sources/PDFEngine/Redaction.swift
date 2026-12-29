import CoreGraphics
import CoreText
import CPDFium
import CQPDF
import Foundation

/// Lo que se censura: unas letras o una zona de la página, en puntos de la vista.
public enum RedactionTarget: Sendable, Equatable {
    case text(TextSpan)
    case area(CGRect)
}

extension PDFEngine {
    /// Quita de verdad lo que hay en una zona (letras, píxeles, trazados, notas y campos) y deja un recuadro negro.
    /// `removedMore`: algún texto no se podía separar y se ha quitado entero.
    public nonisolated func redacting(_ target: RedactionTarget, page: Int) async throws -> (engine: PDFEngine, removedMore: Bool) {
        guard pageSizes.indices.contains(page) else { throw PDFError.page(page) }
        let toPage = try await viewToPage(page: page), frame = CGRect(origin: .zero, size: pageSizes[page])
        let all: [(box: CGRect, core: CGRect)] = switch target {
        case .area(let area): [area.standardized.intersection(frame)].map { ($0, $0) }
        case .text(let span): try await boxes(of: span, page: page)
        }
        let areas = all.filter { !$0.box.isNull && $0.box.width >= 0.5 && $0.box.height >= 0.5 }
        guard !areas.isEmpty else { throw PDFError.edit("Zona no válida.") }

        let zones = areas.map { cq_zone(box: Self.corners($0.box, toPage), core: Self.corners($0.core, toPage)) }
        let before = try await scan(page: page)
        let work = Task.detached(priority: .userInitiated) { [self, texts = Int32(before.texts.count), images = Int32(before.images.count)] in
            var whole: Int32 = 0, isUnsupported = false
            let data = try? output { bytes, size, password, out, outSize, error, capacity in
                let status = cq_redact(bytes, size, password, Int32(page), zones, zones.count, Self.standardWidths, Self.drawAlone,
                                       texts, images, &whole, out, outSize, error, capacity)
                if status == 2 { isUnsupported = true }
                return status
            }
            guard let data else { throw isUnsupported ? PDFError.cannotRedact : PDFError.edit("No se ha podido censurar.") }
            return (data, whole != 0)
        }
        let (data, whole) = try await work.value
        let result = try await PDFEngine(data: data, password: password)
        // Nada de lo elegido se puede seguir leyendo.
        guard result.pageSizes == pageSizes, try await !result.hasText(in: areas.map(\.core), page: page) else { throw PDFError.cannotRedact }
        return (result, whole)
    }

    /// Recuadros de unas letras. Para borrarlas basta con tocar su franja central: así no se van las líneas pegadas.
    private func boxes(of span: TextSpan, page: Int) throws -> [(box: CGRect, core: CGRect)] {
        try withText(page: page) { loaded, text in
            let pageTurns = Int(FPDFPage_GetRotation(loaded))
            return try span.ranges.flatMap { range -> [(box: CGRect, core: CGRect)] in
                guard range.lowerBound >= 0, range.upperBound <= Int(FPDFText_CountChars(text)) else { throw PDFError.edit("El texto ya no está en la página.") }
                var matrix = FS_MATRIX()
                let hasMatrix = range.contains { FPDFText_IsGenerated(text, Int32($0)) == 0 && FPDFText_GetMatrix(text, Int32($0), &matrix) != 0 }
                let turns = hasMatrix ? Int((atan2(Double(matrix.b), Double(matrix.a)) / (.pi / 2)).rounded()) : 0
                let isVertical = (turns + pageTurns) % 2 != 0
                return (0..<max(0, FPDFText_CountRects(text, Int32(range.lowerBound), Int32(range.count)))).compactMap { i in
                    var (l, t, r, b) = (0.0, 0.0, 0.0, 0.0)
                    guard FPDFText_GetRect(text, i, &l, &t, &r, &b) != 0, r > l, t > b else { return nil }
                    let box = toView(CGRect(x: l, y: b, width: r - l, height: t - b), page: loaded, index: page)
                    let core = isVertical ? box.insetBy(dx: 0.25 * box.width, dy: 0) : box.insetBy(dx: 0, dy: 0.25 * box.height)
                    // Un guion es muy bajo: el recuadro tiene al menos un par de puntos.
                    return (box.insetBy(dx: isVertical ? -1 : -0.3, dy: isVertical ? -0.3 : -1), core)
                }
            }
        }
    }

    private func hasText(in areas: [CGRect], page: Int) throws -> Bool {
        try withText(page: page) { loaded, text in
            for i in 0..<max(0, FPDFText_CountChars(text)) where FPDFText_IsGenerated(text, i) != 1 {
                var (l, r, b, t) = (0.0, 0.0, 0.0, 0.0)
                guard let scalar = Unicode.Scalar(FPDFText_GetUnicode(text, i)), !scalar.properties.isWhitespace,
                      FPDFText_GetCharBox(text, i, &l, &r, &b, &t) != 0, r > l, t > b else { continue }
                let box = toView(CGRect(x: l, y: b, width: r - l, height: t - b), page: loaded, index: page)
                if areas.contains(where: { $0.contains(CGPoint(x: box.midX, y: box.midY)) }) { return true }
            }
            return false
        }
    }

    private nonisolated static func corners(_ box: CGRect, _ toPage: CGAffineTransform) -> (Double, Double, Double, Double, Double, Double, Double, Double) {
        let p = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
            .map { $0.applying(toPage) }
        return (p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y, p[3].x, p[3].y)
    }

    /// Anchuras de las fuentes que un PDF puede usar sin decir cuánto miden sus letras.
    private nonisolated static let standardWidths: [Int32] = ["Helvetica", "Helvetica-Bold", "TimesNewRomanPSMT", "TimesNewRomanPS-BoldMT",
                                                             "TimesNewRomanPS-ItalicMT", "TimesNewRomanPS-BoldItalicMT"].flatMap { name -> [Int32] in
        let font = CTFontCreateWithName(name as CFString, 1000, nil)
        return (32...255).map { code in
            guard let text = String(bytes: [UInt8(code)], encoding: .windowsCP1252), text.utf16.count == 1 else { return -1 }
            var letter = Array(text.utf16), glyph: CGGlyph = 0, size = CGSize.zero
            guard CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1) else { return -1 }
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &size, 1)
            return Int32(size.width.rounded())
        }
    }

    /// Lee con el sistema las imágenes que qpdf no sabe abrir (fax, JBIG2, JPEG 2000).
    private nonisolated static let drawAlone: cq_decoder = { bytes, size, width, height, channels, pixels in
        guard let bytes, let pixels, let provider = CGDataProvider(data: Data(bytes: bytes, count: size) as CFData),
              let page = CGPDFDocument(provider)?.page(at: 1) else { return 1 }
        let count = Int(width) * Int(height)
        if channels == 1 {
            guard let context = CGContext(data: pixels, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: Int(width),
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 1 }
            paint(page, in: context)
            return 0
        }
        guard let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: Int(width) * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return 1 }
        paint(page, in: context)
        for i in 0..<count { for k in 0..<3 { pixels[i * 3 + k] = data[i * 4 + k] } }
        return 0
    }
}

private func paint(_ page: CGPDFPage, in context: CGContext) {
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
    context.interpolationQuality = .none
    context.setShouldAntialias(false)
    context.drawPDFPage(page)
}
