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

    /// `pieces` son los fragmentos sin los espacios que solo son huecos. Devuelve nil si no cambia nada.
    init?(old: ComposedLine, new: String) {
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
        let lower = min(ranges[first].lowerBound, prefix), upper = max(ranges[last].upperBound, end)
        fragments = first..<last + 1
        text = String(b[lower..<(b.count - (a.count - upper))])
    }
}

extension PDFEngine {
    /// Cambia el texto de una línea. Lo que no cambia conserva su fuente y su estilo.
    public nonisolated func replacingText(of element: PageElement, page: Int, with newText: String, fonts: FontLibrary) async throws -> TextEdit {
        guard case .text(let shown) = element.kind, element.isEditable else { throw PDFError.edit("No es un texto editable.") }
        let clean = String(newText.map { $0.isWhitespace ? " " : $0 }).precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespaces)
        if clean.isEmpty { return TextEdit(engine: try await deleting(element, page: page), substituteFont: nil) }

        let before = try await scan(page: page), wanted = Set(element.objects)
        guard let found = LineGrouping.lines(before.texts).first(where: { Set($0.map(\.index)) == wanted }) else { throw PDFError.edit("La línea ya no está en la página.") }
        let (line, copies) = LineGrouping.separateCopies(found), old = LineGrouping.compose(line)
        guard old.text.trimmingCharacters(in: .whitespacesAndNewlines) == shown else { throw PDFError.edit("La línea ha cambiado.") }
        // Los espacios de los extremos no se muestran, pero se conservan.
        let padding = (old.text.prefix { $0.isWhitespace }, String(old.text.reversed().prefix { $0.isWhitespace }.reversed()))
        guard let change = LineChange(old: old, new: padding.0 + clean + padding.1) else { return TextEdit(engine: self, substituteFont: nil) }

        let unicodes = change.text.unicodeScalars.map { $0.value == 0xA0 ? 32 : $0.value }
        // Las copias superpuestas cambian igual que el original: si no, el texto antiguo seguiría debajo.
        let rest = (line.enumerated().map { ($1, $0) } + copies.map { ($0.fragment, $0.of) })
            .filter { $0.1 >= change.fragments.lowerBound }.map { fragment, position in
                let role = position == change.fragments.lowerBound ? cq_write : change.fragments.contains(position) ? cq_remove : cq_shift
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
            return font.data.withUnsafeBytes { data in
                font.postScriptName.withCString { name in
                    font.unicodes.withUnsafeBufferPointer { unicodes in
                        font.glyphs.withUnsafeBufferPointer { glyphs in
                            font.widths.withUnsafeBufferPointer { widths in
                                var new = cq_new_font(
                                    data: data.bindMemory(to: UInt8.self).baseAddress, size: data.count, name: name, unicodes: unicodes.baseAddress,
                                    glyphs: glyphs.baseAddress, widths: widths.baseAddress, count: unicodes.count, flags: 32,
                                    italicAngle: font.italicAngle, ascent: font.ascent, descent: font.descent, capHeight: font.capHeight, stemV: 80,
                                    bbox: (font.box[0], font.box[1], font.box[2], font.box[3]), whole: whole ? 1 : 0)
                                return cq_replace_text(bytes, size, password, Int32(page), line, line.count, count, text, text.count, &new,
                                                       Int32(texts), Int32(images), out, outSize, error, capacity)
                            }
                        }
                    }
                }
            }
        }
    }
}
