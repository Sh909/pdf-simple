import CoreText
import Foundation

/// Rasgos de la fuente de un texto del PDF.
struct FontTraits: Equatable, Sendable {
    /// Nombre sin el prefijo de recorte: «ABCDEF+Arial-BoldMT» → «Arial-BoldMT».
    var name = ""
    var bold = false, italic = false, serif = false, mono = false

    init(name: String = "", flags: Int = 0, weight: Int = 0) {
        self.name = name.replacingOccurrences(of: "^[A-Z]{6}\\+", with: "", options: .regularExpression)
        let lower = self.name.lowercased()
        bold = weight >= 600 || ["bold", "black", "heavy", "semibold"].contains { lower.contains($0) }
            // Las japonesas numeran el grosor: W3 es normal y W6, negrita.
            || lower.range(of: "-w[6-9]$", options: .regularExpression) != nil
        italic = flags & 64 != 0 || lower.contains("italic") || lower.contains("oblique")
        serif = flags & 2 != 0 || ["times", "serif", "garamond", "georgia", "roman no9", "mincho", "hiramin", "ryumin", "myungjo", "songti"].contains { lower.contains($0) } && !lower.contains("sans")
        // Algunos PDF marcan como de ancho fijo fuentes que no lo son.
        mono = flags & 1 != 0 && !["helvetica", "arial", "times"].contains { lower.contains($0) } || lower.contains("courier") || lower.contains("mono")
    }
}

/// Fuente recortada a unas letras y lista para incrustar.
struct FontSubset: Sendable {
    let displayName: String
    let postScriptName: String
    let data: Data
    let unicodes: [UInt32], glyphs: [UInt16], widths: [Int32]
    let ascent: Int32, descent: Int32, capHeight: Int32, italicAngle: Int32, box: [Int32]
}

/// Busca fuentes para escribir letras que la del PDF no trae.
public struct FontLibrary: Sendable {
    let folder: URL?

    /// `folder` contiene las fuentes Liberation.
    public init(folder: URL?) { self.folder = folder }
    public static var bundled: FontLibrary { FontLibrary(folder: Bundle.main.resourceURL?.appendingPathComponent("Fonts")) }

    /// Primero la misma fuente, si está instalada y permite incrustarse; si no, la Liberation más parecida.
    /// Para japonés, chino y coreano, una del sistema. `upright`: letras que van derechas en una columna, con su forma vertical.
    func subset(for traits: FontTraits, text: [UInt32], upright: Set<UInt32> = []) -> FontSubset? {
        if upright.isEmpty {
            for url in [installed(traits).flatMap(url), liberation(traits)].compactMap({ $0 }) {
                if let data = try? Data(contentsOf: url), let subset = TrueTypeSubsetter.subset(data, unicodes: text) { return subset }
            }
        }
        guard text.contains(where: Script.isEastAsian) || !upright.isEmpty else { return nil }
        let same = installed(traits).map { [$0] } ?? []
        return (same + eastAsian(traits)).lazy.compactMap { OutlineFont.subset($0, unicodes: text, upright: upright) }.first
    }

    /// Fuentes del sistema que se pueden incrustar, de más a menos parecida. No están las mismas en todos los dispositivos.
    private func eastAsian(_ t: FontTraits) -> [CTFont] {
        let mincho = t.bold ? ["HiraMinProN-W6"] : ["HiraMinProN-W3"], gothic = t.bold ? ["HiraginoSans-W6", "HiraKakuProN-W6"] : ["HiraginoSans-W3", "HiraKakuProN-W3"]
        let korean = t.bold ? ["AppleSDGothicNeo-Bold"] : ["AppleSDGothicNeo-Regular"], chinese = ["STSongti-SC-Regular", "STHeitiSC-Light", "HiraginoSansGB-W3"]
        // Quien lee chino tradicional y no japonés espera las formas de sus letras.
        let first = Locale.preferredLanguages.map { Locale(identifier: $0).language }.first { ["ja", "zh", "yue"].contains($0.languageCode?.identifier) }
        let isTraditional = first?.script?.identifier == "Hant", songti = t.bold ? ["STSongti-TC-Bold"] : ["STSongti-TC-Regular"], heiti = t.bold ? ["STHeitiTC-Medium"] : ["STHeitiTC-Light"]
        return ((isTraditional ? (t.serif ? songti + heiti : heiti + songti) : []) + (t.serif ? mincho + gothic + ["AppleMyungjo"] : gothic + mincho) + korean + chinese).compactMap { name in
            let font = CTFontCreateWithName(name as CFString, 12, nil)
            return CTFontCopyPostScriptName(font) as String == name ? font : nil
        }
    }

