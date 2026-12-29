import CoreGraphics
import CoreText
import CQPDF
import Foundation

public enum InkColor: String, Sendable, CaseIterable {
    case red, blue, green, yellow, black

    /// Rojo, verde y azul, de 0 a 1.
    public var values: [Double] {
        switch self {
        case .red: [0.85, 0.12, 0.12]
        case .blue: [0.1, 0.35, 0.85]
        case .green: [0.1, 0.55, 0.2]
        case .yellow: [0.97, 0.75, 0]
        case .black: [0.08, 0.08, 0.1]
        }
    }
}

/// Flecha, línea, forma o trazos a mano, en puntos de la vista.
public struct Drawing: Sendable, Equatable {
    public enum Shape: String, Sendable, CaseIterable { case arrow, line, rectangle, ellipse, freehand }
    public struct Style: Sendable, Equatable {
        public var shape: Shape
        public var color: InkColor
        public var width: CGFloat
        public init(shape: Shape = .arrow, color: InkColor = .red, width: CGFloat = 3) { (self.shape, self.color, self.width) = (shape, color, width) }
    }
    public let style: Style
    /// A mano, los puntos de cada trazo. En lo demás, uno solo con el principio y el final.
    public private(set) var strokes: [[CGPoint]]

    /// `points`: por donde ha pasado el puntero. nil si no llega a dibujar nada. `isRegular`: cuadrado, círculo o ángulos de 45°.
    public init?(_ style: Style, through points: [CGPoint], page: CGRect, isRegular: Bool = false) {
        guard let first = points.first, var last = points.last, !page.isEmpty else { return nil }
        func inside(_ p: CGPoint) -> CGPoint { CGPoint(x: min(max(p.x, page.minX), page.maxX), y: min(max(p.y, page.minY), page.maxY)) }
        self.style = style
        if style.shape == .freehand {
            // Los puntos casi iguales solo ocupan sitio.
            strokes = [points.map(inside).reduce(into: []) { kept, p in if kept.last.map({ hypot($0.x - p.x, $0.y - p.y) >= 0.7 }) ?? true { kept.append(p) } }]
            return
        }
        if isRegular {
            let dx = last.x - first.x, dy = last.y - first.y
            if style.shape == .arrow || style.shape == .line {
                let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * .pi / 4, length = hypot(dx, dy)
                last = CGPoint(x: first.x + length * cos(angle), y: first.y + length * sin(angle))
            } else {
                // Tiene que caber en la página por los dos lados.
                let room = min(dx < 0 ? first.x - page.minX : page.maxX - first.x, dy < 0 ? first.y - page.minY : page.maxY - first.y)
                let side = min(max(abs(dx), abs(dy)), room)
                last = CGPoint(x: first.x + (dx < 0 ? -side : side), y: first.y + (dy < 0 ? -side : side))
            }
        }
        let start = inside(first), end = inside(last)
        guard hypot(end.x - start.x, end.y - start.y) >= 4 else { return nil }
        strokes = [[start, end]]
    }

    /// Trazos seguidos con la misma letra forman un solo dibujo.
    public mutating func append(_ other: Drawing) -> Bool {
        guard style.shape == .freehand, other.style == style else { return false }
        strokes += other.strokes
        return true
    }

    private var box: CGRect {
        let a = strokes[0][0], b = strokes[0][strokes[0].count - 1]
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Triángulo de la punta de la flecha: extremo, lados y centro de su base.
    private var head: (tip: CGPoint, left: CGPoint, right: CGPoint, base: CGPoint)? {
        guard style.shape == .arrow else { return nil }
        let a = strokes[0][0], tip = strokes[0][1], length = hypot(tip.x - a.x, tip.y - a.y)
        let size = min(max(9, style.width * 4), length * 0.7), ux = (tip.x - a.x) / length, uy = (tip.y - a.y) / length
        let base = CGPoint(x: tip.x - ux * size, y: tip.y - uy * size), half = size * 0.42
        return (tip, CGPoint(x: base.x - uy * half, y: base.y + ux * half), CGPoint(x: base.x + uy * half, y: base.y - ux * half), base)
    }

    /// Lo que se recorre con el trazo.
    var line: CGPath {
        let path = CGMutablePath()
        switch style.shape {
        case .arrow, .line:
            path.move(to: strokes[0][0])
            // Entra un poco en la punta, para que no quede una rendija.
            path.addLine(to: head.map { CGPoint(x: $0.base.x + ($0.tip.x - $0.base.x) * 0.1, y: $0.base.y + ($0.tip.y - $0.base.y) * 0.1) } ?? strokes[0][1])
        case .rectangle: path.addRect(box)
        case .ellipse: path.addEllipse(in: box)
        case .freehand: for stroke in strokes { path.addPath(Self.smooth(stroke)) }
        }
        return path
    }

    /// Lo que se rellena.
    var tip: CGPath? {
        guard let head else { return nil }
        let path = CGMutablePath()
        path.addLines(between: [head.tip, head.left, head.right])
        path.closeSubpath()
        return path
    }

    /// Todo lo que ocupa, para enseñarlo relleno mientras se dibuja.
    public var outline: CGPath {
        let path = CGMutablePath()
        path.addPath(line.copy(strokingWithWidth: style.width, lineCap: style.shape == .arrow ? .butt : .round, lineJoin: style.shape == .rectangle ? .miter : .round, miterLimit: 10))
        if let tip { path.addPath(tip) }
        return path
    }

    /// Trazo suave que pasa por los puntos medios.
    public static func smooth(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: first)
        if points.count < 3 { path.addLine(to: CGPoint(x: last.x + 0.01, y: last.y)); return path }
        for (a, b) in zip(points.dropFirst(), points.dropFirst(2)) { path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a) }
        path.addLine(to: last)
        return path
    }
}

