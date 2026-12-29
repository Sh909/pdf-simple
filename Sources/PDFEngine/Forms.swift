import CoreGraphics
import CPDFium
import CQPDF
import Foundation

/// Recuadro de un formulario. Varios con el mismo nombre son el mismo campo y comparten valor.
public struct FormField: Sendable, Equatable, Decodable {
    public enum Kind: String, Sendable, Decodable { case text, check, radio, choice, list }
    public struct Option: Sendable, Equatable, Decodable { public let value, label: String }
    public let page: Int
    /// Posición entre las anotaciones de la página.
    let annotation: Int
    public let name: String
    /// Descripción para el usuario, si el autor la puso.
    public let label: String
    public let kind: Kind
    /// Lo escrito, las opciones elegidas o el estado activado. Vacío si no hay nada.
    public let values: [String]
    /// En casillas y opciones, el valor que toma al activarse.
    public let state: String
    public let options: [Option]
    public let maxLength: Int
    public let isReadOnly: Bool, isRequired: Bool, isMultiline: Bool, isComb: Bool, isEditable: Bool, allowsMultiple: Bool
    /// 0 izquierda, 1 centro, 2 derecha.
    public let alignment: Int
    let firstOption: Int
    /// 0: el tamaño se ajusta al recuadro.
    public let fontSize: CGFloat
    let fontName: String
    /// Medidas en el sentido en que se lee.
    public let width: CGFloat, height: CGFloat
    let border: CGFloat
    let rect: [CGFloat]
    /// Posición en puntos de la vista.
    public internal(set) var bounds = CGRect.null

    private enum CodingKeys: String, CodingKey {
        case page, annotation, name, label, kind, values, state, options, maxLength, isReadOnly, isRequired, isMultiline, isComb, isEditable
        case allowsMultiple, alignment, firstOption, fontSize, fontName, width, height, border, rect
    }

    public var id: String { "campo-\(page)-\(annotation)" }
    public var isOn: Bool { !values.isEmpty && (kind == .check || kind == .radio) }
    public var isWritable: Bool { kind == .text || isEditable }
    /// Texto que muestra: en las listas, el de la opción y no su valor interno.
    public var shownText: String { values.map(label(for:)).joined(separator: ", ") }
    public func label(for value: String) -> String { options.first { $0.value == value }?.label ?? value }
    /// El mismo recuadro, aunque hayan cambiado su valor o las demás anotaciones de la página.
    public func isSame(as other: FormField) -> Bool { page == other.page && name == other.name && rect == other.rect }
}

struct Form: Sendable, Decodable {
    var fields: [FormField] = []
    /// Algunos campos se calculan con instrucciones del documento, que esta app no ejecuta.
    var calculates = false
}

/// Coloca el texto dentro de un campo.
enum FieldLayout {
    struct Line: Equatable { var text: [UInt32]; var x: CGFloat; var y: CGFloat; var size: CGFloat; var fill = CGRect.zero }

    static func unicodes(_ text: String) -> [UInt32] {
        text.precomposedStringWithCanonicalMapping.unicodeScalars.map { $0.value == 0xA0 || $0.value == 9 ? 32 : $0.value }
    }