    private func liberation(_ t: FontTraits) -> URL? {
        let family = t.mono ? "Mono" : t.serif ? "Serif" : "Sans"
        let style = t.bold ? (t.italic ? "BoldItalic" : "Bold") : (t.italic ? "Italic" : "Regular")
        return folder?.appendingPathComponent("Liberation\(family)-\(style).ttf")
    }

    private func installed(_ t: FontTraits) -> CTFont? {
        guard !t.name.isEmpty else { return nil }
        let exact = CTFontCreateWithName(t.name as CFString, 12, nil)
        if CTFontCopyPostScriptName(exact) as String == t.name { return exact }
        // Word escribe «Times New Roman,Bold»: familia y estilo por separado.
        let family = t.name.split(separator: ",")[0].trimmingCharacters(in: .whitespaces)
        var symbolic: CTFontSymbolicTraits = []
        if t.bold { symbolic.insert(.traitBold) }
        if t.italic { symbolic.insert(.traitItalic) }
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: family, kCTFontTraitsAttribute: [kCTFontSymbolicTrait: symbolic.rawValue],
        ] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
        guard (CTFontCopyFamilyName(font) as String).caseInsensitiveCompare(family) == .orderedSame,
              CTFontGetSymbolicTraits(font).intersection([.traitBold, .traitItalic]) == symbolic else { return nil }
        return font
    }

    private func url(_ font: CTFont) -> URL? { CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL }
}

/// Conserva solo los contornos de las letras usadas, sin renumerarlas.
enum TrueTypeSubsetter {
    static func subset(_ font: Data, unicodes: [UInt32]) -> FontSubset? {
        let bytes = [UInt8](font)
        func u16(_ i: Int) -> Int { i + 1 < bytes.count ? Int(bytes[i]) << 8 | Int(bytes[i + 1]) : 0 }
        func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }
        guard bytes.count > 12, [0x0001_0000, 0x7472_7565].contains(u32(0)) else { return nil }
        var tables: [String: Range<Int>] = [:]
        for i in 0..<u16(4) {
            let entry = 12 + 16 * i, start = u32(entry + 8), length = u32(entry + 12)
            guard entry + 16 <= bytes.count, start + length <= bytes.count else { return nil }
            tables[String(decoding: bytes[entry..<entry + 4], as: UTF8.self)] = start..<start + length
        }
        guard let head = tables["head"], let loca = tables["loca"], let glyf = tables["glyf"], let maxp = tables["maxp"],
              tables["hhea"] != nil, tables["hmtx"] != nil, tables["fvar"] == nil else { return nil }
        // Permiso de incrustación del fabricante: solo instalable (0) o editable (8), y con recorte.
        if let os2 = tables["OS/2"] {
            let type = u16(os2.lowerBound + 8)
            guard type & 0xF == 0 || type & 8 != 0, type & 0x300 == 0 else { return nil }
        }
        guard let descriptor = CTFontManagerCreateFontDescriptorFromData(font as CFData) else { return nil }
        let ct = CTFontCreateWithFontDescriptor(descriptor, 1000, nil)

        var unique: [UInt32] = [], glyphs: [UInt16] = [], widths: [Int32] = []
        for unicode in unicodes where !unique.contains(unicode) {
            guard let scalar = Unicode.Scalar(unicode) else { return nil }
            var characters = Array(String(scalar).utf16), found = [CGGlyph](repeating: 0, count: characters.count)
            guard CTFontGetGlyphsForCharacters(ct, &characters, &found, characters.count), found[0] != 0 else { return nil }
            unique.append(unicode)
            glyphs.append(found[0])
            widths.append(Int32(CTFontGetAdvancesForGlyphs(ct, .horizontal, &found, nil, 1).rounded()))
        }

