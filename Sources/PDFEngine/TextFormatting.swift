import CoreGraphics
import CoreText
import CQPDF
import Foundation

/// Aspecto de una línea que ya está en el PDF.
public struct TextFormat: Sendable, Equatable {
    /// Nil: la fuente del documento, que no es ninguna de las que ofrece la app.
    public var family: NewText.Family?
    public var size: CGFloat
    public var isBold: Bool, isItalic: Bool
    /// Nil: un color que no está entre los que ofrece la app.
    public var color: NewText.Color?

    public init(of element: PageElement) {
        let name = element.fontName.replacingOccurrences(of: " ", with: "").lowercased()
        family = NewText.Family.allCases.first { name.hasPrefix($0.rawValue.replacingOccurrences(of: " ", with: "").lowercased()) && !name.contains("narrow") && !name.contains("rounded") }
        size = (element.fontSize * 10).rounded() / 10
        (isBold, isItalic) = (element.isBold, element.isItalic)
        color = NewText.Color.allCases.first { zip($0.rgb, element.color).allSatisfy { abs($0 * 255 - Double($1)) < 2 } }
    }

    public init(_ style: NewText.Style) { (family, size, isBold, isItalic, color) = (style.family, style.size, style.isBold, style.isItalic, style.color) }

    /// Para texto nuevo, que siempre usa una fuente y un color conocidos.
    public var style: NewText.Style {
        var style = NewText.Style()
        (style.family, style.size, style.isBold, style.isItalic, style.color) = (family ?? .arial, size, isBold, isItalic, color ?? .black)
        return style
    }
}

extension FontTraits {
    /// La misma clase de letra con otro estilo, o una de las familias de la app.
    func restyled(_ format: TextFormat) -> FontTraits {
        if format.family != nil { return FontTraits(name: format.style.fontName) }
        let font = CTFontCreateWithName(name as CFString, 12, nil), isInstalled = CTFontCopyPostScriptName(font) as String == name
        var new = self
        // Sin nombre exacto, se busca por familia y estilo.
        new.name = (isInstalled ? CTFontCopyFamilyName(font) as String : String(name.prefix { $0 != "-" && $0 != "," })) + ","
        (new.bold, new.italic) = (format.isBold, format.isItalic)
        return new
    }
}

extension PDFEngine {
    /// Mueve una línea: `element.bounds` pasa a empezar en `target`.
    public nonisolated func movingText(_ element: PageElement, page: Int, to target: CGPoint) async throws -> PDFEngine {
        try await restyling(element, page: page, offset: CGVector(dx: target.x - element.bounds.minX, dy: target.y - element.bounds.minY))
    }

    /// Cambia el aspecto de una línea. Devuelve también la línea en el documento nuevo y la fuente usada, si ha cambiado.
    public nonisolated func formatting(_ element: PageElement, page: Int, as format: TextFormat, fonts: FontLibrary) async throws
        -> (engine: PDFEngine, element: PageElement, font: String?) {
        guard case .text(let text) = element.kind, element.isEditable else { throw PDFError.edit("No es un texto editable.") }
        let old = TextFormat(of: element)
        var engine = self, element = element, font: String?
        if (format.family, format.isBold, format.isItalic) != (old.family, old.isBold, old.isItalic) {
            let (before, found) = try await line(element, page: page), (line, copies) = LineGrouping.separateCopies(found)
            let traits = LineGrouping.main(line).font.restyled(format)
            // PDFium deja sin texto lo que no sabe leer. `rewriting` lo conserva, pero si se ve quedaría descolocado.
            func isUnreadable(_ f: TextFragment) -> Bool { f.text.isEmpty && !f.isContinued && f.end - f.start > 0.01 * f.size }
            func isWritable(_ f: TextFragment) -> Bool {
                !f.text.isEmpty && fonts.subset(for: traits, text: f.text.unicodeScalars.map { $0.value == 0xA0 ? 32 : $0.value }) != nil
            }
            // Una viñeta o un símbolo en los extremos conserva su fuente si la nueva no lo tiene.
            guard let first = line.firstIndex(where: isWritable), let last = line.lastIndex(where: isWritable),
                  !line[first...last].contains(where: isUnreadable) else { throw PDFError.missingGlyphs }
            let edit = try await rewriting(line, copies, LineChange(keeping: LineGrouping.compose(line), fragments: first..<last + 1, joined: LineChange.joined(line)), before: before,
                                           page: page, fonts: fonts, forced: traits)
            (engine, font) = (edit.engine, edit.substituteFont)
            // Al unir los fragmentos cambian los números: se busca por texto y sitio.
            let letters = text.filter { !$0.isWhitespace }, start = element.bounds
            func distance(_ e: PageElement) -> CGFloat { hypot(e.bounds.minX - start.minX, e.bounds.midY - start.midY) }
            guard let new = try await engine.elements(page: page).items.filter({ item in
                if case .text(let other) = item.kind { other.filter { !$0.isWhitespace }.contains(letters) } else { false }
            }).min(by: { distance($0) < distance($1) }) else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
            element = new
        }
        let color = format.color == old.color ? nil : format.color?.rgb, scale = format.size == old.size ? 1 : format.size / element.fontSize
        if color != nil || scale != 1 {
            engine = try await engine.restyling(element, page: page, scale: scale, color: color)
            guard let new = try await engine.elements(page: page).line(like: element) else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
            element = new
        }
        return (engine, element, font)
    }

