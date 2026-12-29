// Dibuja Resources/AppIcon.icns y el icono de iPhone y iPad. Uso: swift scripts/make-icon.swift (solo si cambia el diseño).
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

/// Contorno de un texto, engordado con bordes redondos y encajado en un ancho y un centro.
func outline(_ text: String, font name: String, width: CGFloat, center: CGPoint, grow: CGFloat = 0, tracking: CGFloat = 0, tilt: CGFloat = 0) -> CGPath {
    let font = NSFont(name: name, size: 300)!
    precondition(font.fontName == name, "Falta la fuente \(name)")
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .kern: tracking]))
    var shape: CGPath = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        for i in 0..<CTRunGetGlyphCount(run) {
            var glyph = CGGlyph(), position = CGPoint.zero
            CTRunGetGlyphs(run, CFRange(location: i, length: 1), &glyph)
            CTRunGetPositions(run, CFRange(location: i, length: 1), &position)
            var move = CGAffineTransform(translationX: position.x, y: position.y)
            guard var letter = CTFontCreatePathForGlyph(font, glyph, &move) else { continue }
            if grow > 0 { letter = letter.union(letter.copy(strokingWithWidth: grow, lineCap: .round, lineJoin: .round, miterLimit: 1)) }
            shape = shape.union(letter)
        }
    }
    var turn = CGAffineTransform(rotationAngle: tilt)
    shape = shape.copy(using: &turn)!
    let bounds = shape.boundingBoxOfPath, scale = width / bounds.width
    var fit = CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: scale, y: scale).translatedBy(x: -bounds.midX, y: -bounds.midY)
    return shape.copy(using: &fit)!
}