    static func lines(_ field: FormField, values: [String], font: FontSubset) -> [Line] {
        let widths = Dictionary(uniqueKeysWithValues: zip(font.unicodes, font.widths.map { CGFloat($0) / 1000 }))
        func measure(_ text: some Sequence<UInt32>) -> CGFloat { text.reduce(0) { $0 + (widths[$1] ?? 0) } }
        // La fuente trae más aire del que necesita: se reparte con las medidas habituales.
        let ascent = min(CGFloat(font.ascent) / 1000, 0.93), descent = max(CGFloat(font.descent) / 1000, -0.25), leading: CGFloat = 1.16
        let w = field.width, h = field.height, margin = max(2, 2 * field.border), inner = max(1, w - 2 * margin)
        func x(_ width: CGFloat) -> CGFloat {
            switch field.alignment {
            case 1: max(margin, (w - width) / 2)
            case 2: max(margin, w - margin - width)
            default: margin
            }
        }
        func centered(_ size: CGFloat) -> CGFloat { (h - (ascent - descent) * size) / 2 - descent * size }

        if field.kind == .list {
            let size = field.fontSize > 0 ? field.fontSize : 12, step = size * leading
            // Que se vea la primera elegida.
            let visible = max(1, Int((h - 2 * margin) / step)), chosen = field.options.firstIndex { values.contains($0.value) } ?? 0
            let first = (field.firstOption..<field.firstOption + visible).contains(chosen) ? field.firstOption : max(0, min(chosen, field.options.count - visible))
            return field.options.dropFirst(first).prefix(visible).enumerated().map { row, option in
                let bottom = h - margin - step * CGFloat(row + 1), text = unicodes(option.label)
                let fill = values.contains(option.value) ? CGRect(x: field.border, y: bottom, width: w - 2 * field.border, height: step) : .zero
                return Line(text: text, x: x(measure(text) * size), y: bottom - descent * size + (step - (ascent - descent) * size) / 2, size: size, fill: fill)
            }
        }
        let text = field.kind == .choice ? values.map(field.label(for:)).joined() : values.first ?? ""
        guard !text.isEmpty else { return [] }
        if field.isMultiline {
            var size = field.fontSize > 0 ? field.fontSize : 12
            var rows = wrap(text, to: inner / size, measure)
            while field.fontSize <= 0, size > 4, CGFloat(rows.count) * size * leading > h - 2 * margin {
                size -= 0.5
                rows = wrap(text, to: inner / size, measure)
            }
            return rows.enumerated().compactMap { row, letters in
                letters.isEmpty ? nil : Line(text: letters, x: x(measure(letters) * size), y: h - margin - ascent * size - CGFloat(row) * size * leading, size: size)
            }
        }
        let letters = unicodes(text.map { $0.isNewline ? " " : String($0) }.joined())
        if field.isComb, field.maxLength > 0 {
            let cell = w / CGFloat(field.maxLength), size = field.fontSize > 0 ? field.fontSize : max(4, min(0.7 * h, 1.2 * cell))
            let empty = max(0, field.maxLength - letters.count), start = field.alignment == 1 ? empty / 2 : field.alignment == 2 ? empty : 0
            return letters.enumerated().map { i, letter in
                Line(text: [letter], x: (CGFloat(start + i) + 0.5) * cell - measure([letter]) * size / 2, y: centered(size), size: size)
            }
        }
        let natural = measure(letters), size = field.fontSize > 0 ? field.fontSize : max(4, min(0.7 * h, natural > 0 ? inner / natural : .infinity))
        return [Line(text: letters, x: x(natural * size), y: centered(size), size: size)]
    }

    /// Reparte el texto en líneas por palabras; una palabra más larga que la línea se parte.
    static func wrap(_ text: String, to width: CGFloat, _ measure: ([UInt32]) -> CGFloat) -> [[UInt32]] {
        text.replacingOccurrences(of: "\r\n", with: "\n").split(omittingEmptySubsequences: false) { $0.isNewline }.flatMap { paragraph -> [[UInt32]] in
            var rows: [[UInt32]] = [], row: [UInt32] = [], used: CGFloat = 0
            for word in unicodes(String(paragraph)).split(separator: 32, omittingEmptySubsequences: false).map(Array.init) {
                let space: [UInt32] = row.isEmpty ? [] : [32], size = measure(space + word)
                if used + size <= width { row += space + word; used += size; continue }
                if !row.isEmpty { rows.append(row) }
                (row, used) = ([], 0)
                for letter in word {
                    let one = measure([letter])
                    if used + one > width, !row.isEmpty { rows.append(row); (row, used) = ([], 0) }
                    row.append(letter)
                    used += one
                }
            }
            return rows + [row]
        }
    }
}

extension PDFEngine {
    func form() async throws -> Form {
        if let knownForm { return knownForm }
        guard FPDF_GetFormType(document) != FORMTYPE_NONE else { knownForm = Form(); return Form() }
        // Si qpdf no puede leerlo, el resto de la página se puede seguir editando.
        var found = await Task.detached(priority: .userInitiated) { [self] () -> Form in
            guard let data = try? output({ bytes, size, password, out, outSize, error, capacity in
                cq_list_fields(bytes, size, password, out, outSize, error, capacity)
            }) else { return Form() }
            return (try? JSONDecoder().decode(Form.self, from: data)) ?? Form()
        }.value
        var transforms: [Int: CGAffineTransform] = [:]
        for i in found.fields.indices {
            let field = found.fields[i]
            guard pageSizes.indices.contains(field.page), field.rect.count == 4 else { continue }
            let toView = try transforms[field.page] ?? viewToPage(page: field.page).inverted()
            transforms[field.page] = toView
            let r = field.rect
            found.fields[i].bounds = CGRect(x: min(r[0], r[2]), y: min(r[1], r[3]), width: abs(r[2] - r[0]), height: abs(r[3] - r[1])).applying(toView)
        }
        knownForm = found
        return found
    }

