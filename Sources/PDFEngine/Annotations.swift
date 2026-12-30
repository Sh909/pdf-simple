import CoreGraphics
import CPDFium
import CQPDF
import Foundation

/// Lo que hay puesto encima de una página: marcas de texto, notas y dibujos, de esta app o de otra.
public struct Annotation: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case mark(Mark)
        case note
        case shape(Drawing.Shape)
        case stamp
        /// Cuadro de texto, polígono… Se puede mover y borrar.
        case other
    }
    public let type: Kind
    /// Texto de la nota, o comentario de la marca.
    public let text: String
    /// Bloqueada por quien la hizo: no se mueve.
    var isLocked = false

    /// Las marcas van con su texto: no se mueven.
    public var isMovable: Bool { if case .mark = type { false } else { !isLocked } }
    public var isResizable: Bool {
        switch type {
        case .shape, .stamp: !isLocked
        case .mark, .note, .other: false
        }
    }
    /// Lleva un texto que se puede cambiar.
    public var hasComment: Bool {
        switch type {
        case .mark, .note: true
        case .shape, .stamp, .other: false
        }
    }
}

/// Marca sobre el texto, como la de un rotulador.
public enum Mark: Int32, Sendable, CaseIterable { case highlight, underline, strikeOut }

public enum MarkColor: Sendable, CaseIterable {
    case yellow, green, blue, pink

    /// Rojo, verde y azul, de 0 a 1. Las líneas necesitan un tono más fuerte que el fondo.
    public func values(for mark: Mark) -> [Double] {
        switch (self, mark) {
        case (.yellow, .highlight): [1, 0.9, 0.35]
        case (.green, .highlight): [0.66, 0.93, 0.55]
        case (.blue, .highlight): [0.62, 0.84, 1]
        case (.pink, .highlight): [1, 0.72, 0.84]
        case (.yellow, _): [0.93, 0.64, 0]
        case (.green, _): [0.12, 0.6, 0.2]
        case (.blue, _): [0.1, 0.4, 0.9]
        case (.pink, _): [0.88, 0.15, 0.4]
        }
    }
}

/// Letras elegidas en una página y los recuadros que ocupan, en puntos de la vista.
public struct TextSpan: Sendable, Equatable {
    public let ranges: [PageText.Match]
    /// Lo que ocupan, para enseñarlo: una zona por línea.
    public let shapes: [TextShape]
    public var boxes: [CGRect] { shapes.map(\.bounds) }
    init(ranges: [PageText.Match], shapes: [TextShape]) { (self.ranges, self.shapes) = (ranges, shapes) }
    init(ranges: [PageText.Match], boxes: [CGRect]) { self.init(ranges: ranges, shapes: boxes.map(TextShape.init)) }
}

