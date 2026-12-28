import AppKit
import PDFKit
import Testing
@testable import Phase0

let arial = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")

/// Dos páginas, cada una con dos textos (fuente recortada) y una imagen roja.
func samplePDF() -> Data {
    let out = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 400, height: 300)
    let ctx = CGContext(consumer: CGDataConsumer(data: out)!, mediaBox: &box, nil)!
    let bmp = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    bmp.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    bmp.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
    for p in 1...2 {
        ctx.beginPDFPage(nil)
        for (i, s) in ["Hola abc", "Borrame"].enumerated() {
            ctx.textPosition = CGPoint(x: 30, y: 250 - CGFloat(i) * 40)
            let a = NSAttributedString(string: "\(s) \(p)", attributes: [.font: NSFont(name: "Helvetica Neue", size: 20)!])
            CTLineDraw(CTLineCreateWithAttributedString(a), ctx)
        }
        ctx.draw(bmp.makeImage()!, in: CGRect(x: 30, y: 50, width: 60, height: 60))
        ctx.endPDFPage()
    }
    ctx.closePDF()
    return out as Data
}

func bitmap(_ data: Data, page: Int = 0) -> NSBitmapImageRep {
    let doc = PDFDocument(data: data)!
    return withExtendedLifetime(doc) {
        let p = doc.page(at: page)!
        let box = p.bounds(for: .mediaBox)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(box.width * 2), pixelsHigh: Int(box.height * 2),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        ctx.scaleBy(x: 2, y: 2)
        p.draw(with: .mediaBox, to: ctx)
        return rep
    }
}

func dump(_ data: Data, _ name: String) {
    guard let dir = ProcessInfo.processInfo.environment["PHASE0_OUT"] else { return }
    try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".pdf"))
    try? bitmap(data).representation(using: .png, properties: [:])?
        .write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
}

@Suite(.serialized) struct Phase0Tests {
    @Test func editsDeletesAndSaves() throws {
        let doc = try Doc(samplePDF())
        try doc.edit(page: 0) { p in
            #expect(p.texts.count == 2)
            #expect(p.images.count == 1)
            try p.setText(p.texts[0], "Hola cba")
            try p.remove(p.texts[1])
            try p.remove(p.images[0])
        }
        doc.deletePage(1)
        let data = try doc.serialized()
        dump(data, "edit")
        let k = try #require(PDFDocument(data: data))
        #expect(k.pageCount == 1)
        let s = k.page(at: 0)?.string ?? ""
        #expect(s.contains("Hola cba"))
        #expect(!s.contains("Borrame"))
        let back = try Doc(data)
        try back.edit(page: 0) { #expect($0.texts.count == 1); #expect($0.images.isEmpty) }
        // El centro de la imagen roja (60,80 en puntos) debe quedar blanco.
        let b = bitmap(data)
        let c = try #require(b.colorAt(x: b.pixelsWide * 60 / 400, y: b.pixelsHigh * 220 / 300)?.usingColorSpace(.sRGB))
        #expect(c.greenComponent > 0.9)
    }

    @Test func fallbackFont() throws {
        let doc = try Doc(samplePDF())
        try doc.edit(page: 0) { try $0.replaceText($0.texts[0], "ñandú € XYZ", font: Data(contentsOf: arial)) }
        let data = try doc.serialized()
        dump(data, "fallback")
        #expect(PDFDocument(data: data)?.page(at: 0)?.string?.contains("ñandú € XYZ") == true)
    }

    /// El texto oculto de accesibilidad también debe desaparecer.
    @Test func hiddenActualTextIsRemoved() throws {
        let body = "BT /F1 20 Tf 30 100 Td /Span <</ActualText (SECRETO)>> BDC (visible) Tj EMC 0 -40 Td (queda) Tj ET"
        let pdf = """
        %PDF-1.4
        1 0 obj <</Type/Catalog/Pages 2 0 R>> endobj
        2 0 obj <</Type/Pages/Kids[3 0 R]/Count 1>> endobj
        3 0 obj <</Type/Page/Parent 2 0 R/MediaBox[0 0 300 200]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>> endobj
        4 0 obj <</Length \(body.utf8.count)>> stream
        \(body)
        endstream endobj
        5 0 obj <</Type/Font/Subtype/Type1/BaseFont/Helvetica>> endobj
        trailer <</Root 1 0 R/Size 6>>
        """
        let source = Data(pdf.utf8)
        // PDFium sí lee ActualText; PDFKit no.
        let text = { (d: Data) in try inspect(d, 0).texts.map(\.text).joined(separator: "|") }
        // Control: al borrar el otro texto, el oculto sigue ahí.
        #expect(try text(Surgeon.deleteText(source, page: 0, index: 1)).contains("SECRETO"))
        let out = try text(Surgeon.deleteText(source, page: 0, index: 0))
        #expect(!out.contains("SECRETO") && !out.contains("visible") && out.contains("queda"))
        // Al sustituirlo, se lee el texto nuevo y no el oculto.
        let new = try text(Surgeon.replaceText(source, page: 0, index: 0, with: "ñandú €", font: Data(contentsOf: arial)))
        #expect(!new.contains("SECRETO") && new.contains("ñandú €"))
    }

    /// Solo informa: qué ocurre al reutilizar una fuente recortada con letras que no contiene.
    @Test func subsetFontWithMissingGlyphs() throws {
        let doc = try Doc(samplePDF())
        try doc.edit(page: 0) { try $0.setText($0.texts[0], "ñandú € XYZ") }
        let data = try doc.serialized()
        dump(data, "subset")
        print("SUBSET →", PDFDocument(data: data)?.page(at: 0)?.string ?? "nil")
    }
}