/// Texto dentro de un marco, como un sello de caucho. Las letras son dibujos: no dependen de las fuentes de quien lo abra.
/// `letters` es una copia que ya no cambia: se puede pasar entre hilos.
public struct Stamp: @unchecked Sendable, Equatable {
    public let text: String
    /// Segunda línea, más pequeña: la fecha.
    public let detail: String?
    public let color: InkColor
    /// Letras, con el origen arriba a la izquierda, y tamaño con el marco.
    public let letters: CGPath
    public let size: CGSize
    static let border: CGFloat = 2.5
    public var frame: CGPath {
        CGPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: Self.border / 2, dy: Self.border / 2), cornerWidth: 6, cornerHeight: 6, transform: nil)
    }

    public init(_ text: String, detail: String? = nil, color: InkColor) throws {
        self.text = text
        self.detail = detail
        self.color = color
        let main = try Self.outlines(text, size: 22), below = try detail.map { try Self.outlines($0, size: 11) }
        let width = max(main.width, below?.width ?? 0), path = CGMutablePath()
        // Las letras vienen con el origen abajo, sobre su base.
        func add(_ line: (path: CGPath, width: CGFloat), baseline: CGFloat) {
            path.addPath(line.path, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 12 + (width - line.width) / 2, ty: baseline))
        }
        add(main, baseline: 27)
        if let below { add(below, baseline: 43) }
        letters = path.copy() ?? path
        size = CGSize(width: width + 24, height: below == nil ? 38 : 53)
    }

    private static func outlines(_ text: String, size: CGFloat) throws -> (path: CGPath, width: CGFloat) {
        // El sistema elige otra fuente para las letras que esta no tiene.
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        let result = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run), range = CFRange(location: 0, length: 0)
            var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count), letters = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, range, &glyphs)
            CTRunGetPositions(run, range, &places)
            CTRunGetStringIndices(run, range, &letters)
            guard let value = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String], CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID() else { continue }
            let used = value as! CTFont, units = Array(text.utf16)
            for (i, glyph) in glyphs.enumerated() {
                if let path = CTFontCreatePathForGlyph(used, glyph, nil), !path.isEmpty { result.addPath(path, transform: CGAffineTransform(translationX: places[i].x, y: places[i].y)); continue }
                // Un emoji no tiene contorno: mejor avisar que dejar un hueco.
                let unit = units.indices.contains(letters[i]) ? Unicode.Scalar(units[letters[i]]) : nil
                guard let unit, unit.properties.isWhitespace || unit.properties.isDefaultIgnorableCodePoint else { throw PDFError.missingGlyphs }
            }
        }
        guard !result.isEmpty else { throw PDFError.missingGlyphs }
        return (result, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }
}

extension PDFEngine {
    public nonisolated func addingDrawing(_ drawing: Drawing, page: Int) async throws -> PDFEngine {
        let toPage = try await viewToPage(page: page), scale = hypot(toPage.a, toPage.b), width = drawing.style.width * scale
        var line = toPage, content = Self.paint(drawing.style.color)
        guard let path = drawing.line.copy(using: &line) else { throw PDFError.edit("Dibujo no válido.") }
        var box = path.boundingBoxOfPath.insetBy(dx: -width / 2, dy: -width / 2)
        let isRound = drawing.style.shape == .freehand || drawing.style.shape == .line
        content += "\(Self.number(width)) w \(isRound ? "1 J 1 j" : "0 J 0 j")\n" + Self.operators(path) + "S\n"
        if let tip = drawing.tip?.copy(using: &line) {
            content += Self.operators(tip) + "f\n"
            box = box.union(tip.boundingBoxOfPath)
        }
        let kind = switch drawing.style.shape {
        case .arrow: cq_arrow
        case .line: cq_line_shape
        case .rectangle: cq_square
        case .ellipse: cq_circle
        case .freehand: cq_ink
        }
        let hasPoints = ![.rectangle, .ellipse].contains(drawing.style.shape)
        let strokes = hasPoints ? drawing.strokes.map { $0.flatMap { p in let q = p.applying(toPage); return [Double(q.x), Double(q.y)] } } : []
        return try await adding(Int32(kind), content, box: box, strokes: strokes, color: drawing.style.color, width: width, text: nil, page: page)
    }

