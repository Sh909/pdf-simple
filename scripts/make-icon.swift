// Dibuja Resources/AppIcon.icns. Uso: swift scripts/make-icon.swift (solo si cambia el diseño).
import AppKit

func draw(_ side: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }
    let k = CGFloat(side) / 1024
    c.scaleBy(x: k, y: k)
    // Fondo con las medidas de los iconos de macOS.
    let plate = box(100, 100, 824, 824, 186)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 20 * k, color: color(0, 0.3))
    c.addPath(plate); c.setFillColor(color(0xF4F9FF)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(plate); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(0xFFFFFF), color(0xD9E8FA)] as CFArray, locations: nil)!,
                         start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    c.restoreGState()
    // Texto como trazado, centrado por su contorno real y ajustado al ancho pedido.
    func write(_ text: String, font name: String, width: CGFloat, centerY: CGFloat, _ fill: CGColor) {
        let font = NSFont(name: name, size: 300)!
        precondition(font.fontName == name, "Falta la fuente \(name)")
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let outline = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            for i in 0..<CTRunGetGlyphCount(run) {
                var glyph = CGGlyph(), position = CGPoint.zero
                CTRunGetGlyphs(run, CFRange(location: i, length: 1), &glyph)
                CTRunGetPositions(run, CFRange(location: i, length: 1), &position)
                if let path = CTFontCreatePathForGlyph(font, glyph, nil) {
                    outline.addPath(path, transform: CGAffineTransform(translationX: position.x, y: position.y))
                }
            }
        }
        let bounds = outline.boundingBoxOfPath, scale = width / bounds.width
        c.saveGState()
        c.translateBy(x: 512, y: centerY)
        c.scaleBy(x: scale, y: scale)
        c.translateBy(x: -bounds.midX, y: -bounds.midY)
        c.addPath(outline); c.setFillColor(fill); c.fillPath()
        c.restoreGState()
    }
    write("PDF", font: "HelveticaNeue-Bold", width: 600, centerY: 584, color(0xD9202A))
    write("Simple", font: "Georgia-Italic", width: 400, centerY: 340, color(0x34517A))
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
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try tool.run()
tool.waitUntilExit()
print(tool.terminationStatus == 0 ? "Creado: Resources/AppIcon.icns" : "iconutil ha fallado")
