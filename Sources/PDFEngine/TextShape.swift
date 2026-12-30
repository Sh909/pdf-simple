import CoreGraphics
import CPDFium

/// La zona que ocupa un texto en la vista: un rectángulo o, si la línea está inclinada, uno inclinado como ella.
public struct TextShape: Sendable, Equatable {
    /// Según se lee: arriba izquierda, arriba derecha, abajo derecha y abajo izquierda.
    public let corners: [CGPoint]
    public let bounds: CGRect
    public let isSlanted: Bool

    public init(_ box: CGRect) {
        corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
        (bounds, isSlanted) = (box, false)
    }
    init(slanted corners: [CGPoint]) {
        let x = corners.map(\.x), y = corners.map(\.y), left = x.min() ?? 0, top = y.min() ?? 0
        bounds = CGRect(x: left, y: top, width: (x.max() ?? 0) - left, height: (y.max() ?? 0) - top)
        (self.corners, isSlanted) = (corners, true)
    }

    private func moved(_ change: (CGPoint) -> CGPoint) -> TextShape { TextShape(slanted: corners.map(change)) }
    public func offset(dx: CGFloat, dy: CGFloat) -> TextShape {
        isSlanted ? moved { CGPoint(x: $0.x + dx, y: $0.y + dy) } : TextShape(bounds.offsetBy(dx: dx, dy: dy))
    }
    /// Direcciones de la línea y hacia abajo, de longitud 1.
    private var axes: (along: CGVector, down: CGVector) {
        func unit(_ a: CGPoint, _ b: CGPoint) -> CGVector {
            let length = max(hypot(b.x - a.x, b.y - a.y), 1e-6)
            return CGVector(dx: (b.x - a.x) / length, dy: (b.y - a.y) / length)
        }
        return (unit(corners[0], corners[1]), unit(corners[0], corners[3]))
    }
    /// Con un margen a los lados y otro arriba y abajo.
    public func grown(_ side: CGFloat, _ height: CGFloat) -> TextShape {
        guard isSlanted else { return TextShape(bounds.insetBy(dx: -side, dy: -height)) }
        let (along, down) = axes, signs: [(CGFloat, CGFloat)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        return TextShape(slanted: zip(corners, signs).map { p, s in
            CGPoint(x: p.x + s.0 * side * along.dx + s.1 * height * down.dx, y: p.y + s.0 * side * along.dy + s.1 * height * down.dy)
        })
    }
    /// Una raya de un punto a una altura del texto: 0 es arriba y 1, abajo.
    public func line(at place: CGFloat) -> TextShape {
        guard isSlanted else { return TextShape(CGRect(x: bounds.minX, y: bounds.minY + place * bounds.height, width: bounds.width, height: 1)) }
        let down = axes.down
        func at(_ top: CGPoint, _ bottom: CGPoint, _ more: CGFloat) -> CGPoint {
            CGPoint(x: top.x + (bottom.x - top.x) * place + more * down.dx, y: top.y + (bottom.y - top.y) * place + more * down.dy)
        }
        return TextShape(slanted: [at(corners[0], corners[3], 0), at(corners[1], corners[2], 0), at(corners[1], corners[2], 1), at(corners[0], corners[3], 1)])
    }
    public func contains(_ p: CGPoint) -> Bool { isSlanted ? path.contains(p) : bounds.contains(p) }
    public var path: CGPath {
        let path = CGMutablePath()
        path.addLines(between: corners)
        path.closeSubpath()
        return path
    }
}

extension SlantedRun {
    /// La altura de las letras: lo que se marca y se enseña.
    func shape(toView: CGAffineTransform) -> TextShape {
        let p = corners(from: -0.2, to: 0.75).map { $0.applying(toView) }
        return TextShape(slanted: [p[3], p[2], p[1], p[0]])
    }

    /// Un solo tramo con todos: los trozos de una línea pueden ir por separado y con letras de varios tamaños.
    static func joined(_ runs: [SlantedRun]) -> SlantedRun? {
        guard var all = runs.max(by: { hypot($0.up.dx, $0.up.dy) < hypot($1.up.dx, $1.up.dy) }) else { return nil }
        var low: CGFloat = 0, high = all.end
        for run in runs {
            for x in [0, run.end] {
                let p = CGPoint(x: run.start.x + x * run.along.dx, y: run.start.y + x * run.along.dy)
                guard let place = place(of: p, from: all.start, all.along, all.up) else { continue }
                (low, high) = (min(low, place.x), max(high, place.x))
            }
        }
        all.start = CGPoint(x: all.start.x + low * all.along.dx, y: all.start.y + low * all.along.dy)
        all.end = high - low
        return all
    }
}

extension PDFEngine {
    /// La zona de cada resultado, en puntos de la página: una por línea.
    public func shapes(of matches: [PageText.Match], page index: Int) throws -> [[TextShape]] {
        let place = try viewToPage(page: index).inverted()
        return try withText(page: index) { page, text in
            let letters = try self.letters(page, text, index: index)
            return matches.map { match in
                let (runs, rest) = letters.slanted(match, in: text)
                return runs.map { $0.shape(toView: place) }
                    + (runs.isEmpty ? [match] : rest).flatMap { letters.boxes(of: $0, in: text).map { TextShape(toView($0.box, page: page, index: index)) } }
            }
        }
    }
    public func boxes(of matches: [PageText.Match], page index: Int) throws -> [[CGRect]] { try shapes(of: matches, page: index).map { $0.map(\.bounds) } }
}
