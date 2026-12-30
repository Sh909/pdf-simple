import CoreGraphics
import CoreText
import CPDFium
import CQPDF
import Foundation

/// PDFium no es seguro entre hilos: todas sus llamadas pasan por este actor.
@globalActor public actor PDFActor {
    public static let shared = PDFActor()
}

@PDFActor public enum PDFLibrary {
    private static var started = false

    /// Prepara PDFium. Se puede llamar varias veces.
    public static func start() {
        guard !started else { return }
        FPDF_InitLibrary()
        // Duran lo que dure la app.
        let widths = UnsafeMutableBufferPointer<Int32>.allocate(capacity: standardWidths.count)
        _ = widths.initialize(from: standardWidths)
        cq_set_standard_widths(widths.baseAddress)
        started = true
    }

    /// Anchuras de las fuentes que un PDF puede usar sin decir cuánto miden sus letras.
    private static let standardWidths: [Int32] = ["Helvetica", "Helvetica-Bold", "TimesNewRomanPSMT", "TimesNewRomanPS-BoldMT",
                                                             "TimesNewRomanPS-ItalicMT", "TimesNewRomanPS-BoldItalicMT"].flatMap { name -> [Int32] in
        let font = CTFontCreateWithName(name as CFString, 1000, nil)
        return (32...255).map { code in
            guard let text = String(bytes: [UInt8(code)], encoding: .windowsCP1252), text.utf16.count == 1 else { return -1 }
            var letter = Array(text.utf16), glyph: CGGlyph = 0, size = CGSize.zero
            guard CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1) else { return -1 }
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &size, 1)
            return Int32(size.width.rounded())
        }
    }
}