    /// Pone un sello en un recuadro de la vista, sin deformarlo.
    public nonisolated func addingStamp(_ stamp: Stamp, page: Int, in box: CGRect) async throws -> PDFEngine {
        let scale = min(box.width / stamp.size.width, box.height / stamp.size.height), toPage = try await viewToPage(page: page)
        guard scale > 0 else { throw PDFError.edit("Sello sin tamaño.") }
        let size = CGSize(width: stamp.size.width * scale, height: stamp.size.height * scale)
        let place = CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
        var matrix = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: place.minX, ty: place.minY).concatenating(toPage)
        guard let frame = stamp.frame.copy(using: &matrix), let letters = stamp.letters.copy(using: &matrix) else { throw PDFError.edit("Sello no válido.") }
        let width = Stamp.border * hypot(matrix.a, matrix.b)
        let content = Self.paint(stamp.color) + "\(Self.number(width)) w\n" + Self.operators(frame) + "S\n" + Self.operators(letters) + "f\n"
        return try await adding(Int32(cq_stamp), content, box: place.applying(toPage), strokes: [], color: stamp.color, width: width,
                                text: [stamp.text, stamp.detail].compactMap { $0 }.joined(separator: " "), page: page)
    }

    private nonisolated func adding(_ kind: Int32, _ content: String, box: CGRect, strokes: [[Double]], color: InkColor, width: CGFloat, text: String?, page: Int) async throws -> PDFEngine {
        let points = strokes.flatMap { $0 }, lengths = strokes.map(\.count), c = color.values
        return try await annotating(page: page, adding: 1) { engine, _ in
            try content.withCString { drawing in
                try Self.withOptional(text) { text in
                    try points.withUnsafeBufferPointer { points in
                        try lengths.withUnsafeBufferPointer { lengths in
                            var new = cq_drawing(kind: kind, drawing: drawing, box: (box.minX, box.minY, box.maxX, box.maxY), points: points.baseAddress, lengths: lengths.baseAddress,
                                                 strokes: lengths.count, color: (c[0], c[1], c[2]), width: width, text: text)
                            return try engine.output { bytes, size, password, out, outSize, error, capacity in
                                cq_add_drawing(bytes, size, password, Int32(page), &new, out, outSize, error, capacity)
                            }
                        }
                    }
                }
            }
        }
    }

    private static nonisolated func withOptional<T>(_ text: String?, _ run: (UnsafePointer<CChar>?) throws -> T) rethrows -> T {
        guard let text else { return try run(nil) }
        return try text.withCString { try run($0) }
    }

    private static nonisolated func paint(_ color: InkColor) -> String {
        let c = color.values.map { number(CGFloat($0)) }.joined(separator: " ")
        return "\(c) RG \(c) rg\n"
    }

    private static nonisolated func number(_ value: CGFloat) -> String { String(format: "%.3f", locale: nil, Double(value)) }

    /// Contorno con instrucciones de PDF, que solo tiene curvas de cuatro puntos.
    private static nonisolated func operators(_ path: CGPath) -> String {
        var text = "", last = CGPoint.zero, start = CGPoint.zero
        func write(_ points: [CGPoint], _ name: String) { text += points.map { "\(number($0.x)) \(number($0.y))" }.joined(separator: " ") + " \(name)\n" }
        path.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: write([p[0]], "m"); last = p[0]; start = p[0]
            case .addLineToPoint: write([p[0]], "l"); last = p[0]
            case .addQuadCurveToPoint:
                let a = CGPoint(x: last.x + (p[0].x - last.x) * 2 / 3, y: last.y + (p[0].y - last.y) * 2 / 3)
                let b = CGPoint(x: p[1].x + (p[0].x - p[1].x) * 2 / 3, y: p[1].y + (p[0].y - p[1].y) * 2 / 3)
                write([a, b, p[1]], "c")
                last = p[1]
            case .addCurveToPoint: write([p[0], p[1], p[2]], "c"); last = p[2]
            case .closeSubpath: text += "h\n"; last = start
            @unknown default: break
            }
        }
        return text
    }
}
