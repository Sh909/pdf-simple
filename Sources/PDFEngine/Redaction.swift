import CoreGraphics
import CPDFium
import CQPDF
import Foundation

/// Lo que se censura: unas letras o una zona de la página, en puntos de la vista.
public enum RedactionTarget: Sendable, Equatable {
    case text(TextSpan)
    case area(CGRect)
}

/// Lo que se tapa y, dentro, lo que tiene que tocar una letra para borrarse. Cuatro esquinas seguidas, en puntos de la vista.
private struct RedactionZone {
    let box: [CGPoint], core: [CGPoint]
    init(box: [CGPoint], core: [CGPoint]) { (self.box, self.core) = (box, core) }
    init(_ box: CGRect, core: CGRect) { self.init(box: Self.corners(box), core: Self.corners(core)) }
    static func corners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }
    var bounds: CGRect {
        let x = box.map(\.x), y = box.map(\.y)
        return CGRect(x: x.min() ?? 0, y: y.min() ?? 0, width: (x.max() ?? 0) - (x.min() ?? 0), height: (y.max() ?? 0) - (y.min() ?? 0))
    }
    var isBigEnough: Bool { hypot(box[1].x - box[0].x, box[1].y - box[0].y) >= 0.5 && hypot(box[3].x - box[0].x, box[3].y - box[0].y) >= 0.5 }
    func holds(_ p: CGPoint) -> Bool {
        let sides = (0..<4).map { i in
            let a = core[i], b = core[(i + 1) % 4]
            return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
        }
        return sides.allSatisfy { $0 >= 0 } || sides.allSatisfy { $0 <= 0 }
    }
}
/// Una letra que se ve y su centro, en puntos de la vista.
private struct PlacedLetter { let scalar: Unicode.Scalar, middle: CGPoint, size: CGFloat }

