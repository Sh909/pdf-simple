import CQPDF
import Foundation

/// Documento con una línea cambiada.
public struct TextEdit: Sendable {
    public let engine: PDFEngine
    /// Fuente usada para lo nuevo, si no ha podido ser la original.
    public let substituteFont: String?
}

/// Qué parte de una línea hay que reescribir.
struct LineChange: Equatable {
    /// Fragmentos que se sustituyen; los siguientes solo se desplazan.
    let fragments: Range<Int>
    let text: String

    /// Reescribe unos fragmentos con el mismo texto.
    init(keeping line: ComposedLine, fragments: Range<Int>, joined: Set<Int> = []) {
        let fragments = Self.whole(fragments, joined)
        self.fragments = fragments
        text = String(Array(line.text)[line.ranges[fragments.lowerBound].lowerBound..<line.ranges[fragments.upperBound - 1].upperBound])
    }

    /// `pieces` son los fragmentos sin los espacios que solo son huecos. Devuelve nil si no cambia nada.
    init?(old: ComposedLine, new: String, joined: Set<Int> = []) {
        let a = Array(old.text), b = Array(new)
        guard a != b, !old.ranges.isEmpty else { return nil }
        var prefix = 0, suffix = 0
        while prefix < min(a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
        while suffix < min(a.count, b.count) - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let end = a.count - suffix, ranges = old.ranges
        // Al insertar entre dos fragmentos se sigue el estilo del anterior.
        var first = prefix < end
            ? ranges.firstIndex { $0.upperBound > prefix } ?? ranges.count - 1
            : ranges.lastIndex { $0.lowerBound < prefix } ?? 0
        if ranges[first].lowerBound > prefix, first > 0 { first -= 1 }
        var last = first
        while last + 1 < ranges.count, ranges[last].upperBound < end { last += 1 }
        let all = Self.whole(first..<last + 1, joined)
        (first, last) = (all.lowerBound, all.upperBound - 1)
        let lower = min(ranges[first].lowerBound, prefix), upper = max(ranges[last].upperBound, end)
        fragments = first..<last + 1
        text = String(b[lower..<(b.count - (a.count - upper))])
    }

    /// Los fragmentos que comparten un texto alternativo se cambian juntos: `joined` son los que lo comparten con el anterior.
    private static func whole(_ range: Range<Int>, _ joined: Set<Int>) -> Range<Int> {
        var (first, end) = (range.lowerBound, range.upperBound)
        while joined.contains(first) { first -= 1 }
        while joined.contains(end) { end += 1 }
        return max(first, 0)..<end
    }
    static func joined(_ line: [TextFragment]) -> Set<Int> {
        Set(line.indices.filter { $0 > 0 && line[$0].replacement != nil && line[$0].replacement == line[$0 - 1].replacement })
    }
}

extension PDFEngine {
    /// Cambia el texto de una línea. Lo que no cambia conserva su fuente y su estilo.
    public nonisolated func replacingText(of element: PageElement, page: Int, with newText: String, fonts: FontLibrary) async throws -> TextEdit {
        guard case .text(let shown) = element.kind, element.isEditable else { throw PDFError.edit("No es un texto editable.") }
        let clean = Self.singleLine(newText)
        if clean.isEmpty { return TextEdit(engine: try await deleting(element, page: page), substituteFont: nil) }

        let before = try await scan(page: page), wanted = Set(element.objects)
        guard let found = LineGrouping.lines(before.texts).first(where: { Set($0.map(\.index)) == wanted }) else { throw PDFError.edit("La línea ya no está en la página.") }
        let (line, copies) = LineGrouping.separateCopies(found), old = LineGrouping.compose(line)
        guard old.text.trimmingCharacters(in: .whitespacesAndNewlines) == shown else { throw PDFError.edit("La línea ha cambiado.") }
        // Los espacios de los extremos no se muestran, pero se conservan.
        let padding = (old.text.prefix { $0.isWhitespace }, String(old.text.reversed().prefix { $0.isWhitespace }.reversed()))
        guard let change = LineChange(old: old, new: padding.0 + clean + padding.1, joined: LineChange.joined(line)) else { return TextEdit(engine: self, substituteFont: nil) }
        return try await rewriting(line, copies, change, before: before, page: page, fonts: fonts)
    }

    typealias Scan = (texts: [TextFragment], images: [CGRect], groups: [CGRect], imageOrders: [Int])