/// `full`: sin la placa redondeada ni transparencia, porque iOS recorta el icono él mismo.
func draw(_ side: Int, full: Bool = false) -> Data {
    let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: (full ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
    let k = CGFloat(side) / 1024 * (full ? 1024 / 824 : 1)
    c.scaleBy(x: k, y: k)
    if full { c.translateBy(x: -100, y: -100) }
    let all = CGRect(x: -200, y: -200, width: 1424, height: 1424)
    func gradient(_ stops: [CGColor], _ from: CGPoint, _ to: CGPoint) {
        c.drawLinearGradient(CGGradient(colorsSpace: space, colors: stops as CFArray, locations: nil)!, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ hex: Int, _ alpha: CGFloat) {
        let p = CGPoint(x: x, y: y)
        c.drawRadialGradient(CGGradient(colorsSpace: space, colors: [color(hex, alpha), color(hex, 0)] as CFArray, locations: nil)!, startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
    }
    func inside(_ path: CGPath, _ body: () -> Void) { c.saveGState(); c.addPath(path); c.clip(); body(); c.restoreGState() }
    func shadow(_ path: CGPath, dy: CGFloat, blur: CGFloat, _ tint: CGColor) {
        c.saveGState()
        // Solo la sombra: la forma se pinta fuera del lienzo.
        c.setShadow(offset: CGSize(width: 3000 * k, height: dy * k), blur: blur * k, color: tint)
        c.translateBy(x: -3000, y: 0); c.addPath(path); c.setFillColor(color(0)); c.fillPath()
        c.restoreGState()
    }
    /// Luz o sombra que entra desde el borde hacia dentro.
    func edge(_ path: CGPath, dx: CGFloat = 0, dy: CGFloat, blur: CGFloat, _ tint: CGColor) {
        inside(path) {
            c.setShadow(offset: CGSize(width: (3000 + dx) * k, height: dy * k), blur: blur * k, color: tint)
            c.translateBy(x: -3000, y: 0); c.addRect(all); c.addPath(path); c.setFillColor(color(0)); c.fillPath(using: .evenOdd)
        }
    }
    // Placa
    let plate = full ? CGPath(rect: CGRect(x: 100, y: 100, width: 824, height: 824), transform: nil)
        : CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    if !full { shadow(plate, dy: -10, blur: 22, color(0x5A1016, 0.35)) }
    inside(plate) {
        gradient([color(0xFF9A92), color(0xF4544F), color(0xCF1B2B)], CGPoint(x: 400, y: 924), CGPoint(x: 620, y: 100))
        glow(300, 900, 520, 0xFFFFFF, 0.3); glow(860, 160, 460, 0xC01026, 0.5)
    }
    if !full { edge(plate, dy: -6, blur: 10, color(0xFFFFFF, 1)); edge(plate, dy: 8, blur: 22, color(0xCF1B2B, 0.5)) }
    /// Filo de luz: brilla arriba a la izquierda y abajo a la derecha, como el vidrio de macOS.
    func rim(_ path: CGPath, _ width: CGFloat, _ strength: CGFloat) {
        let b = path.boundingBoxOfPath
        inside(path) {
            c.addPath(path.copy(strokingWithWidth: width * 2, lineCap: .round, lineJoin: .round, miterLimit: 1)); c.clip()
            gradient([color(0xFFFFFF, strength), color(0xFFFFFF, strength * 0.25), color(0xFFFFFF, strength * 0.1), color(0xFFFFFF, strength * 0.75)],
                     CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.minY))
        }
    }
    // Hoja recta con la esquina doblada. En 16 y 32 píxeles «Simple» no se leería: solo PDF, más grande.
    let small = side <= 32
    let (l, r, d, u) = small ? (CGFloat(172), CGFloat(852), CGFloat(172), CGFloat(852)) : (CGFloat(222), CGFloat(802), CGFloat(152), CGFloat(872))
    let cut: CGFloat = small ? 150 : 184
    // La solapa es la propia esquina de la hoja, reflejada sobre la línea del doblez: mide justo lo que falta.
    let whole = CGPath(roundedRect: CGRect(x: l, y: d, width: r - l, height: u - d), cornerWidth: 72, cornerHeight: 72, transform: nil)
    let beyond = CGMutablePath()
    beyond.addLines(between: [CGPoint(x: r - cut - 100, y: u + 100), CGPoint(x: r + 100, y: u + 100), CGPoint(x: r + 100, y: u - cut - 100)])
    beyond.closeSubpath()
    let crease = r + u - cut
    var mirror = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: crease, ty: crease)
    let fold = whole.intersection(beyond).copy(using: &mirror)!
    var sheet = whole.subtracting(beyond)
    // Las letras son huecos de la hoja: por ellos se ven el fondo y la sombra que la hoja le proyecta.
    sheet = sheet.subtracting(outline("PDF", font: "ArialRoundedMTBold", width: small ? 610 : 480, center: CGPoint(x: 512, y: small ? 480 : 546), grow: 26, tracking: 2))
    if !small {
        sheet = sheet.subtracting(outline("Simple", font: "SignPainter-HouseScript", width: 440, center: CGPoint(x: 512, y: 310), grow: 9, tilt: 0.07))
    }
    shadow(sheet, dy: -16, blur: 34, color(0x5E0410, small ? 0.2 : 0.5))
    if !small { shadow(sheet, dy: -5, blur: 8, color(0x5E0410, 0.45)) }
    inside(sheet) { gradient([color(0xFFFFFF), color(0xFFF9F8), color(0xFFE6E3)], CGPoint(x: 440, y: u), CGPoint(x: 584, y: d)) }
    rim(sheet, 4, 1)
    inside(sheet) { shadow(fold, dy: -9, blur: 20, color(0x8E1420, 0.5)) }
    inside(fold) { gradient([color(0xFFFFFF), color(0xFFDAD6), color(0xFFAFA8)], CGPoint(x: r - cut / 2, y: u - cut / 2), CGPoint(x: r - cut + 14, y: u - cut + 14)) }
    rim(fold, 4, 1)
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appendingPathComponent("PDFSimple-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try draw(1024, full: true).write(to: root.appendingPathComponent("Resources/iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try tool.run()
tool.waitUntilExit()
print(tool.terminationStatus == 0 ? "Creado: Resources/AppIcon.icns" : "iconutil ha fallado")