extension PDFEngine {
    /// Quita de verdad lo que hay en una zona (letras, píxeles, trazados, notas y campos) y deja un recuadro negro.
    /// `removedMore`: algún texto no se podía separar y se ha quitado entero.
    public nonisolated func redacting(_ target: RedactionTarget, page: Int) async throws -> (engine: PDFEngine, removedMore: Bool) {
        guard pageSizes.indices.contains(page) else { throw PDFError.page(page) }
        let toPage = try await viewToPage(page: page), frame = CGRect(origin: .zero, size: pageSizes[page])
        var isWider = false
        var areas: [RedactionZone]
        switch target {
        case .area(let area): areas = [area.standardized.intersection(frame)].filter { !$0.isNull }.map { RedactionZone($0, core: $0) }
        case .text(let span): (areas, isWider) = try await zones(of: span, page: page, toView: toPage.inverted())
        }
        // Una lectura pequeña al lado (furigana) diría lo que se ha censurado.
        if case .text = target { areas += try await readings(beside: areas.map(\.bounds), page: page, toPage: toPage).map { box in
            let size = min(box.width, box.height)
            return RedactionZone(box, core: box.insetBy(dx: (box.width > box.height ? 0.1 : 0.25) * size, dy: (box.width > box.height ? 0.25 : 0.1) * size))
        } }
        areas = areas.filter(\.isBigEnough)
        guard !areas.isEmpty else { throw PDFError.edit("Zona no válida.") }

        let zones = areas.map { cq_zone(box: Self.corners($0.box, toPage), core: Self.corners($0.core, toPage)) }
        let chosen: [PlacedLetter] = if case .text(let span) = target { try await placedLetters(page: page, only: span.ranges) } else { [] }
        let before = try await scan(page: page)
        let work = Task.detached(priority: .userInitiated) { [self, texts = Int32(before.texts.count), images = Int32(before.images.count)] in
            var whole: Int32 = 0, isUnsupported = false
            let data = try? output { bytes, size, password, out, outSize, error, capacity in
                let status = cq_redact(bytes, size, password, Int32(page), zones, zones.count, Self.drawAlone,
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
        guard result.pageSizes == pageSizes, try await !result.hasText(in: areas, or: chosen, page: page) else { throw PDFError.cannotRedact }
        return (result, whole || isWider)
    }

    /// Recuadros de unas letras, y si por un texto alternativo se quitan más de las elegidas. Para borrarlas basta con tocar su franja central: así no se van las líneas pegadas.
    private func zones(of span: TextSpan, page: Int, toView place: CGAffineTransform) throws -> (zones: [RedactionZone], isWider: Bool) {
        try withText(page: page) { loaded, text in
            let pageTurns = Int(FPDFPage_GetRotation(loaded)), letters = try self.letters(loaded, text, index: page), count = letters.order?.count ?? Int(FPDFText_CountChars(text))
            guard span.ranges.allSatisfy({ $0.lowerBound >= 0 && $0.upperBound <= count }) else { throw PDFError.edit("El texto ya no está en la página.") }
            var zones: [RedactionZone] = [], straight: [Range<Int>] = []
            var replaced: Set<FPDF_PAGEOBJECTMARK> = [], ranges: [Range<Int>] = []
            let chosen = Set(span.ranges.joined().map(letters.source))
            for range in span.ranges {
                for k in range {
                    let i = letters.source(k)
                    if i >= 0, let mark = FPDFText_GetTextObject(text, i).flatMap(ReplacedText.mark) { replaced.insert(mark); continue }
                    if let last = ranges.last, last.upperBound == k { ranges[ranges.count - 1] = last.lowerBound..<k + 1 } else { ranges.append(k..<k + 1) }
                }
            }
            if !replaced.isEmpty {
                for one in PageLetters.drawn(on: loaded) {
                    guard let mark = ReplacedText.mark(of: one.object), replaced.contains(mark), let p = ReplacedText.corners(of: one.object, in: one.matrix) else { continue }
                    func at(_ side: CGFloat, _ up: CGFloat) -> CGPoint {
                        CGPoint(x: p[0].x + side * (p[1].x - p[0].x) + up * (p[3].x - p[0].x), y: p[0].y + side * (p[1].y - p[0].y) + up * (p[3].y - p[0].y)).applying(place)
                    }
                    func part(_ low: CGFloat, _ high: CGFloat) -> [CGPoint] { [at(0, low), at(1, low), at(1, high), at(0, high)] }
                    zones.append(RedactionZone(box: part(-0.08, 1.08), core: part(0.25, 0.75)))
                }
            }
            let isWider = !replaced.isEmpty && letters.objects.contains { object, own in
                ReplacedText.mark(of: object).map(replaced.contains) == true && own.visible.contains { !chosen.contains($0.index) }
            }
            for range in ranges {
                let (runs, rest) = letters.slanted(range, in: text)
                zones += runs.map { run in
                    RedactionZone(box: run.corners(from: SlantedRun.bottom, to: SlantedRun.top, margin: 0.03).map { $0.applying(place) }, core: run.corners(from: 0.1, to: 0.45).map { $0.applying(place) })
                }
                straight += runs.isEmpty ? [range] : rest
            }
            zones += straight.flatMap { range -> [RedactionZone] in
                var matrix = FS_MATRIX()
                let hasMatrix = range.map(letters.source).contains { $0 >= 0 && FPDFText_IsGenerated(text, $0) == 0 && FPDFText_GetMatrix(text, $0, &matrix) != 0 }
                let turns = hasMatrix ? Int((atan2(Double(matrix.b), Double(matrix.a)) / (.pi / 2)).rounded()) : 0
                return letters.boxes(of: range, in: text).map { part in
                    // Una columna de letras derechas va en perpendicular a ellas.
                    let box = toView(part.box, page: loaded, index: page), isVertical = part.down.map { PageLetters.isTall($0, pageTurns: pageTurns) } ?? ((turns + pageTurns) % 2 != 0)
                    if let down = part.down {
                        // En una columna justificada los huecos de las letras se solapan: cuenta el centro de cada una.
                        let size = isVertical ? box.width : box.height
                        var core = isVertical ? box.insetBy(dx: 0.25 * size, dy: 0.4 * size) : box.insetBy(dx: 0.4 * size, dy: 0.25 * size)
                        for i in range.map(letters.source) where i >= 0 && FPDFText_IsGenerated(text, i) == 0 {
                            var (l, r, b, t) = (0.0, 0.0, 0.0, 0.0)
                            guard let own = letters.cells[i]?.box ?? (FPDFText_GetCharBox(text, i, &l, &r, &b, &t) != 0 ? CGRect(x: l, y: b, width: r - l, height: t - b) : nil) else { continue }
                            let shown = toView(own, page: loaded, index: page), middle = CGPoint(x: shown.midX, y: shown.midY)
                            guard box.contains(middle) else { continue }
                            core = core.union(isVertical ? CGRect(x: core.minX, y: middle.y, width: core.width, height: 0) : CGRect(x: middle.x, y: core.minY, width: 0, height: core.height))
                        }
                        var cover = box.insetBy(dx: -0.3, dy: -0.3)
                        // En un escaneado, la lectura pequeña (furigana) es parte de la imagen: el recuadro cubre también su sitio, a la derecha.
                        if range.map(letters.source).contains(where: { $0 >= 0 && FPDFText_GetTextObject(text, $0).map { FPDFTextObj_GetTextRenderMode($0) == FPDF_TEXTRENDERMODE_INVISIBLE } == true }) {
                            let width = 0.5 * min(part.box.width, part.box.height), length = hypot(down.dx, down.dy)
                            if length > 0 { cover = cover.union(toView(part.box.offsetBy(dx: -down.dy / length * width, dy: down.dx / length * width), page: loaded, index: page)) }
                        }
                        return RedactionZone(cover, core: core)
                    }
                    let core = isVertical ? box.insetBy(dx: 0.25 * box.width, dy: 0) : box.insetBy(dx: 0, dy: 0.25 * box.height)
                    // Un guion es muy bajo: el recuadro tiene al menos un par de puntos.
                    return RedactionZone(box.insetBy(dx: isVertical ? -1 : -0.3, dy: isVertical ? -0.3 : -1), core: core)
                }
            }
            return (zones, isWider)
        }
    }

    /// Las lecturas en kana escritas en pequeño junto a unos textos: a la derecha de una columna o encima de una línea.
    private func readings(beside boxes: [CGRect], page: Int, toPage: CGAffineTransform) throws -> [CGRect] {
        func isReading(_ text: String) -> Bool {
            let letters = text.unicodeScalars.filter { !$0.properties.isWhitespace }
            return !letters.isEmpty && letters.allSatisfy { (0x3041...0x30FF).contains($0.value) }
        }
        func bounds(_ line: [TextFragment]) -> CGRect { line.dropFirst().reduce(line[0].bounds) { $0.union($1.bounds) } }
        let lines = LineGrouping.lines(try scan(page: page, openingGroups: true).texts), toView = toPage.inverted()
        return lines.filter { isReading(LineGrouping.text(of: $0)) }.filter { small in
            let own = small[0], shown = bounds(small)
            return lines.contains { line in
                let big = LineGrouping.main(line), rise = own.baseline - big.baseline
                guard own.size < 0.7 * big.size, own.isVertical == big.isVertical, abs(own.angle - big.angle) < 0.05, rise > 0.3 * big.size, rise < 1.3 * big.size else { return false }
                let place = bounds(line), dx = cos(big.angle) * toView.a + sin(big.angle) * toView.c, dy = cos(big.angle) * toView.b + sin(big.angle) * toView.d
                let isTall = abs(dy) > abs(dx), unit = hypot(toView.a, toView.b) * own.size
                return boxes.contains { box in
                    // De esta línea y a su altura.
                    guard isTall ? abs(box.midX - place.midX) < 0.4 * box.width : abs(box.midY - place.midY) < 0.4 * box.height, box.intersects(place) else { return false }
                    return (isTall ? min(box.maxY, shown.maxY) - max(box.minY, shown.minY) : min(box.maxX, shown.maxX) - max(box.minX, shown.minX)) > 0.3 * unit
                }
            }
        }.map(bounds)
    }

    /// Las letras que se ven en la página, o solo las de unos tramos.
    private func placedLetters(page: Int, only ranges: [Range<Int>]? = nil) throws -> [PlacedLetter] {
        let toView = try viewToPage(page: page).inverted()
        return try withText(page: page) { loaded, text in
            let count = max(0, FPDFText_CountChars(text)), letters = try self.letters(loaded, text, index: page)
            let places = ranges.map { $0.flatMap { $0 }.map(letters.source) } ?? Array(0..<count)
            return places.compactMap { i in
                var (l, r, b, t) = (0.0, 0.0, 0.0, 0.0)
                guard i >= 0, i < count, FPDFText_IsGenerated(text, i) != 1, let scalar = Unicode.Scalar(FPDFText_GetUnicode(text, i)), !scalar.properties.isWhitespace,
                      FPDFText_GetCharBox(text, i, &l, &r, &b, &t) != 0, r > l, t > b else { return nil }
                // El sitio que da PDFium para un texto alternativo inclinado puede caer encima de otra línea.
                if let object = FPDFText_GetTextObject(text, i), letters.replaced[object] != nil, let own = letters.slantedLetter(i, in: text) {
                    let p = own.corners(from: 0.3, to: 0.3), middle = CGPoint(x: (p[0].x + p[1].x) / 2, y: (p[0].y + p[1].y) / 2)
                    return PlacedLetter(scalar: scalar, middle: middle.applying(toView), size: hypot(own.up.dx, own.up.dy))
                }
                let box = self.toView(CGRect(x: l, y: b, width: r - l, height: t - b), page: loaded, index: page)
                return PlacedLetter(scalar: scalar, middle: CGPoint(x: box.midX, y: box.midY), size: max(box.width, box.height))
            }
        }
    }

    /// ¿Queda alguna letra en las zonas, o alguna de las elegidas en su mismo sitio?
    private func hasText(in zones: [RedactionZone], or chosen: [PlacedLetter], page: Int) throws -> Bool {
        let chosen = Dictionary(grouping: chosen, by: \.scalar)
        return try placedLetters(page: page).contains { letter in
            zones.contains { $0.holds(letter.middle) }
                || chosen[letter.scalar]?.contains { hypot($0.middle.x - letter.middle.x, $0.middle.y - letter.middle.y) < 0.05 * letter.size } == true
        }
    }

    private nonisolated static func corners(_ zone: [CGPoint], _ toPage: CGAffineTransform) -> (Double, Double, Double, Double, Double, Double, Double, Double) {
        let p = zone.map { $0.applying(toPage) }
        return (p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y, p[3].x, p[3].y)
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