    /// Reescribe parte de una línea. Con `forced`, siempre en esa fuente; si no, en la original siempre que se pueda.
    nonisolated func rewriting(_ line: [TextFragment], _ copies: [(fragment: TextFragment, of: Int)], _ change: LineChange, before: Scan, page: Int,
                               fonts: FontLibrary, forced: FontTraits? = nil) async throws -> TextEdit {
        if line.contains(where: \.isVertical) {
            return try await rewritingColumn(line, copies, change, before: before, page: page, fonts: fonts, forced: forced)
        }
        let unicodes = change.text.unicodeScalars.map { $0.value == 0xA0 ? 32 : $0.value }
        // Las copias superpuestas cambian igual que el original: si no, el texto antiguo seguiría debajo.
        let rest = (line.enumerated().map { ($1, $0, false) } + copies.map { ($0.fragment, $0.of, true) })
            .filter { $0.1 >= change.fragments.lowerBound }.map { fragment, position, isCopy in
                // Al cambiar de fuente, lo que PDFium no ha sabido leer se conserva: puede ser un símbolo.
                let isKept = forced != nil && !isCopy && fragment.text.isEmpty && !fragment.isContinued
                let role = isKept ? cq_shift : position == change.fragments.lowerBound ? cq_write : change.fragments.contains(position) ? cq_remove : cq_shift
                return cq_fragment(index: Int32(fragment.index), origin: fragment.origin, end: fragment.end, scale: fragment.scale, role: Int32(role))
            }
        let writes = rest.count { $0.role == Int32(cq_write) }
        let removed = rest.count { $0.role != Int32(cq_shift) } - (unicodes.contains { $0 != 32 } ? writes : 0)
        // Cada cambio de fuente dentro de la línea añade un fragmento.
        let pieces = writes * (2 * change.text.split(separator: " ").count + 1)
        let expected = change.text.filter { !$0.isWhitespace }

        func attempt(_ font: FontSubset?, whole: Bool = false) async throws -> PDFEngine {
            let data = try await Task.detached(priority: .userInitiated) { [self] in
                try replace(rest, count: change.fragments.count, with: unicodes, font: font, whole: whole, page: page,
                            texts: before.texts.count, images: before.images.count)
            }.value
            let result = try await PDFEngine(data: data, password: password), after = try await result.scan(page: page)
            let readable = LineGrouping.lines(after.texts).contains { LineGrouping.compose(LineGrouping.separateCopies($0).line).text.filter { !$0.isWhitespace }.contains(expected) }
            guard result.pageSizes == pageSizes, after.images.count == before.images.count,
                  (before.texts.count - removed - writes...before.texts.count - removed + pieces).contains(after.texts.count), expected.isEmpty || readable
            else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
            return result
        }
        if let forced {
            guard let font = fonts.subset(for: forced, text: unicodes) else { throw PDFError.missingGlyphs }
            return TextEdit(engine: try await attempt(font, whole: true), substituteFont: font.displayName)
        }
        if let result = try? await attempt(nil) { return TextEdit(engine: result, substituteFont: nil) }
        let traits = line[change.fragments.lowerBound].font
        guard let font = fonts.subset(for: traits, text: unicodes) else { throw PDFError.missingGlyphs }
        if let result = try? await attempt(font) { return TextEdit(engine: result, substituteFont: font.displayName) }
        // En fórmulas apiladas, partir el texto en varias fuentes puede desordenarlo.
        return TextEdit(engine: try await attempt(font, whole: true), substituteFont: font.displayName)
    }

    private nonisolated func replace(_ line: [cq_fragment], count: Int, with text: [UInt32], font: FontSubset?, whole: Bool, page: Int,
                                     texts: Int, images: Int) throws -> Data {
        try output { bytes, size, password, out, outSize, error, capacity in
            guard let font else {
                return cq_replace_text(bytes, size, password, Int32(page), line, line.count, count, text, text.count, nil,
                                       Int32(texts), Int32(images), out, outSize, error, capacity)
            }
            return font.withC(whole: whole) { new in
                cq_replace_text(bytes, size, password, Int32(page), line, line.count, count, text, text.count, new,
                                Int32(texts), Int32(images), out, outSize, error, capacity)
            }
        }
    }

    /// Texto en una sola línea, sin espacios en los extremos.
    static nonisolated func singleLine(_ text: String) -> String {
        String(text.map { $0.isWhitespace ? " " : $0 }).precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespaces)
    }

