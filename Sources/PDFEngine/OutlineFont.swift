import CoreGraphics
import CoreText
import Foundation

/// Fuente TrueType hecha con los contornos de unas letras. Sirve para las que no se pueden recortar, como las japonesas del sistema.
enum OutlineFont {
    private static let em = 2048

    static func subset(_ base: CTFont, unicodes: [UInt32], upright: Set<UInt32> = []) -> FontSubset? {
        // Permiso de incrustación del fabricante: solo instalable (0) o editable (8), y con recorte.
        if let os2 = CTFontCopyTable(base, CTFontTableTag(kCTFontTableOS2), []) as Data?, os2.count > 9 {
            let type = Int(os2[8]) << 8 | Int(os2[9])
            guard type & 0xF == 0 || type & 8 != 0, type & 0x300 == 0 else { return nil }
        }
        let font = CTFontCreateCopyWithAttributes(base, CGFloat(em), nil, nil)
        var unique: [UInt32] = [], widths: [Int32] = [], glyf = Data(), loca = Data(), hmtx = Data(), most = (points: 0, contours: 0, width: 0)
        var frame = CGRect.null
        func add(_ outline: Data, width: Int) {
            append32(glyf.count, to: &loca)
            glyf.append(outline)
            while glyf.count % 4 != 0 { glyf.append(0) }
            append16(width, to: &hmtx)
            append16(0, to: &hmtx)
            most.width = max(most.width, width)
        }
        add(Data(), width: em)
        for unicode in unicodes where !unique.contains(unicode) {
            guard let scalar = Unicode.Scalar(unicode), let glyph = glyph(for: scalar, in: font, isUpright: upright.contains(unicode)) else { return nil }
            var one = glyph
            let width = CTFontGetAdvancesForGlyphs(font, .horizontal, &one, nil, 1), contours = CTFontCreatePathForGlyph(font, glyph, nil).map(contours) ?? []
            // Un emoji no tiene contorno: es una imagen.
            guard !contours.isEmpty || scalar.properties.isWhitespace else { return nil }
            let (outline, box) = encode(contours)
            if !box.isNull { frame = frame.union(box) }
            most.points = max(most.points, contours.reduce(0) { $0 + $1.count })
            most.contours = max(most.contours, contours.count)
            unique.append(unicode)
            widths.append(Int32((width * 1000 / CGFloat(em)).rounded()))
            add(outline, width: Int(width.rounded()))
        }
        append32(glyf.count, to: &loca)
        guard !unique.isEmpty, unique.count < 60_000 else { return nil }
        if frame.isNull { frame = CGRect(x: 0, y: 0, width: 1, height: 1) }
        let scale = 1000 / CGFloat(em), ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font), count = unique.count + 1