        let count = u16(maxp.lowerBound + 4), long = u16(head.lowerBound + 50) == 1
        func outline(_ g: Int) -> Range<Int>? {
            guard g < count else { return nil }
            let a = long ? u32(loca.lowerBound + 4 * g) : 2 * u16(loca.lowerBound + 2 * g)
            let b = long ? u32(loca.lowerBound + 4 * g + 4) : 2 * u16(loca.lowerBound + 2 * g + 2)
            guard a <= b, glyf.lowerBound + b <= glyf.upperBound else { return nil }
            return glyf.lowerBound + a..<glyf.lowerBound + b
        }
        // Las letras acentuadas suelen componerse de otras (n + tilde).
        var keep: Set<Int> = [0], queue = glyphs.map(Int.init)
        while let g = queue.popLast() {
            guard keep.insert(g).inserted, let range = outline(g), range.count > 10, u16(range.lowerBound) >= 0x8000 else { continue }
            var i = range.lowerBound + 10
            while i + 4 <= range.upperBound {
                let flags = u16(i)
                queue.append(u16(i + 2))
                i += 4 + (flags & 1 != 0 ? 4 : 2) + (flags & 8 != 0 ? 2 : flags & 0x40 != 0 ? 4 : flags & 0x80 != 0 ? 8 : 0)
                if flags & 0x20 == 0 { break }
            }
        }
        var newGlyf = Data(), newLoca = Data()
        func append32(_ v: Int, to d: inout Data) { d.append(contentsOf: [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)]) }
        for g in 0..<count {
            append32(newGlyf.count, to: &newLoca)
            guard keep.contains(g), let range = outline(g) else { continue }
            newGlyf.append(contentsOf: bytes[range])
            while newGlyf.count % 4 != 0 { newGlyf.append(0) }
        }
        append32(newGlyf.count, to: &newLoca)

        var parts: [(tag: String, data: Data)] = []
        for tag in ["cvt ", "fpgm", "glyf", "head", "hhea", "hmtx", "loca", "maxp", "prep"] {
            switch tag {
            case "glyf": parts.append((tag, newGlyf))
            case "loca": parts.append((tag, newLoca))
            default:
                guard let range = tables[tag] else { continue }
                var part = Data(bytes[range])
                if tag == "head" { part.replaceSubrange(50..<52, with: [0, 1]); part.replaceSubrange(8..<12, with: [0, 0, 0, 0]) }
                parts.append((tag, part))
            }
        }
        let box = CTFontGetBoundingBox(ct)
        return FontSubset(
            displayName: CTFontCopyFullName(ct) as String, postScriptName: CTFontCopyPostScriptName(ct) as String, data: assemble(parts),
            unicodes: unique, glyphs: glyphs, widths: widths, ascent: Int32(CTFontGetAscent(ct)), descent: -Int32(CTFontGetDescent(ct)),
            capHeight: Int32(CTFontGetCapHeight(ct)), italicAngle: Int32(CTFontGetSlantAngle(ct)),
            box: [box.minX, box.minY, box.maxX, box.maxY].map { Int32($0) })
    }

    /// Archivo TrueType con esas tablas, que van en orden alfabético.
    static func assemble(_ parts: [(tag: String, data: Data)]) -> Data {
        func append32(_ v: Int, to d: inout Data) { d.append(contentsOf: [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)]) }
        func append16(_ v: Int, to d: inout Data) { d.append(contentsOf: [UInt8(v >> 8 & 255), UInt8(v & 255)]) }
        var out = Data(), body = Data(), power = 1, log = 0
        while power * 2 <= parts.count { power *= 2; log += 1 }
        append32(0x0001_0000, to: &out)
        for v in [parts.count, power * 16, log, (parts.count - power) * 16] { append16(v, to: &out) }
        for (tag, part) in parts {
            var padded = part
            while padded.count % 4 != 0 { padded.append(0) }
            var sum: UInt32 = 0
            padded.withUnsafeBytes { raw in for i in stride(from: 0, to: raw.count, by: 4) { sum &+= UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self)) } }
            out.append(contentsOf: tag.utf8)
            append32(Int(sum), to: &out)
            append32(12 + 16 * parts.count + body.count, to: &out)
            append32(part.count, to: &out)
            body.append(padded)
        }
        return out + body
    }
}