extension PDFEngine {
    /// Lo que se puede seleccionar, y cuántas anotaciones hay en total. Los enlaces y los campos no se ofrecen.
    func annotations(page index: Int) throws -> (items: [PageElement], count: Int) {
        guard pageSizes.indices.contains(index), let page = FPDF_LoadPage(document, Int32(index)) else { throw PDFError.page(index) }
        defer { FPDF_ClosePage(page) }
        let count = max(0, FPDFPage_GetAnnotCount(page))
        var items: [PageElement] = []
        for i in 0..<count {
            guard let annotation = FPDFPage_GetAnnot(page, i) else { continue }
            defer { FPDFPage_CloseAnnot(annotation) }
            // Invisibles: oculta (2) o que solo sale al imprimir (32).
            let flags = FPDFAnnot_GetFlags(annotation)
            guard flags & (2 | 32) == 0 else { continue }
            func string(_ key: String) -> String {
                let length = Int(FPDFAnnot_GetStringValue(annotation, key, nil, 0)) / 2
                var text = [UInt16](repeating: 0, count: max(1, length))
                _ = FPDFAnnot_GetStringValue(annotation, key, &text, UInt(text.count * 2))
                return String(decoding: text.prefix { $0 != 0 }, as: UTF16.self)
            }
            let type: Annotation.Kind
            switch FPDFAnnot_GetSubtype(annotation) {
            case FPDF_ANNOT_HIGHLIGHT: type = .mark(.highlight)
            case FPDF_ANNOT_UNDERLINE, FPDF_ANNOT_SQUIGGLY: type = .mark(.underline)
            case FPDF_ANNOT_STRIKEOUT: type = .mark(.strikeOut)
            case FPDF_ANNOT_TEXT: type = .note
            case FPDF_ANNOT_LINE: type = .shape(string("Subj") == "Arrow" ? .arrow : .line)
            case FPDF_ANNOT_SQUARE: type = .shape(.rectangle)
            case FPDF_ANNOT_CIRCLE: type = .shape(.ellipse)
            case FPDF_ANNOT_INK: type = .shape(.freehand)
            case FPDF_ANNOT_STAMP: type = .stamp
            case FPDF_ANNOT_FREETEXT, FPDF_ANNOT_POLYGON, FPDF_ANNOT_POLYLINE, FPDF_ANNOT_CARET: type = .other
            default: continue
            }
            var rect = FS_RECTF()
            guard FPDFAnnot_GetRect(annotation, &rect) != 0 else { continue }
            func view(_ x: [Float], _ y: [Float]) -> CGRect {
                let (l, r, b, t) = (x.min() ?? 0, x.max() ?? 0, y.min() ?? 0, y.max() ?? 0)
                return toView(CGRect(x: CGFloat(l), y: CGFloat(b), width: CGFloat(r - l), height: CGFloat(t - b)), page: page, index: index)
            }
            var shapes: [TextShape] = []
            if case .mark = type {
                for k in 0..<FPDFAnnot_CountAttachmentPoints(annotation) {
                    var q = FS_QUADPOINTSF()
                    guard FPDFAnnot_GetAttachmentPoints(annotation, k, &q) != 0 else { continue }
                    let box = view([q.x1, q.x2, q.x3, q.x4], [q.y1, q.y2, q.y3, q.y4])
                    // De un texto inclinado: ninguno de sus lados es recto.
                    let side = CGVector(dx: CGFloat(q.x2 - q.x1), dy: CGFloat(q.y2 - q.y1)), up = CGVector(dx: CGFloat(q.x1 - q.x3), dy: CGFloat(q.y1 - q.y3))
                    func isSlanted(_ v: CGVector) -> Bool { min(abs(v.dx), abs(v.dy)) > 0.0035 * hypot(v.dx, v.dy) }
                    guard isSlanted(side), isSlanted(up) else { shapes.append(TextShape(box)); continue }
                    let corners = [(q.x1, q.y1), (q.x2, q.y2), (q.x4, q.y4), (q.x3, q.y3)].map { view([$0.0], [$0.1]).origin }
                    shapes.append(TextShape(slanted: corners))
                }
            }
            items.append(PageElement(kind: .annotation(Annotation(type: type, text: string("Contents"), isLocked: flags & (64 | 128) != 0)), bounds: view([rect.left, rect.right], [rect.bottom, rect.top]),
                                     objects: [Int(i)], isEditable: true, shapes: shapes))
        }
        return (items, Int(count))
    }

    // MARK: Elegir texto

    /// Letras entre dos puntos de la vista, en el orden en que se leen. nil si no hay texto cerca del primero.
    public func span(from start: CGPoint, to end: CGPoint, page index: Int) throws -> TextSpan? {
        let toPage = try viewToPage(page: index)
        let range = try withText(page: index) { page, text -> PageText.Match? in
            var best: [(index: Int, distance: CGFloat)] = [(-1, .infinity), (-1, .infinity)]
            let pageTurns = Int(FPDFPage_GetRotation(page)), letters = try self.letters(page, text, index: index)
            for position in 0..<(letters.order?.count ?? Int(max(0, FPDFText_CountChars(text)))) {
                let i = letters.source(position)
                var (l, r, b, t) = (0.0, 0.0, 0.0, 0.0), matrix = FS_MATRIX()
                guard i >= 0, FPDFText_GetCharBox(text, i, &l, &r, &b, &t) != 0, r > l, t > b else { continue }
                if let letter = letters.slantedLetter(i, in: text) {
                    // En una línea inclinada se mide según ella: los recuadros derechos de dos líneas se solapan.
                    let size = hypot(letter.up.dx, letter.up.dy)
                    for (k, point) in [start, end].enumerated() {
                        guard let p = SlantedRun.place(of: point.applying(toPage), from: letter.start, letter.along, letter.up) else { continue }
                        let distance = size * (max(-p.x, 0, p.x - letter.end) + 4 * max(SlantedRun.bottom - p.y, 0, p.y - SlantedRun.top))
                        if distance < best[k].distance { best[k] = (position, distance) }
                    }
                    continue
                }
                let cell = letters.cells[i], box = toView(cell?.box ?? CGRect(x: l, y: b, width: r - l, height: t - b), page: page, index: index)
                // En pantalla, la línea puede ir de arriba abajo por el giro de la página o del propio texto.
                let turns = FPDFText_GetMatrix(text, i, &matrix) != 0 ? Int((atan2(Double(matrix.b), Double(matrix.a)) / (.pi / 2)).rounded()) : 0
                let isVertical = cell.map { PageLetters.isTall($0.down, pageTurns: pageTurns) } ?? ((turns + pageTurns) % 2 != 0)
                for (k, point) in [start, end].enumerated() {
                    let dx = max(box.minX - point.x, 0, point.x - box.maxX), dy = max(box.minY - point.y, 0, point.y - box.maxY)
                    // Antes una letra de la misma línea, aunque esté más lejos.
                    let distance = isVertical ? 4 * dx + dy : dx + 4 * dy
                    if distance < best[k].distance { best[k] = (position, distance) }
                }
            }
            guard best[0].index >= 0, best[1].index >= 0, best[0].distance < 60 else { return nil }
            return min(best[0].index, best[1].index)..<max(best[0].index, best[1].index) + 1
        }
        return try range.map { TextSpan(ranges: [$0], shapes: try shapes(of: [$0], page: index)[0]) }
    }

