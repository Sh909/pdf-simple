import CoreGraphics
import PDFEngine

/// Dónde se abre el campo para cambiar un texto inclinado: sobre su línea y girado como ella.
struct WritingLine: Equatable {
    /// Centro del lado por el que se empieza a escribir.
    let start: CGPoint
    /// En radianes, en el sentido de las agujas del reloj. Nunca boca abajo: así se lee lo que se escribe.
    let angle: CGFloat
    let length: CGFloat, height: CGFloat

    init?(_ shapes: [TextShape], map: (CGPoint) -> CGPoint = { $0 }) {
        guard let shape = shapes.first, shape.isSlanted else { return nil }
        let p = shape.corners.map(map)
        func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        var ends = (middle(p[0], p[3]), middle(p[1], p[2]))
        if ends.1.x < ends.0.x { ends = (ends.1, ends.0) }
        start = ends.0
        angle = atan2(ends.1.y - ends.0.y, ends.1.x - ends.0.x)
        length = hypot(ends.1.x - ends.0.x, ends.1.y - ends.0.y)
        height = hypot(p[3].x - p[0].x, p[3].y - p[0].y)
    }

    /// Centro de un campo de esa anchura que empieza un poco antes que la línea.
    func center(width: CGFloat, before margin: CGFloat) -> CGPoint {
        CGPoint(x: start.x + (width / 2 - margin) * cos(angle), y: start.y + (width / 2 - margin) * sin(angle))
    }

    /// Cuánto se puede avanzar desde el principio sin salir de una zona.
    func room(in area: CGRect) -> CGFloat {
        let x = cos(angle) > 0.001 ? (area.maxX - start.x) / cos(angle) : .infinity
        let y = sin(angle) > 0.001 ? (area.maxY - start.y) / sin(angle) : sin(angle) < -0.001 ? (area.minY - start.y) / sin(angle) : .infinity
        return max(min(x, y), 0)
    }
}
