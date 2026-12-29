import CoreGraphics
import CPDFium
import Foundation

/// Texto de una página preparado para buscar: sin mayúsculas ni acentos y con un solo espacio entre palabras.
public struct PageText: Sendable {
    private let letters: [UInt32]
    /// Puesto en la página del carácter del que sale cada letra.
    private let sources: [Int32]
    public var isEmpty: Bool { letters.isEmpty }

    /// Letras seguidas de una página, por su puesto en el orden de lectura (`PageLetters.order`).
    public typealias Match = Range<Int>

    init(_ characters: [(scalar: Unicode.Scalar, source: Int32)]) {
        var letters: [UInt32] = [], sources: [Int32] = [], known: [Unicode.Scalar: [UInt32]] = [:]
        letters.reserveCapacity(characters.count)
        sources.reserveCapacity(characters.count)
        for (scalar, source) in characters {
            let simple: [UInt32]
            if let found = known[scalar] { simple = found } else {
                simple = Self.simplify(scalar)
                known[scalar] = simple
            }
            for letter in simple where letter != 32 || (letters.last ?? 32) != 32 {
                // El japonés y el chino no separan palabras: ahí un espacio es el cambio de línea o un hueco entre letras.
                if letters.last == 32, letters.count > 1, Script.isIdeographic(letter) || Script.isIdeographic(letters[letters.count - 2]) {
                    letters.removeLast()
                    sources.removeLast()
                }
                letters.append(letter)
                sources.append(source)
            }
        }
        if letters.last == 32 { letters.removeLast(); sources.removeLast() }
        self.letters = letters
        self.sources = sources
    }

    private static func simplify(_ scalar: Unicode.Scalar) -> [UInt32] {
        if scalar.properties.isWhitespace { return [32] }
        // Las ligaduras, como «ﬁ», pasan a ser letras sueltas.
        return String(scalar).precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).unicodeScalars
            .filter { !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .nonspacingMark }
            .map { $0.properties.isWhitespace ? 32 : $0.value }
    }

    public func matches(of query: String) -> [Match] {
        let wanted = PageText(query.unicodeScalars.map { ($0, 0) }).letters
        guard let first = wanted.first, letters.count >= wanted.count else { return [] }
        var result: [Match] = [], i = 0
        while i + wanted.count <= letters.count {
            if letters[i] == first, letters[i..<i + wanted.count].elementsEqual(wanted) {
                result.append(Int(sources[i])..<Int(sources[i + wanted.count - 1]) + 1)
                i += wanted.count
            } else { i += 1 }
        }
        return result
    }
}

extension PDFEngine {
    /// Texto que se ve en la página, también el reconocido de un escaneado.
    public func text(page index: Int) throws -> PageText {
        try withText(page: index) { page, text in
            let frame = CGRect(origin: .zero, size: pageSizes[index])
            var characters: [(scalar: Unicode.Scalar, source: Int32)] = [], isBroken = false
            let letters = try self.letters(page, text, index: index)
            for position in 0..<(letters.order?.count ?? Int(max(0, FPDFText_CountChars(text)))) {
                let i = letters.source(position)
                if i < 0 { characters.append((" ", Int32(position))); continue }
                let value = letters.fixed[i] ?? FPDFText_GetUnicode(text, i)
                // Una palabra partida al final de la línea se busca entera: sobran el guion y el salto.
                if value == 2 { isBroken = true; continue }
                // Una letra que PDFium no sabe leer separa lo que tiene a los lados.
                let scalar = value == 0 ? "\u{FFFD}" : Unicode.Scalar(value) ?? "\u{FFFD}"
                if isBroken, scalar.properties.isWhitespace { continue }
                isBroken = false
                if !scalar.properties.isWhitespace {
                    var (l, r, b, t) = (0.0, 0.0, 0.0, 0.0)
                    // Lo que queda fuera de la página no se podría enseñar.
                    if FPDFText_GetCharBox(text, i, &l, &r, &b, &t) != 0, r > l, t > b,
                       !toView(CGRect(x: l, y: b, width: r - l, height: t - b), page: page, index: index).intersects(frame) { continue }
                }
                characters.append((scalar, Int32(position)))
            }
            return PageText(characters)
        }
    }

    /// Recuadros de cada resultado, en puntos de la página: uno por línea.
    public func boxes(of matches: [PageText.Match], page index: Int) throws -> [[CGRect]] {
        try withText(page: index) { page, text in
            let letters = try self.letters(page, text, index: index)
            return matches.map { letters.boxes(of: $0, in: text).map { toView($0.box, page: page, index: index) } }
        }
    }

    /// Las letras de una página, en el orden en que se leen si tiene columnas.
    func letters(_ page: FPDF_PAGE, _ text: FPDF_TEXTPAGE, index: Int) throws -> PageLetters {
        var letters = PageLetters(page, text, isRightToLeft: isRightToLeft)
        if !letters.cells.isEmpty || (isRightToLeft && letters.hasEastAsian) { letters.arrange(try scan(page: index, openingGroups: true).texts, on: page) }
        return letters
    }

    func withText<T>(page index: Int, _ body: (FPDF_PAGE, FPDF_TEXTPAGE) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard pageSizes.indices.contains(index), let page = FPDF_LoadPage(document, Int32(index)) else { throw PDFError.page(index) }
        defer { FPDF_ClosePage(page) }
        guard let text = FPDFText_LoadPage(page) else { throw PDFError.page(index) }
        defer { FPDFText_ClosePage(text) }
        return try body(page, text)
    }

    /// De coordenadas del PDF a puntos de la vista.
    func toView(_ box: CGRect, page: FPDF_PAGE, index: Int) -> CGRect {
        let size = pageSizes[index], precision = Self.precision(for: size)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            var dx: Int32 = 0, dy: Int32 = 0
            FPDF_PageToDevice(page, 0, 0, Int32(size.width * precision), Int32(size.height * precision), 0, Double(x), Double(y), &dx, &dy)
            return CGPoint(x: CGFloat(dx) / precision, y: CGFloat(dy) / precision)
        }
        let a = point(box.minX, box.minY), b = point(box.maxX, box.maxY)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