    public nonisolated var calculatesFields: Bool { get async { (try? await form().calculates) ?? false } }

    /// El campo con su valor actual y las páginas donde se ve.
    public nonisolated func current(_ field: FormField) async throws -> (field: FormField, pages: [Int])? {
        let all = try await form().fields.filter { $0.name == field.name }
        return all.first { $0.isSame(as: field) }.map { ($0, Array(Set(all.map(\.page))).sorted()) }
    }

    /// Cambia el valor de un campo en todos los sitios donde aparece.
    public nonisolated func filling(_ old: FormField, with wanted: [String], fonts: FontLibrary) async throws -> PDFEngine {
        let all = try await form().fields.filter { $0.name == old.name }
        guard let field = all.first(where: { $0.isSame(as: old) }), !field.isReadOnly else { throw PDFError.edit("El campo ya no está.") }
        var values = wanted.filter { !$0.isEmpty }
        if field.kind == .text {
            values = values.map { text in
                let clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                let one = field.isMultiline ? clean : clean.replacingOccurrences(of: "\n", with: " ")
                return field.maxLength > 0 ? String(one.prefix(field.maxLength)) : one
            }
        }
        if values == field.values { return self }

        var placed: [(field: FormField, line: FieldLayout.Line)] = [], font: FontSubset?
        if field.kind != .check, field.kind != .radio {
            // Los espacios y los saltos de línea no necesitan letra propia, pero el espacio se mide.
            let letters = values.map(field.label(for:)).joined() + (field.kind == .list ? field.options.map(\.label).joined() : "") + " "
            guard let found = fonts.subset(for: FontTraits(name: field.fontName), text: FieldLayout.unicodes(letters.filter { !$0.isNewline })) else { throw PDFError.missingGlyphs }
            font = found
            placed = all.filter { $0.kind != .check && $0.kind != .radio }.flatMap { box in FieldLayout.lines(box, values: values, font: found).map { (box, $0) } }
        }
        let data = try await Task.detached(priority: .userInitiated) { [self, placed, font, values] in
            try fill(field, values, placed, font)
        }.value
        let result = try await PDFEngine(data: data, password: password), after = try await result.form().fields
        guard result.pageSizes == pageSizes, after.count == (try await form().fields.count),
              let new = after.first(where: { $0.page == field.page && $0.annotation == field.annotation }), new.values == values
        else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        return result
    }

    private nonisolated func fill(_ field: FormField, _ values: [String], _ placed: [(field: FormField, line: FieldLayout.Line)], _ font: FontSubset?) throws -> Data {
        // Todas las letras seguidas: las líneas de C apuntan a su tramo.
        let letters = placed.flatMap(\.line.text)
        let texts = values.map { strdup($0) }
        defer { texts.forEach { free($0) } }
        return try letters.withUnsafeBufferPointer { letters in
            var position = 0
            let lines = placed.map { box, line in
                defer { position += line.text.count }
                return cq_line(page: Int32(box.page), annotation: Int32(box.annotation), size: line.size, x: line.x, y: line.y,
                               text: letters.baseAddress.map { $0 + position }, length: line.text.count,
                               fill: (line.fill.minX, line.fill.minY, line.fill.width, line.fill.height))
            }
            let pointers = texts.map { UnsafePointer($0) }
            return try output { bytes, size, password, out, outSize, error, capacity in
                func call(_ font: UnsafePointer<cq_new_font>?) -> Int32 {
                    cq_fill_field(bytes, size, password, Int32(field.page), Int32(field.annotation), field.name, pointers, pointers.count,
                                  lines, lines.count, font, out, outSize, error, capacity)
                }
                return font.map { $0.withC(whole: true) { call($0) } } ?? call(nil)
            }
        }
    }
}