    /// Añade una línea de texto encima de lo que hay. `fits` indica si cabe a lo ancho.
    public nonisolated func addingText(_ new: NewText, page: Int, fonts: FontLibrary) async throws -> (engine: PDFEngine, fits: Bool) {
        let text = Self.singleLine(new.text), style = new.style
        if text.isEmpty { return (self, true) }
        guard pageSizes.indices.contains(page), style.size > 0 else { throw PDFError.edit("Texto no válido.") }
        if new.isVertical { return try await addingColumn(new, page: page, fonts: fonts) }
        let unicodes = text.unicodeScalars.map(\.value)
        guard let font = fonts.subset(for: FontTraits(name: style.fontName), text: unicodes) else { throw PDFError.missingGlyphs }
        let widths = Dictionary(uniqueKeysWithValues: zip(font.unicodes, font.widths))
        let width = unicodes.reduce(0) { $0 + CGFloat(widths[$1] ?? 0) } * style.size / 1000
        // Si se sale por la derecha y hay sitio a la izquierda, se desplaza lo justo.
        let frame = pageSizes[page], x = max(0, min(new.origin.x, frame.width - width))
        let origin = CGPoint(x: x, y: min(max(new.origin.y, style.size * 0.8), max(style.size * 0.8, frame.height - style.size * 0.2)))

        let before = try await scan(page: page), t = try await viewToPage(page: page), start = origin.applying(t)
        // Derecho tal como se ve, aunque la página esté girada.
        let values = [t.a, t.b, -t.c, -t.d, start.x, start.y].map(Double.init), color = style.color.rgb
        let data = try await Task.detached(priority: .userInitiated) { [self] in
            try output { bytes, size, password, out, outSize, error, capacity in
                font.withC(whole: true) { new in
                    cq_add_text(bytes, size, password, Int32(page), values, Double(style.size), color, unicodes, unicodes.count, new,
                                Int32(before.texts.count), Int32(before.images.count), out, outSize, error, capacity)
                }
            }
        }.value
        let result = try await PDFEngine(data: data, password: password), after = try await result.scan(page: page)
        let area = CGRect(x: x, y: origin.y - style.size, width: max(width, 1), height: style.size * 1.3).insetBy(dx: -style.size / 2, dy: -style.size / 2)
        guard result.pageSizes == pageSizes, after.images == before.images, after.texts.count == before.texts.count + 1,
              zip(after.texts, before.texts).allSatisfy({ $0.text == $1.text && $0.bounds == $1.bounds }),
              let added = after.texts.last, area.contains(added.bounds),
              added.text.filter({ !$0.isWhitespace }) == text.filter({ !$0.isWhitespace })
        else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        return (result, width <= frame.width)
    }
}

/// Texto que se añade a una página.
public struct NewText: Sendable, Equatable {
    public enum Family: String, Sendable, CaseIterable { case arial = "Arial", times = "Times New Roman", courier = "Courier New" }
    public enum Color: String, Sendable, CaseIterable {
        case black, gray, red, blue, green
        public var rgb: [Double] {
            switch self {
            case .black: [0, 0, 0]
            case .gray: [0.4, 0.4, 0.4]
            case .red: [0.8, 0.1, 0.1]
            case .blue: [0.1, 0.3, 0.8]
            case .green: [0.05, 0.5, 0.2]
            }
        }
    }
    public struct Style: Sendable, Equatable {
        public var family = Family.arial, size: CGFloat = 12, isBold = false, isItalic = false, color = Color.black
        public init() {}
        /// Con la clase de letra y el tamaño de un texto de la página.
        public init(matching element: PageElement) {
            let traits = FontTraits(name: element.fontName)
            family = traits.mono ? .courier : traits.serif ? .times : .arial
            size = min(max((element.fontSize * 2).rounded() / 2, 6), 144)
        }
        public var fontName: String {
            let style = isBold || isItalic ? "-" + (isBold ? "Bold" : "") + (isItalic ? "Italic" : "") : ""
            return switch family {
            case .arial: "Arial\(style)MT"
            case .times: "TimesNewRomanPS\(style)MT"
            case .courier: "CourierNewPS\(style)MT"
            }
        }
    }
    public let text: String
    public let style: Style
    /// Dónde empieza la base de la línea, en puntos de la vista.
    public let origin: CGPoint
    /// De arriba abajo, en una columna.
    public var isVertical = false
    public init(text: String, style: Style, origin: CGPoint, isVertical: Bool = false) {
        (self.text, self.style, self.origin, self.isVertical) = (text, style, origin, isVertical)
    }
}

extension FontSubset {
    func withC<T>(whole: Bool, _ body: (UnsafePointer<cq_new_font>) -> T) -> T {
        data.withUnsafeBytes { data in postScriptName.withCString { name in
            unicodes.withUnsafeBufferPointer { unicodes in glyphs.withUnsafeBufferPointer { glyphs in widths.withUnsafeBufferPointer { widths in
                var new = cq_new_font(
                    data: data.bindMemory(to: UInt8.self).baseAddress, size: data.count, name: name, unicodes: unicodes.baseAddress,
                    glyphs: glyphs.baseAddress, widths: widths.baseAddress, count: unicodes.count, flags: 32,
                    italicAngle: italicAngle, ascent: ascent, descent: descent, capHeight: capHeight, stemV: 80,
                    bbox: (box[0], box[1], box[2], box[3]), whole: whole ? 1 : 0)
                return body(&new)
            } } }
        } }
    }
}
