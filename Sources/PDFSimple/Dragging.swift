import CoreGraphics
import Foundation
import PDFEngine

extension PageElement {
    var isMovable: Bool {
        switch kind {
        case .text, .image: isEditable
        case .annotation(let annotation): annotation.isMovable
        case .group: false
        }
    }
    var isResizable: Bool {
        switch kind {
        case .image: isEditable
        case .annotation(let annotation): annotation.isResizable
        case .text, .group: false
        }
    }
    /// Un texto inclinado solo responde sobre su línea.
    func touches(_ point: CGPoint, margin: CGFloat) -> Bool {
        outline.contains(where: \.isSlanted) ? outline.contains { $0.grown(margin, margin).contains(point) } : bounds.insetBy(dx: -margin, dy: -margin).contains(point)
    }
}
extension CGContext {
    func fill(_ shape: TextShape) {
        if shape.isSlanted { addPath(shape.path); fillPath() } else { fill(shape.bounds) }
    }
}
extension CGRect {
    var area: CGFloat { width * height }
}

/// Texto, imagen o anotación que se está moviendo o cambia de tamaño.
struct Drag {
    enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }
        func point(in box: CGRect) -> CGPoint { CGPoint(x: isLeft ? box.minX : box.maxX, y: isTop ? box.minY : box.maxY) }
    }
    let element: PageElement
    /// Esquina de la que se tira; sin ella, se mueve entera.
    let corner: Corner?
    let start: CGPoint
    var target: CGRect
    var hasMoved = false
    var isApplying = false
    var isFromKeyboard = false

    /// Lo que se señala mientras se arrastra: sigue la línea de un texto inclinado.
    var outline: [TextShape] {
        guard corner == nil, element.outline.contains(where: \.isSlanted) else { return [TextShape(target)] }
        return element.outline.map { $0.offset(dx: target.minX - element.bounds.minX, dy: target.minY - element.bounds.minY) }
    }

    static let minSide: CGFloat = 8

    /// Al cambiar de tamaño se mantiene la proporción, salvo si `freely`. Siempre queda una parte dentro de la página.
    mutating func update(to point: CGPoint, page: CGRect, freely: Bool) {
        let old = element.bounds, dx = point.x - start.x, dy = point.y - start.y
        guard let corner else {
            let margin = min(Self.minSide, old.width, old.height)
            target = old.offsetBy(dx: min(max(dx, page.minX + margin - old.maxX), page.maxX - margin - old.minX),
                                  dy: min(max(dy, page.minY + margin - old.maxY), page.maxY - margin - old.minY))
            return
        }
        var sx = (old.width + (corner.isLeft ? -dx : dx)) / old.width, sy = (old.height + (corner.isTop ? -dy : dy)) / old.height
        let smallest = (x: min(1, Self.minSide / old.width), y: min(1, Self.minSide / old.height))
        // Un dibujo se deformaría, y su línea con él.
        if freely, element.kind == .image { (sx, sy) = (max(sx, smallest.x), max(sy, smallest.y)) } else {
            sx = max((sx + sy) / 2, smallest.x, smallest.y)
            sy = sx
        }
        let size = CGSize(width: old.width * sx, height: old.height * sy)
        target = CGRect(x: corner.isLeft ? old.maxX - size.width : old.minX, y: corner.isTop ? old.maxY - size.height : old.minY,
                        width: size.width, height: size.height)
    }
}

extension NewText.Style {
    /// Para guardarla en las preferencias.
    var saved: [String: Any] { ["family": family.rawValue, "size": Double(size), "bold": isBold, "italic": isItalic, "color": color.rawValue] }

    init?(saved: [String: Any]) {
        guard let family = (saved["family"] as? String).flatMap(NewText.Family.init), let color = (saved["color"] as? String).flatMap(NewText.Color.init),
              let size = saved["size"] as? Double, (4...200).contains(size) else { return nil }
        self.init()
        (self.family, self.size, self.color) = (family, size, color)
        (isBold, isItalic) = (saved["bold"] as? Bool ?? false, saved["italic"] as? Bool ?? false)
    }
}