        var head = Data(), hhea = Data(), maxp = Data()
        for v in [0x0001_0000, 0x0001_0000, 0, 0x5F0F_3CF5] { append32(v, to: &head) }
        append16(3, to: &head)
        append16(em, to: &head)
        for _ in 0..<4 { append32(0, to: &head) }
        for v in [frame.minX, frame.minY, frame.maxX, frame.maxY] { append16(Int(v.rounded()), to: &head) }
        for v in [0, 8, 2, 1, 0] { append16(v, to: &head) }
        append32(0x0001_0000, to: &hhea)
        for v in [Int(ascent), -Int(descent), 0, most.width, 0, 0, Int(frame.maxX), 1, 0, 0, 0, 0, 0, 0, 0, count] { append16(v, to: &hhea) }
        append32(0x0001_0000, to: &maxp)
        for v in [count, most.points, most.contours, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0] { append16(v, to: &maxp) }
        let data = TrueTypeSubsetter.assemble([("glyf", glyf), ("head", head), ("hhea", hhea), ("hmtx", hmtx), ("loca", loca), ("maxp", maxp)])
        return FontSubset(
            displayName: CTFontCopyFullName(base) as String, postScriptName: CTFontCopyPostScriptName(base) as String, data: data,
            unicodes: unique, glyphs: (1..<count).map(UInt16.init), widths: widths, ascent: Int32(ascent * scale), descent: -Int32(descent * scale),
            capHeight: Int32(CTFontGetCapHeight(font) * scale), italicAngle: Int32(CTFontGetSlantAngle(font)),
            box: [frame.minX, frame.minY, frame.maxX, frame.maxY].map { Int32($0 * scale) })
    }

    private static func append16(_ v: Int, to d: inout Data) { d.append(contentsOf: [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]) }
    private static func append32(_ v: Int, to d: inout Data) { append16(v >> 16, to: &d); append16(v, to: &d) }

    private static func glyph(for scalar: Unicode.Scalar, in font: CTFont, isUpright: Bool) -> CGGlyph? {
        var units = Array(String(scalar).utf16), found = [CGGlyph](repeating: 0, count: units.count)
        guard CTFontGetGlyphsForCharacters(font, &units, &found, units.count), found[0] != 0 else { return nil }
        guard isUpright else { return found[0] }
        // CoreText elige la forma vertical de comas, corchetes o rayas.
        let text = NSAttributedString(string: String(scalar), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTVerticalFormsAttributeName as String): true,
        ])
        guard let run = (CTLineGetGlyphRuns(CTLineCreateWithAttributedString(text)) as? [CTRun])?.first, CTRunGetGlyphCount(run) == 1,
              let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] as CFTypeRef?, CFGetTypeID(used) == CTFontGetTypeID(),
              CTFontCopyPostScriptName(unsafeDowncast(used, to: CTFont.self)) == CTFontCopyPostScriptName(font) else { return found[0] }
        var glyph: CGGlyph = 0
        CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
        return glyph == 0 ? found[0] : glyph
    }

    private typealias Point = (x: Int, y: Int, isOn: Bool)

    /// Contornos con curvas cuadráticas, las únicas de TrueType.
    private static func contours(_ path: CGPath) -> [[Point]] {
        var all: [[Point]] = [], pen = CGPoint.zero
        func add(_ p: CGPoint, _ isOn: Bool) { if !all.isEmpty { all[all.count - 1].append((Int(p.x.rounded()), Int(p.y.rounded()), isOn)) } }
        path.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: all.append([]); add(p[0], true); pen = p[0]
            case .addLineToPoint: add(p[0], true); pen = p[0]
            case .addQuadCurveToPoint: add(p[0], false); add(p[1], true); pen = p[1]
            case .addCurveToPoint:
                let (a, b, c, d) = (pen, p[0], p[1], p[2])
                // Una cúbica se parte hasta que la diferencia no llega a media unidad.
                let error = 0.0481 * hypot(d.x - 3 * c.x + 3 * b.x - a.x, d.y - 3 * c.y + 3 * b.y - a.y), parts = max(1, Int(cbrt(error / 0.5).rounded(.up)))
                func at(_ t: CGFloat) -> CGPoint {
                    let u = 1 - t, (i, j, k, l) = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
                    return CGPoint(x: i * a.x + j * b.x + k * c.x + l * d.x, y: i * a.y + j * b.y + k * c.y + l * d.y)
                }
                func slope(_ t: CGFloat) -> CGPoint {
                    let u = 1 - t
                    return CGPoint(x: 3 * (u * u * (b.x - a.x) + 2 * u * t * (c.x - b.x) + t * t * (d.x - c.x)),
                                   y: 3 * (u * u * (b.y - a.y) + 2 * u * t * (c.y - b.y) + t * t * (d.y - c.y)))
                }
                for i in 0..<parts {
                    let t0 = CGFloat(i) / CGFloat(parts), t1 = CGFloat(i + 1) / CGFloat(parts), h = (t1 - t0) / 3
                    let from = at(t0), to = at(t1), out = slope(t0), back = slope(t1)
                    let c1 = CGPoint(x: from.x + h * out.x, y: from.y + h * out.y), c2 = CGPoint(x: to.x - h * back.x, y: to.y - h * back.y)
                    add(CGPoint(x: (3 * (c1.x + c2.x) - from.x - to.x) / 4, y: (3 * (c1.y + c2.y) - from.y - to.y) / 4), false)
                    add(to, true)
                }
                pen = d
            case .closeSubpath: break
            @unknown default: break
            }
        }
        return all.compactMap { contour in
            var c = contour
            if c.count > 1, let first = c.first, let last = c.last, last.isOn, first.x == last.x, first.y == last.y { c.removeLast() }
            return c.count > 1 ? c : nil
        }
    }

    private static func encode(_ contours: [[Point]]) -> (data: Data, box: CGRect) {
        let points = contours.flatMap { $0 }
        guard let first = points.first else { return (Data(), .null) }
        let box = points.reduce((first.x, first.y, first.x, first.y)) { (min($0.0, $1.x), min($0.1, $1.y), max($0.2, $1.x), max($0.3, $1.y)) }
        var d = Data()
        for v in [contours.count, box.0, box.1, box.2, box.3] { append16(v, to: &d) }
        var end = -1
        for c in contours { end += c.count; append16(end, to: &d) }
        append16(0, to: &d)
        for p in points { d.append(p.isOn ? 1 : 0) }
        var last = 0
        for p in points { append16(p.x - last, to: &d); last = p.x }
        last = 0
        for p in points { append16(p.y - last, to: &d); last = p.y }
        return (d, CGRect(x: box.0, y: box.1, width: box.2 - box.0, height: box.3 - box.1))
    }
}