    private nonisolated func line(_ element: PageElement, page: Int) async throws -> (Scan, [TextFragment]) {
        let before = try await scan(page: page), wanted = Set(element.objects)
        guard element.isEditable, let found = LineGrouping.lines(before.texts).first(where: { Set($0.map(\.index)) == wanted })
        else { throw PDFError.edit("La línea ya no está en la página.") }
        return (before, found)
    }

    /// Mueve (`offset`, en puntos de la vista), escala desde el principio de la línea y colorea, sin tocar las letras ni sus fuentes.
    private nonisolated func restyling(_ element: PageElement, page: Int, offset: CGVector = .zero, scale: CGFloat = 1, color: [Double]? = nil) async throws -> PDFEngine {
        let (before, line) = try await line(element, page: page), toPage = try await viewToPage(page: page)
        guard scale > 0, scale.isFinite, let first = line.first else { throw PDFError.edit("Tamaño no válido.") }
        let anchor = CGPoint(x: first.matrix.tx, y: first.matrix.ty)
        let shift = CGPoint(x: offset.dx * toPage.a + offset.dy * toPage.c, y: offset.dx * toPage.b + offset.dy * toPage.d)
        let whole = CGAffineTransform(translationX: -anchor.x, y: -anchor.y).concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: anchor.x + shift.x, y: anchor.y + shift.y))
        let moves = try line.map { fragment in
            let m = fragment.matrix, determinant = m.a * m.d - m.b * m.c
            guard abs(determinant) > 1e-9 else { throw PDFError.edit("Texto sin tamaño.") }
            let x = (scale - 1) * (m.tx - anchor.x) + shift.x, y = (scale - 1) * (m.ty - anchor.y) + shift.y
            return cq_move(index: Int32(fragment.index), dx: Double((x * m.d - y * m.c) / determinant), dy: Double((y * m.a - x * m.b) / determinant))
        }
        if line.contains(where: \.isVertical) { return try await finish(try await transforming(line, page: page, by: whole, color: color, before: before)) }
        let data = try await Task.detached(priority: .userInitiated) { [self] in
            try output { bytes, size, password, out, outSize, error, capacity in
                func call(_ color: UnsafePointer<Double>?) -> Int32 {
                    cq_restyle_text(bytes, size, password, Int32(page), moves, moves.count, Double(scale), color,
                                    Int32(before.texts.count), Int32(before.images.count), out, outSize, error, capacity)
                }
                return color.map { $0.withUnsafeBufferPointer { call($0.baseAddress) } } ?? call(nil)
            }
        }.value
        if let result = try? await finish(data) { return result }
        // Una letra suelta con una fuente vertical, por ejemplo.
        return try await finish(try await transforming(line, page: page, by: whole, color: color, before: before))

        func finish(_ data: Data) async throws -> PDFEngine {
            let result = try await PDFEngine(data: data, password: password), after = try await result.scan(page: page)
            // Cada letra está donde debe y el resto de la página no se ha movido.
            let start = anchor.applying(toPage.inverted()), changed = Set(line.map(\.index))
            let expected = CGAffineTransform(translationX: -start.x, y: -start.y).concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: start.x + offset.dx, y: start.y + offset.dy))
            func isClose(_ a: CGRect, _ b: CGRect, _ margin: CGFloat) -> Bool {
                abs(a.minX - b.minX) < margin && abs(a.minY - b.minY) < margin && abs(a.maxX - b.maxX) < margin && abs(a.maxY - b.maxY) < margin
            }
            guard result.pageSizes == pageSizes, after.images == before.images, after.texts.count == before.texts.count,
                  zip(after.texts, before.texts).allSatisfy({ new, old in
                      guard changed.contains(old.index) else { return isClose(new.bounds, old.bounds, 0.05) && new.color == old.color }
                      let isColored = color.map { zip($0, new.color).allSatisfy { abs($0 * 255 - Double($1)) < 2 } } ?? (new.color == old.color)
                      return isClose(new.bounds, old.bounds.applying(expected), max(0.5, 0.05 * new.size)) && isColored
                  })
            else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
            return result
        }
    }
}