    /// Letras de una línea de la página.
    public func span(of element: PageElement, page index: Int) throws -> TextSpan? {
        guard case .text = element.kind else { return nil }
        let wanted = Set(element.objects)
        let ranges = try withText(page: index) { page, text -> [PageText.Match] in
            var objects: Set<FPDF_PAGEOBJECT> = [], number = 0
            for i in 0..<max(0, FPDFPage_CountObjects(page)) {
                guard let object = FPDFPage_GetObject(page, i), FPDFPageObj_GetType(object) == FPDF_PAGEOBJ_TEXT else { continue }
                if wanted.contains(number) { objects.insert(object) }
                number += 1
            }
            var ranges: [PageText.Match] = []
            let letters = try self.letters(page, text, index: index)
            for i in 0..<(letters.order?.count ?? Int(max(0, FPDFText_CountChars(text)))) {
                let source = letters.source(i)
                guard source >= 0, let object = FPDFText_GetTextObject(text, source), objects.contains(object) else { continue }
                if let last = ranges.last, last.upperBound == i { ranges[ranges.count - 1] = last.lowerBound..<i + 1 } else { ranges.append(i..<i + 1) }
            }
            return ranges
        }
        return ranges.isEmpty ? nil : TextSpan(ranges: ranges, shapes: try shapes(of: ranges, page: index).flatMap { $0 })
    }

    /// Esquinas de cada tramo, en coordenadas del PDF y según se lee el texto: arriba izquierda y derecha, abajo izquierda y derecha.
    private func quads(of ranges: [PageText.Match], page index: Int) throws -> [Double] {
        try withText(page: index) { page, text in
            let letters = try self.letters(page, text, index: index), count = letters.order?.count ?? Int(FPDFText_CountChars(text))
            var slanted: [Double] = [], straight: [Range<Int>] = []
            for range in ranges where range.lowerBound >= 0 && range.upperBound <= count {
                let (runs, rest) = letters.slanted(range, in: text)
                slanted += runs.flatMap { run -> [Double] in
                    let p = run.shape(toView: .identity).corners
                    return [p[0], p[1], p[3], p[2]].flatMap { [Double($0.x), Double($0.y)] }
                }
                straight += runs.isEmpty ? [range] : rest
            }
            return slanted + straight.flatMap { range -> [Double] in
                var matrix = FS_MATRIX()
                let hasMatrix = range.map(letters.source).contains { $0 >= 0 && FPDFText_IsGenerated(text, $0) == 0 && FPDFText_GetMatrix(text, $0, &matrix) != 0 }
                let turns = hasMatrix ? (Int((atan2(Double(matrix.b), Double(matrix.a)) / (.pi / 2)).rounded()) + 4) % 4 : 0
                return letters.boxes(of: range, in: text).flatMap { part -> [Double] in
                    let l = Double(part.box.minX), r = Double(part.box.maxX), b = Double(part.box.minY), t = Double(part.box.maxY)
                    // En una columna, el subrayado va a la derecha de lo que se lee.
                    if let down = part.down {
                        if abs(down.dy) > abs(down.dx) { return down.dy < 0 ? [l, t, l, b, r, t, r, b] : [r, b, r, t, l, b, l, t] }
                        return down.dx > 0 ? [l, b, r, b, l, t, r, t] : [r, t, l, t, r, b, l, b]
                    }
                    return switch turns {
                    case 1: [l, b, l, t, r, b, r, t]
                    case 2: [r, b, l, b, r, t, l, t]
                    case 3: [r, t, r, b, l, t, l, b]
                    default: [l, t, r, t, l, b, r, b]
                    }
                }
            }
        }
    }

    // MARK: Cambios

    public nonisolated func marking(_ span: TextSpan, as mark: Mark, color: MarkColor, page: Int) async throws -> PDFEngine {
        let quads = try await quads(of: span.ranges, page: page), values = color.values(for: mark)
        guard !quads.isEmpty else { throw PDFError.edit("No hay texto que marcar.") }
        return try await annotating(page: page, adding: 1) { engine, _ in
            try engine.output { bytes, size, password, out, outSize, error, capacity in
                cq_add_mark(bytes, size, password, Int32(page), mark.rawValue, quads, quads.count / 8, values, out, outSize, error, capacity)
            }
        }
    }

