import CoreText
import CQPDF
import Foundation

public struct SurgeonError: Error { public let message: String }

/// Edita una sola instrucción de la página con qpdf. No usa PDFium.
public enum Surgeon {
    private static func text(_ message: [CChar]) -> String {
        String(decoding: message.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    private static func run(_ f: (UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, UnsafeMutablePointer<Int>,
                                  UnsafeMutablePointer<CChar>) -> Int32) throws -> Data {
        var out: UnsafeMutablePointer<UInt8>?, n = 0, err = [CChar](repeating: 0, count: 256)
        guard f(&out, &n, &err) == 0, let out else { throw SurgeonError(message: text(err)) }
        defer { cq_free(out) }
        return Data(bytes: out, count: n)
    }
    private static func bytes<R>(_ d: Data, _ f: (UnsafePointer<UInt8>?) -> R) -> R {
        d.withUnsafeBytes { f($0.bindMemory(to: UInt8.self).baseAddress) }
    }
    public static func count(_ pdf: Data, page: Int) throws -> (texts: Int, images: Int) {
        var t: Int32 = 0, i: Int32 = 0, err = [CChar](repeating: 0, count: 256)
        guard bytes(pdf, { cq_count($0, pdf.count, Int32(page), &t, &i, &err, 256) }) == 0
        else { throw SurgeonError(message: text(err)) }
        return (Int(t), Int(i))
    }
    public static func deleteText(_ pdf: Data, page: Int, index: Int) throws -> Data {
        try run { o, n, e in bytes(pdf) { cq_edit_text($0, pdf.count, Int32(page), Int32(index), nil, nil, o, n, e, 256) } }
    }
    public static func deleteImage(_ pdf: Data, page: Int, index: Int) throws -> Data {
        try run { o, n, e in bytes(pdf) { cq_delete_image($0, pdf.count, Int32(page), Int32(index), o, n, e, 256) } }
    }
    public static func replaceText(_ pdf: Data, page: Int, index: Int, with s: String, font: Data) throws -> Data {
        guard let enc = s.data(using: .windowsCP1252),
              let desc = CTFontManagerCreateFontDescriptorFromData(font as CFData)
        else { throw SurgeonError(message: "texto o fuente no admitidos") }
        let ct = CTFontCreateWithFontDescriptor(desc, 1000, nil)
        let widths: [Int32] = (32...255).map { c in
            guard let u = String(data: Data([UInt8(c)]), encoding: .windowsCP1252)?.utf16.first else { return 0 }
            var ch = u, g = CGGlyph(0)
            guard CTFontGetGlyphsForCharacters(ct, &ch, &g, 1) else { return 0 }
            return Int32(CTFontGetAdvancesForGlyphs(ct, .horizontal, &g, nil, 1).rounded())
        }
        let text = enc.map { CChar(bitPattern: $0) } + [0]
        return try run { o, n, e in
            bytes(font) { fp in widths.withUnsafeBufferPointer { wp in
                var f = cq_font(data: fp, size: font.count, widths: wp.baseAddress)
                return bytes(pdf) { cq_edit_text($0, pdf.count, Int32(page), Int32(index), text, &f, o, n, e, 256) }
            } }
        }
    }
}