    public static nonisolated let noteSize: CGFloat = 20

    /// Añade una nota con su icono centrado en un punto de la vista, siempre dentro de la página.
    public nonisolated func addingNote(_ text: String, at point: CGPoint, page: Int) async throws -> PDFEngine {
        guard pageSizes.indices.contains(page) else { throw PDFError.page(page) }
        let side = Self.noteSize, size = pageSizes[page]
        let x = min(max(point.x - side / 2, 0), max(0, size.width - side)), y = min(max(point.y - side / 2, 0), max(0, size.height - side))
        // El icono se ve derecho aunque la página esté girada.
        let toPage = try await viewToPage(page: page)
        let values = Self.values(CGAffineTransform(a: side, b: 0, c: 0, d: -side, tx: x, ty: y + side).concatenating(toPage))
        return try await annotating(page: page, adding: 1) { engine, _ in
            try engine.output { bytes, size, password, out, outSize, error, capacity in
                cq_add_note(bytes, size, password, Int32(page), values, text, out, outSize, error, capacity)
            }
        }
    }

    /// Cambia el texto de una nota o el comentario de una marca.
    public nonisolated func changingText(of element: PageElement, page: Int, to text: String) async throws -> PDFEngine {
        guard case .annotation(let annotation) = element.kind, annotation.hasComment else { throw PDFError.edit("No es una nota.") }
        let index = try await position(of: element, page: page)
        return try await annotating(page: page, adding: 0) { engine, count in
            try engine.output { bytes, size, password, out, outSize, error, capacity in
                cq_set_annotation_text(bytes, size, password, Int32(page), index, count, text, out, outSize, error, capacity)
            }
        }
    }

    /// Mueve una anotación o cambia su tamaño.
    public nonisolated func movingAnnotation(_ element: PageElement, page: Int, to target: CGRect) async throws -> PDFEngine {
        let old = element.bounds
        guard case .annotation(let annotation) = element.kind, annotation.isMovable, old.width > 0, old.height > 0, target.width > 0, target.height > 0
        else { throw PDFError.edit("Esta anotación no se puede mover.") }
        let index = try await position(of: element, page: page), toPage = try await viewToPage(page: page)
        let view = CGAffineTransform(a: target.width / old.width, b: 0, c: 0, d: target.height / old.height,
                                     tx: target.minX - old.minX * target.width / old.width, ty: target.minY - old.minY * target.height / old.height)
        let matrix = toPage.inverted().concatenating(view).concatenating(toPage)
        func clean(_ scale: CGFloat) -> Double { abs(scale - 1) < 1e-6 ? 1 : Double(scale) }
        let scale = [clean(matrix.a), clean(matrix.d)], offset = [Double(matrix.tx), Double(matrix.ty)]
        let result = try await annotating(page: page, adding: 0) { engine, count in
            try engine.output { bytes, size, password, out, outSize, error, capacity in
                cq_move_annotation(bytes, size, password, Int32(page), index, count, scale, offset, out, outSize, error, capacity)
            }
        }
        guard let found = try await result.elements(page: page).items.first(where: { $0.id == element.id })?.bounds,
              max(abs(found.minX - target.minX), abs(found.minY - target.minY), abs(found.maxX - target.maxX), abs(found.maxY - target.maxY)) < 1
        else { throw PDFError.edit("La anotación no ha quedado en su sitio.") }
        return result
    }

    nonisolated func deletingAnnotation(_ element: PageElement, page: Int) async throws -> PDFEngine {
        let index = try await position(of: element, page: page)
        return try await annotating(page: page, adding: -1) { engine, count in
            try engine.output { bytes, size, password, out, outSize, error, capacity in
                cq_delete_annotation(bytes, size, password, Int32(page), index, count, out, outSize, error, capacity)
            }
        }
    }

    nonisolated func position(of element: PageElement, page: Int) async throws -> Int32 {
        guard try await elements(page: page).items.contains(element), let index = element.objects.first else { throw PDFError.edit("La anotación ya no está en la página.") }
        return Int32(index)
    }

    nonisolated func annotating(page: Int, adding: Int, _ change: @escaping @Sendable (PDFEngine, Int32) throws -> Data) async throws -> PDFEngine {
        let before = try await annotations(page: page).count
        let data = try await Task.detached(priority: .userInitiated) { [self] in try change(self, Int32(before)) }.value
        let result = try await PDFEngine(data: data, password: password), after = try await result.annotations(page: page).count
        // Al borrar pueden irse también las respuestas.
        guard result.pageSizes == pageSizes, adding < 0 ? after < before : after == before + adding
        else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        return result
    }
}
