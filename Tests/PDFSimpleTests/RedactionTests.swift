import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import PDFEngine
@testable import PDFSimple

/// PDF con flujos binarios: cada objeto es su diccionario y, si lo tiene, su contenido.
private func binaryPDF(_ objects: [(String, Data?)]) -> Data {
    var out = Data("%PDF-1.7\n".utf8)
    for (i, object) in objects.enumerated() {
        out += Data("\(i + 1) 0 obj ".utf8)
        if let data = object.1 { out += Data("<<\(object.0)/Length \(data.count)>>stream\n".utf8) + data + Data("\nendstream".utf8) } else { out += Data(object.0.utf8) }
        out += Data(" endobj\n".utf8)
    }
    return out + Data("trailer <</Root 1 0 R/Size \(objects.count + 1)>>\n".utf8)
}
/// Página de 200×100 con una imagen que ocupa (20, 10)–(180, 90).
private func imagePDF(_ dict: String, _ data: Data, more: [(String, Data?)] = [], matrix: String = "160 0 0 80 20 10") -> Data {
    binaryPDF([
        ("<</Type/Catalog/Pages 2 0 R>>", nil), ("<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 200 100]>>", nil),
        ("<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</XObject<</X 5 0 R>>>>>>", nil),
        ("", Data("0 0 1 rg q \(matrix) cm /X Do Q".utf8)), ("/Type/XObject/Subtype/Image\(dict)", data),
    ] + more)
}
private func onePage(_ content: String, resources: String = helvetica, catalog: String = "", page: String = "", more: [String] = [], rotate: Int = 0) -> Data {
    rawPDF([
        "<</Type/Catalog/Pages 2 0 R\(catalog)>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(rotate)/Resources<<\(resources)>>\(page)>>", rawStream(content),
    ] + more)
}
/// El texto puede quedar escrito tal cual o en hexadecimal.
private func leaks(_ secret: String, _ data: Data) -> Bool {
    let all = everything(in: data).lowercased(), hex = secret.utf8.map { String(format: "%02x", $0) }.joined()
    return all.contains(secret.lowercased()) || all.contains(hex)
}
private func plain(_ engine: PDFEngine, page: Int = 0) async throws -> String { try await engine.plainText(page: page) }
private func rgb(_ image: CGImage, _ x: CGFloat, _ y: CGFloat, _ scale: CGFloat) -> [Int] { pixel(image, Int(x * scale), Int(y * scale)).map(Int.init) }
private func isBlack(_ c: [Int]) -> Bool { c.max()! < 12 }

/// Letras de una palabra de la página.
private func word(_ text: String, _ engine: PDFEngine, page: Int = 0) async throws -> TextSpan {
    let match = try #require(try await engine.text(page: page).matches(of: text).first)
    return TextSpan(ranges: [match], boxes: try await engine.boxes(of: [match], page: page)[0])
}
private func around(_ span: TextSpan) -> CGRect { span.boxes.dropFirst().reduce(span.boxes[0]) { $0.union($1) } }

/// Censura y comprueba lo que siempre se tiene que cumplir: fuera no cambia nada y dentro queda negro, también con otro motor.
private func redact(_ engine: PDFEngine, _ target: RedactionTarget, page: Int = 0, tolerance: CGFloat = 0) async throws -> (engine: PDFEngine, data: Data, more: Bool) {
    let box = switch target { case .area(let r): r; case .text(let s): around(s) }
    let result = try await engine.redacting(target, page: page)
    let old = try await engine.render(page: page, scale: 3).image, new = try await result.engine.render(page: page, scale: 3).image
    #expect(pixelsChanged(old, new, outside: box.insetBy(dx: -tolerance, dy: -tolerance), scale: 3) == 0)
    let middle = switch target { case .area(let r): r; case .text(let s): s.boxes[0] }
    #expect(isBlack(rgb(new, middle.midX, middle.midY, 3)))
    let data = try await result.engine.export(pages: Array(engine.pageSizes.indices))
    #expect(PDFDocument(data: data)?.pageCount == engine.pageSizes.count)
    return (result.engine, data, result.removedMore)
}

@Suite struct RedactionTextTests {
    @Test(arguments: [0, 90, 180, 270]) func aWordInsideALine(rotate: Int) async throws {
        let source = onePage("BT /F 20 Tf 20 150 Td [(Nombre SEC) 40 (RETO) -30 ( final)] TJ ( sigue) Tj 0 -18 Td (debajo) Tj ET", rotate: rotate)
        let engine = try await PDFEngine(data: source), span = try await word("SECRETO", engine)
        for target in [RedactionTarget.text(span), .area(around(span))] {
            let out = try await redact(engine, target)
            #expect(!leaks("SECRETO", out.data) && !leaks("SEC", out.data) && !leaks("RETO", out.data) && !out.more)
            let text = try await plain(out.engine), kit = PDFDocument(data: out.data)?.string ?? ""
            for one in [text, kit] { for word in ["Nombre", "final", "sigue", "debajo"] { #expect(one.contains(word), "\(one)") } }
        }
    }

    /// Todas las formas de escribir texto, con separación, escala, altura y copias superpuestas.
    @Test func everyTextOperator() async throws {
        let source = onePage("""
        q 1.5 0 0 1.5 0 0 cm BT /F 12 Tf 14 TL 0.5 Tc 2 Tw 110 Tz 10 110 Td (a SECRETO z) Tj (uno SECRETO dos) ' 1 0.2 (tres SECRETO cuatro) " 3 Ts T* (alto SECRETO fin) Tj ET
        BT 0.5 Tc 2 Tw 0 Ts 1 0 0 1 10 110 Tm (a SECRETO z) Tj ET Q
        """)
        var engine = try await PDFEngine(data: source)
        for _ in 0..<4 {
            let span = try await word("SECRETO", engine)
            engine = try await redact(engine, .area(around(span))).engine
        }
        let data = try await engine.export(pages: [0]), text = try await plain(engine)
        #expect(!leaks("SECRETO", data))
        for word in ["a", "z", "uno", "dos", "tres", "cuatro", "alto", "fin"] { #expect(text.contains(word), "\(text)") }
    }

    /// Con las líneas pegadas, censurar una no se lleva las otras.
    @Test func neighbouringLinesStay() async throws {
        let engine = try await PDFEngine(data: onePage("BT /F 20 Tf 18 TL 20 150 Td (gypq primera) Tj T* (gypq segunda) Tj T* (gypq tercera) Tj ET"))
        let line = try #require(try await engine.elements(page: 0).items.first { $0.kind == .text("gypq segunda") })
        let span = try #require(try await engine.span(of: line, page: 0)), result = try await engine.redacting(.text(span), page: 0).engine
        let text = try await plain(result)
        #expect(text.contains("gypq primera") && text.contains("gypq tercera") && !text.contains("segunda"))
    }

    @Test func hiddenCopiesGoToo() async throws {
        let engine = try await PDFEngine(data: elementsPDF())
        let out = try await redact(engine, .text(try await word("SECRETO", engine)))
        let all = everything(in: out.data)
        // Texto alternativo de la página y de la estructura, y el de la otra página se queda.
        #expect(!all.contains("SECRETO") && !leaks("SECRETO", out.data))
        #expect(try await plain(out.engine).contains("uno"))
    }

    @Test func fontsWithoutWidths() async throws {
        let engine = try await PDFEngine(data: onePage("BT /F 20 Tf 20 150 Td (Nombre SECRETO final) Tj ( sigue) Tj ET", resources: "/Font<</F<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>>>"))
        let out = try await redact(engine, .text(try await word("SECRETO", engine))), text = try await plain(out.engine)
        #expect(!leaks("SECRETO", out.data) && !out.more && text.contains("Nombre") && text.contains("final") && text.contains("sigue"))
    }

    /// Texto japonés sin anchuras que se puedan leer: se quita entero y se avisa.
    @Test func textThatCannotBeSplit() async throws {
        let font = """
        /Font<</F<</Type/Font/Subtype/Type0/BaseFont/HeiseiMin-W3/Encoding/90ms-RKSJ-H/DescendantFonts[<</Type/Font/Subtype/CIDFontType0/BaseFont/HeiseiMin-W3
        /CIDSystemInfo<</Registry(Adobe)/Ordering(Japan1)/Supplement 2>>/DW 1000/FontDescriptor<</Type/FontDescriptor/FontName/HeiseiMin-W3/Flags 4/FontBBox[0 -200 1000 900]/ItalicAngle 0/Ascent 800/Descent -200/CapHeight 700/StemV 80>>>>]>>>>
        """
        let engine = try await PDFEngine(data: onePage("BT /F 20 Tf 20 150 Td <93FA967B8CEA> Tj 0 -40 Td <93FA967B> Tj ET", resources: font))
        let out = try await engine.redacting(.area(CGRect(x: 44, y: 30, width: 10, height: 25)), page: 0), text = everything(in: try await out.engine.export(pages: [0])).lowercased()
        #expect(out.removedMore && !text.contains("93fa967b8cea") && text.contains("93fa967b"))
        // Si detrás sigue otro texto de la misma línea, se movería: no se cambia nada.
        let joined = try await PDFEngine(data: onePage("BT /F 20 Tf 20 150 Td <93FA967B8CEA> Tj <93FA967B> Tj ET", resources: font))
        await #expect(throws: PDFError.cannotRedact) { try await joined.redacting(.area(CGRect(x: 24, y: 30, width: 10, height: 25)), page: 0) }
    }

    @Test func textDrawnUpwards() async throws {
        let engine = try await PDFEngine(data: onePage("BT /F 20 Tf 0 1 -1 0 100 20 Tm (sube SECRETO fin) Tj ET BT /F 20 Tf 0.8 0.6 -0.6 0.8 150 20 Tm (gira OCULTO fin) Tj ET"))
        var out = try await redact(engine, .text(try await word("SECRETO", engine)))
        #expect(!leaks("SECRETO", out.data) && leaks("sube", out.data))
        let area = around(try await word("OCULTO", out.engine))
        // Una letra que asoma en la zona se quita entera: puede cambiar algo fuera, como mucho una letra.
        out = try await redact(out.engine, .area(area), tolerance: 14)
        #expect(!leaks("OCULTO", out.data))
    }

    /// PDFium se inventa dónde está cada letra de un texto alternativo: se quita entero, y se avisa. Antes se iba otra palabra.
    @Test(arguments: ["1 0 0 1 20 100", "0.8 0.6 -0.6 0.8 60 20", "-1 0 0 1 280 100"], [false, true])
    func replacedText(matrix: String, isGrouped: Bool) async throws {
        let content = "BT /F 12 Tf \(matrix) Tm /Span<</ActualText(iii SECRETO WWWW)>>BDC (iii SEC) Tj (RETO) Tj ( WWWW) Tj EMC 0 -20 Td (vecina) Tj 0 40 Td (otra) Tj ET"
        let form = rawStream(content, "/Type/XObject/Subtype/Form/BBox[0 0 300 200]/Resources<<\(helvetica)>>")
        let engine = try await PDFEngine(data: onePage(isGrouped ? "/X Do" : content, resources: helvetica + "/XObject<</X 5 0 R>>", more: [form]))
        let span = try await word("SECRETO", engine), out = try await engine.redacting(.text(span), page: 0)
        let saved = try await out.engine.export(pages: [0]), left = try await PDFEngine(data: saved).plainText(page: 0)
        #expect(out.removedMore && !leaks("SEC", saved) && !leaks("RETO", saved) && !leaks("WWWW", saved))
        #expect(left.contains("vecina") && left.contains("otra"))
        // Si se elige todo, no se quita nada de más. Lo de fuera se censura como siempre.
        #expect(try await !engine.redacting(.text(try await word("iii SECRETO WWWW", engine)), page: 0).removedMore)
        #expect(try await !engine.redacting(.text(try await word("vecina", engine)), page: 0).removedMore)
    }

    /// PDFium pone las letras de un texto alternativo inclinado encima de otras líneas: eso no puede impedir que se censuren.
    @Test func besideReplacedSlantedText() async throws {
        let engine = try await PDFEngine(data: onePage("BT /F 12 Tf 0.7071 0.7071 -0.7071 0.7071 100 20 Tm /Span<</ActualText(uno dos tres cuatro cinco)>>BDC (uno dos tres cuatro cinco) Tj EMC 0 -20 Td (vecina debajo SECRETO) Tj 0 -20 Td (otra linea mas) Tj ET"))
        for secret in ["vecina", "debajo", "SECRETO", "linea"] {
            let out = try await engine.redacting(.text(try await word(secret, engine)), page: 0), text = try await plain(out.engine)
            #expect(!out.removedMore && !text.contains(secret) && text.contains("uno dos tres cuatro cinco"))
        }
    }

    /// Una línea inclinada se censura entera, sin tocar la de al lado y también dentro de un grupo.
    @Test(arguments: [0.5, 2, 5, 10, 37, 45, 100, 215], [(0, false), (90, false), (0, true)])
    func slantedText(degrees: Double, place: (rotate: Int, isGrouped: Bool)) async throws {
        let a = degrees * .pi / 180, c = cos(a), s = sin(a), matrix = "\(c) \(s) \(-s) \(c)"
        // La línea pasa por el centro de la página.
        let x = 300 - 160 * c, y = 300 - 160 * s
        let content = "BT /F 12 Tf \(matrix) \(x) \(y) Tm (Paciente Juan Prueba, Calle Falsa 123, fin) Tj 0 -16 Td (Vecina de abajo que se queda como estaba) Tj 0 32 Td (Vecina de arriba que se queda como estaba) Tj ET"
        let form = "/Type/XObject/Subtype/Form/BBox[0 0 600 600]/Resources<<\(helvetica)>>"
        let engine = try await PDFEngine(data: rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 600 600]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Rotate \(place.rotate)/Resources<<\(helvetica)/XObject<</X 5 0 R>>>>>>",
            rawStream(place.isGrouped ? "/X Do" : content), rawStream(content, form),
        ]))
        for (secret, kept) in [("Paciente Juan Prueba, Calle Falsa 123, fin", ""), ("Juan Prueba", "Paciente , Calle Falsa 123, fin")] {
            let span = try await word(secret, engine), out = try await engine.redacting(.text(span), page: 0)
            let saved = try await out.engine.export(pages: [0]), text = try await PDFEngine(data: saved).plainText(page: 0)
            func squeezed(_ s: String) -> String { s.filter { !$0.isWhitespace } }
            #expect(squeezed(text).contains("Vecinadeabajoquesequedacomoestaba") && squeezed(text).contains("Vecinadearribaquesequedacomoestaba"))
            #expect(squeezed(text).count == squeezed("Vecinadeabajoquesequedacomoestaba" + "Vecinadearribaquesequedacomoestaba" + kept).count, "\(text)")
            for word in secret.split(separator: " ") where kept.isEmpty || !kept.contains(word) { #expect(!leaks(String(word), saved)) }
            // El recuadro cubre la línea de punta a punta y no llega a las vecinas.
            let image = try await out.engine.render(page: 0, scale: 2).image, toPage = try await engine.viewToPage(page: 0)
            func shown(_ along: Double, _ up: Double) -> [Int] {
                let p = CGPoint(x: x + along * c - up * s, y: y + along * s + up * c).applying(toPage.inverted())
                return rgb(image, p.x, p.y, 2)
            }
            #expect(isBlack(shown(secret.count > 20 ? 6 : 60, 4)) && isBlack(shown(secret.count > 20 ? 200 : 100, 4)))
            #expect(shown(80, -4.6).min()! > 200 && shown(80, 12.8).min()! > 200)
        }
    }

    @Test func protectedFiles() async throws {
        let engine = try await PDFEngine(data: makePDF(pages: 2, password: "clave"), password: "clave")
        let out = try await engine.redacting(.area(CGRect(x: 5, y: 5, width: 10, height: 10)), page: 1)
        #expect(isBlack(rgb(try await out.engine.render(page: 1, scale: 2).image, 10, 10, 2)))
        #expect(rgb(try await out.engine.render(page: 0, scale: 2).image, 10, 10, 2)[0] > 200)
    }
}

/// Dibujo con degradado y rayas: cualquier error de colocación se nota.
private func photo(_ w: Int, _ h: Int, gray: Bool = false) -> CGImage {
    let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
    for x in stride(from: 0, to: w, by: 4) { for y in stride(from: 0, to: h, by: 4) {
        let (a, b) = (CGFloat(x) / CGFloat(w), CGFloat(y) / CGFloat(h))
        context.setFillColor(gray ? CGColor(gray: (x / 16 + y / 16) % 2 == 0 ? 1 : 0, alpha: 1) : CGColor(srgbRed: 0.3 + 0.7 * a, green: 0.3 + 0.7 * b, blue: (x / 16 + y / 16) % 2 == 0 ? 0.9 : 0.3, alpha: 1))
        context.fill(CGRect(x: x, y: y, width: 4, height: 4))
    } }
    return context.makeImage()!
}
private func decoded(_ data: Data) -> [UInt8] {
    let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    CGContext(data: &out, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: image.colorSpace!.model == .rgb ? image.colorSpace! : CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return out
}
/// Flujos JPEG guardados en un PDF.
private func jpegs(in data: Data) -> [Data] {
    var found: [Data] = [], position = data.startIndex
    while let start = data.range(of: Data([0xFF, 0xD8, 0xFF]), in: position..<data.endIndex), let end = data.range(of: Data("endstream".utf8), in: start.lowerBound..<data.endIndex) {
        found.append(data[start.lowerBound..<end.lowerBound]); position = end.upperBound
    }
    return found
}

@Suite struct RedactionImageTests {
    private let zone = CGRect(x: 60, y: 30, width: 50, height: 25)

    /// 16×8 píxeles de 10 puntos: se borran los que toca la zona y ninguno más.
    @Test func rawPixels() async throws {
        let bytes = Data((0..<16 * 8).map { UInt8(100 + $0) })
        let engine = try await PDFEngine(data: imagePDF("/Width 16/Height 8/BitsPerComponent 8/ColorSpace/DeviceGray", bytes))
        // x: 60–110 son las columnas 4–8; y: 30–50 son las filas 2 y 3.
        let out = try await redact(engine, .area(CGRect(x: 60, y: 30, width: 50, height: 20)))
        let text = Data(everything(in: out.data).utf8)
        #expect(text.isEmpty == false)
        let left = try await imageBytes(out.data)
        for y in 0..<8 { for x in 0..<16 {
            let isInside = (4..<9).contains(x) && (2..<4).contains(y)
            #expect(left[y * 16 + x] == (isInside ? 0 : UInt8(100 + y * 16 + x)), "\(x) \(y)")
        } }
    }

    private func imageBytes(_ data: Data) async throws -> [UInt8] {
        let provider = try #require(CGDataProvider(data: data as CFData)), page = try #require(CGPDFDocument(provider)?.page(at: 1))
        var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
        #expect(CGPDFDictionaryGetDictionary(page.dictionary!, "Resources", &resources) && CGPDFDictionaryGetDictionary(resources!, "XObject", &objects))
        final class Found { var streams: [CGPDFStreamRef] = [] }
        let found = Found()
        CGPDFDictionaryApplyFunction(objects!, { _, object, info in
            var stream: CGPDFStreamRef?
            if CGPDFObjectGetValue(object, .stream, &stream), let stream { Unmanaged<Found>.fromOpaque(info!).takeUnretainedValue().streams.append(stream) }
        }, Unmanaged.passUnretained(found).toOpaque())
        #expect(found.streams.count == 1)
        var format = CGPDFDataFormat.raw
        return [UInt8](try #require(CGPDFStreamCopyData(found.streams[0], &format)) as Data)
    }

    /// Fuera de los bloques de la zona, la foto conserva exactamente sus valores.
    @Test(arguments: [false, true]) func jpegKeepsItsQuality(gray: Bool) async throws {
        let file = NSMutableData(), target = CGImageDestinationCreateWithData(file, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, photo(320, 160, gray: gray), [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary); CGImageDestinationFinalize(target)
        let source = file as Data
        let engine = try await PDFEngine(data: imagePDF("/Width 320/Height 160/BitsPerComponent 8/ColorSpace/Device\(gray ? "Gray" : "RGB")/Filter/DCTDecode", source))
        let out = try await redact(engine, .area(zone)), files = jpegs(in: out.data)
        #expect(files.count == 1)
        let a = decoded(source), b = decoded(try #require(files.first))
        // Zona en píxeles: (80, 40)–(180, 90). Los bloques miden 16 como mucho, y el color se suaviza un píxel más.
        var outside = 0, inside = 0
        for y in 0..<160 { for x in 0..<320 {
            let i = (y * 320 + x) * 4, change = (0..<3).map { abs(Int(a[i + $0]) - Int(b[i + $0])) }.max()!
            if x < 78 || x >= 194 || y < 30 || y >= 98 { if change > 0 { outside += 1 } }
            if (82..<178).contains(x), (42..<88).contains(y), b[i..<i + 3].max()! > 12 { inside += 1 }
        } }
        #expect(outside == 0 && inside == 0, "\(outside) \(inside)")
    }

    /// Fax (escaneados en blanco y negro) y JPEG 2000: los lee el sistema.
    @Test(arguments: ["fax", "mascara", "jpx"]) func formatsQpdfCannotRead(kind: String) async throws {
        let source: Data
        if kind == "jpx" {
            guard let file = encoded(photo(320, 160), as: UTType("public.jpeg-2000")!) else { return } // iOS no sabe crearlo
            source = imagePDF("/Width 320/Height 160/Filter/JPXDecode", file)
        } else {
            let (data, isWhiteZero) = fax()
            let look = kind == "fax" ? "/ColorSpace/DeviceGray" : "/ImageMask true"
            source = imagePDF("/Width 320/Height 160/BitsPerComponent 1\(look)/Filter/CCITTFaxDecode/DecodeParms<</K -1/Columns 320/Rows 160/BlackIs1 \(!isWhiteZero)>>", data)
        }
        let engine = try await PDFEngine(data: source), before = try await engine.render(page: 0, scale: 2).image
        #expect(Set((0..<20).map { rgb(before, 25 + CGFloat($0) * 7, 14, 2) }).count > 1)
        let out = try await redact(engine, .area(zone), tolerance: 1)
        #expect(!everything(in: out.data).contains("CCITT") && !everything(in: out.data).contains("JPX"))
    }

    /// Imagen en blanco y negro comprimida como un fax, sacada de un TIFF.
    private func fax() -> (Data, Bool) {
        let context = CGContext(data: nil, width: 320, height: 160, bitsPerComponent: 8, bytesPerRow: 320, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.draw(photo(320, 160, gray: true), in: CGRect(x: 0, y: 0, width: 320, height: 160))
        var bits = Data(count: 40 * 160); let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        for i in 0..<320 * 160 where pixels[i] > 127 { bits[i / 8] |= 0x80 >> UInt8(i % 8) }
        let image = CGImage(width: 320, height: 160, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: 40, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                            provider: CGDataProvider(data: bits as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let out = NSMutableData(), target = CGImageDestinationCreateWithData(out, UTType.tiff.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, image, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 4]] as CFDictionary); CGImageDestinationFinalize(target)
        let tiff = [UInt8](out as Data), little = tiff[0] == 0x49
        func value(_ at: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 | Int(tiff[at + $1]) << (8 * (little ? $1 : n - 1 - $1)) } }
        var tags: [Int: [Int]] = [:]
        let start = value(4, 4)
        for i in 0..<value(start, 2) {
            let e = start + 2 + 12 * i, size = value(e + 2, 2) == 3 ? 2 : 4, count = value(e + 4, 4), at = size * count > 4 ? value(e + 8, 4) : e + 8
            if size == 2 || value(e + 2, 2) == 4 { tags[value(e, 2)] = (0..<count).map { value(at + $0 * size, size) } }
        }
        #expect(tags[259] == [4] && tags[273]?.count == 1)
        return (Data(tiff[tags[273]![0]..<tags[273]![0] + tags[279]![0]]), tags[262] == [0])
    }

    /// La transparencia también dibuja la forma, y una paleta o una imagen inclinada no son un problema.
    @Test func masksPalettesAndTilt() async throws {
        let mask = Data((0..<128).map { UInt8($0 * 2) }), pixels = Data((0..<128 * 3).map { UInt8($0 % 251) })
        let masked = try await PDFEngine(data: imagePDF("/Width 16/Height 8/BitsPerComponent 8/ColorSpace/DeviceRGB/SMask 6 0 R", pixels,
                                                        more: [("/Type/XObject/Subtype/Image/Width 16/Height 8/BitsPerComponent 8/ColorSpace/DeviceGray", mask)]))
        let out = try await redact(masked, .area(zone), tolerance: 10).data
        // La fila 3 (y 40–50) está entera en la zona: columnas 4 a 8.
        #expect(!raw(out).contains(mask[52..<57]) && raw(out).contains(mask[57..<64]) && !raw(out).contains(pixels[156..<171]))
        let palette = try await PDFEngine(data: imagePDF("/Width 16/Height 8/BitsPerComponent 4/ColorSpace[/Indexed/DeviceRGB 15<\((0..<48).map { String(format: "%02x", 255 - $0 * 5) }.joined())>]", Data((0..<64).map { UInt8($0 * 3 + 7) })))
        _ = try await redact(palette, .area(zone), tolerance: 10)
        let tilted = try await PDFEngine(data: imagePDF("/Width 16/Height 8/BitsPerComponent 8/ColorSpace/DeviceGray", mask, matrix: "120 40 -30 50 50 5"))
        _ = try await redact(tilted, .area(CGRect(x: 80, y: 40, width: 30, height: 20)), tolerance: 10)
    }
    private func raw(_ data: Data) -> Data {
        var out = data, position = data.startIndex
        while let start = data.range(of: Data("stream\n".utf8), in: position..<data.endIndex), let end = data.range(of: Data("endstream".utf8), in: start.upperBound..<data.endIndex) {
            if let plain = try? (Data(data[start.upperBound..<end.lowerBound].dropFirst(2)) as NSData).decompressed(using: .zlib) { out.append(plain as Data) }
            position = end.upperBound
        }
        return out
    }

    @Test func wholeSharedAndInlineImages() async throws {
        let engine = try await PDFEngine(data: elementsPDF())
        // La imagen ocupa (20, 20)–(70, 60) desde abajo.
        let all = try await redact(engine, .area(CGRect(x: 15, y: 135, width: 60, height: 50)))
        #expect(!everything(in: all.data).contains("IMAGENSECRETA16!") && all.engine.pageSizes.count == 2)
        #expect(try await all.engine.elements(page: 0).imageCount == 0)
        let half = try await redact(engine, .area(CGRect(x: 15, y: 135, width: 30, height: 50)))
        #expect(!everything(in: half.data).contains("IMAGENSECRETA16!"))
        #expect(try await half.engine.elements(page: 0).imageCount == 1)

        let inline = try await PDFEngine(data: onePage("q 160 0 0 80 20 10 cm BI /W 16 /H 1 /BPC 8 /CS /G ID abcdSECRETOhijkl EI Q BT /F 20 Tf 20 150 Td (queda) Tj ET"))
        let cut = try await redact(inline, .area(CGRect(x: 60, y: 100, width: 70, height: 95)))
        #expect(!leaks("SECRETO", cut.data) && everything(in: cut.data).contains("hijkl"))
        #expect(try await plain(cut.engine).contains("queda"))
    }

    /// En un escaneado, la zona se lleva los píxeles y el texto reconocido que había encima.
    @Test func scannedTextGoesWithThePixels() async throws {
        let source = binaryPDF([
            ("<</Type/Catalog/Pages 2 0 R>>", nil), ("<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 200]>>", nil),
            ("<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<<\(helvetica)/XObject<</X 5 0 R>>>>>>", nil),
            ("", Data("q 300 0 0 200 0 0 cm /X Do Q BT 3 Tr /F 20 Tf 20 150 Td (Nombre SECRETO final) Tj ET".utf8)),
            ("/Type/XObject/Subtype/Image/Width 320/Height 160/BitsPerComponent 8/ColorSpace/DeviceRGB/Filter/DCTDecode", encoded(photo(320, 160), as: .jpeg)!),
        ])
        let engine = try await PDFEngine(data: source), span = try await word("SECRETO", engine)
        let out = try await redact(engine, .text(span), tolerance: 2), text = try await plain(out.engine)
        #expect(!leaks("SECRETO", out.data) && text.contains("Nombre") && text.contains("final"))
        let file = try #require(jpegs(in: out.data).first), pixels = decoded(file), box = span.boxes[0]
        let x = Int(box.midX / 300 * 320), y = Int(box.midY / 200 * 160)
        #expect(pixels[((y * 320 + x) * 4)..<((y * 320 + x) * 4 + 3)].max()! < 12)
    }
}

@Suite struct RedactionOtherContentTests {
    /// Letras convertidas en trazados: desaparecen sus puntos, y lo que solo pasa por la zona se corta.
    @Test func paths() async throws {
        let source = onePage("""
        0.8 1 0.8 rg 0 0 300 200 re f 0 0 1 rg 112 111 m 118.25 131.5 l 123 111 l h 140 112 m 145 137.75 155 137.75 158 112 c h f
        1 0 0 RG 3 w 20 120 m 280 120 l S 0 0.5 0 rg 0 0 0 RG 1 w 80 90 60 25 re B 150 60 m 260 160 40 160 200 60 c s
        q 90 80 100 60 re W n 1 1 0 rg 95 135 90 4 re f* Q 10 0 0 10 0 0 cm 0.1 w 10 5 m 13 14 l S
        """)
        let engine = try await PDFEngine(data: source)
        let out = try await redact(engine, .area(CGRect(x: 100, y: 60, width: 70, height: 35)), tolerance: 1), all = everything(in: out.data)
        #expect(!all.contains("118.25") && !all.contains("137.75") && all.contains("280 120") && all.contains("0 0 300 200 re"))
    }

    /// Un objeto agrupado que usan dos páginas: se abre en una y la otra sigue igual.
    @Test func groupedContent() async throws {
        let source = rawPDF([
            "<</Type/Catalog/Pages 2 0 R/StructTreeRoot<</Type/StructTreeRoot/K 11 0 R/ParentTree<</Nums[5[11 0 R]]>>>>>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 5 0 R/Resources<</Font 12 0 R/XObject<</A 7 0 R/B 10 0 R>>>>>>",
            "<</Type/Page/Parent 2 0 R/Contents 6 0 R/Resources<</XObject<</A 7 0 R/B 10 0 R>>>>>>",
            rawStream("q 0.5 0 0 0.5 0 80 cm /A Do Q /B Do BT /F 10 Tf 200 10 Td (pagina) Tj ET"), rawStream("/B Do"),
            rawStream("Q /P <</MCID 0>> BDC BT /F 40 Tf 1 0 0 rg 20 150 Td (Uno SECRETO dos) Tj ET EMC /G gs q /N Do", "/Type/XObject/Subtype/Form/BBox[0 0 600 220]/Matrix[1 0 0 1 10 10]/StructParents 5/Resources<</Font<</F 8 0 R>>/ExtGState<</G<</ca 1>>>>/XObject<</N 9 0 R>>>>"),
            "<</Type/Font/Subtype/Type1/BaseFont/Times-Roman>>",
            rawStream("BT /F 40 Tf 20 100 Td (dentro OCULTO fin) Tj ET", "/Type/XObject/Subtype/Form/BBox[0 0 600 220]/Resources<<\(helvetica)>>"),
            rawStream("BT /F 20 Tf 20 20 Td (compartido) Tj ET", "/Type/XObject/Subtype/Form/BBox[0 0 200 60]/Resources<<\(helvetica)>>"),
            "<</Type/StructElem/S/P/P 1 0 R/ActualText(Uno SECRETO dos)/T(SECRETO)/K<</Type/MCR/Stm 7 0 R/MCID 0>>>>",
            "<</F<</Type/Font/Subtype/Type1/BaseFont/Courier>>>>",
        ])
        var engine = try await PDFEngine(data: source)
        for secret in ["SECRETO", "OCULTO", "compartido"] {
            let out = try await redact(engine, .area(around(try await word(secret, engine)).insetBy(dx: 1, dy: 0)))
            engine = out.engine
            if secret != "compartido" { #expect(!leaks(secret, out.data)) }
        }
        let first = try await plain(engine), second = try await plain(engine, page: 1)
        for word in ["Uno", "dos", "dentro", "fin", "pagina"] { #expect(first.contains(word), "\(first)") }
        #expect(!first.contains("mparti") && second.contains("compartido"))
    }

    /// Un grupo transparente y una máscara conservan su aspecto y pierden lo que hay en la zona. También una imagen escrita dentro.
    @Test func transparentGroupsAndMasks() async throws {
        let group = "/Type/XObject/Subtype/Form/BBox[0 0 300 200]/Group<</S/Transparency/CS/DeviceGray>>/Resources<<\(helvetica)>>"
        let engine = try await PDFEngine(data: onePage("0 0.4 0.8 rg 0 0 300 30 re f /H gs /A Do /M gs 0.9 0 0 rg 0 40 300 60 re f",
            resources: "/ExtGState<</H<</ca 0.5/BM/Multiply>>/M<</SMask<</S/Luminosity/G 6 0 R>>>>>>/XObject<</A 5 0 R/F 7 0 R>>", more: [
                rawStream("BT /F 30 Tf 10 150 Td (uno SECRETO dos) Tj ET q 280 0 0 20 10 5 cm BI /W 16 /H 1 /BPC 8 /CS /G ID abcdSECRETOhijkl EI Q", group),
                rawStream("1 g BT /F 30 Tf 10 60 Td (tres OCULTO fin) Tj ET", group),
                // Un objeto que nadie dibuja también desaparece.
                rawStream("(SECRETO) pop", group),
            ]))
        var out = try await redact(engine, .area(CGRect(x: 70, y: 25, width: 106, height: 35)), tolerance: 3)
        #expect(!leaks("uno SECRETO", out.data) && leaks("dos", out.data))
        out = try await redact(out.engine, .area(CGRect(x: 90, y: 175, width: 110, height: 25)), tolerance: 9)
        #expect(!leaks("SECRETO", out.data) && leaks("hijkl", out.data))
        out = try await redact(out.engine, .area(CGRect(x: 85, y: 105, width: 92, height: 50)), tolerance: 3)
        #expect(!leaks("OCULTO", out.data) && leaks("tres", out.data) && leaks("fin", out.data))
    }

    /// qpdf no quita de los recursos una imagen que se llama igual que una fuente en uso.
    @Test func imageNamedLikeAFont() async throws {
        let engine = try await PDFEngine(data: onePage("BT /F 20 Tf 20 150 Td (queda) Tj ET q 50 0 0 40 20 20 cm /F Do Q", resources: "\(helvetica)/XObject<</F 5 0 R>>", more: [
            rawStream("IMAGENSECRETA16!", "/Type/XObject/Subtype/Image/Width 4/Height 4/BitsPerComponent 8/ColorSpace/DeviceGray"),
        ]))
        let image = try #require(try await engine.elements(page: 0).items.first { $0.kind == .image })
        #expect(!everything(in: try await engine.deleting(image, page: 0).export(pages: [0])).contains("SECRETA"))
        #expect(!everything(in: try await redact(engine, .area(CGRect(x: 10, y: 130, width: 70, height: 60))).data).contains("SECRETA"))
    }

    /// Un relleno hecho con otra imagen o con letras no se puede separar: no se cambia nada.
    @Test func patternsWithContent() async throws {
        let pattern = rawStream("BT /F 10 Tf 5 5 Td (SECRETO) Tj ET", "/Type/Pattern/PatternType 1/PaintType 1/TilingType 1/BBox[0 0 100 50]/XStep 100/YStep 50/Resources<<\(helvetica)>>")
        let engine = try await PDFEngine(data: onePage("/Pattern cs /P scn 20 20 100 60 re f 0 g 150 150 20 20 re f", resources: "/Pattern<</P 5 0 R>>", more: [pattern]))
        await #expect(throws: PDFError.cannotRedact) { try await engine.redacting(.area(CGRect(x: 40, y: 130, width: 30, height: 20)), page: 0) }
        // Fuera del relleno, o si cae entero en la zona, no hay problema.
        #expect(leaks("SECRETO", try await redact(engine, .area(CGRect(x: 155, y: 35, width: 30, height: 20))).data))
        #expect(!leaks("SECRETO", try await redact(engine, .area(CGRect(x: 15, y: 115, width: 110, height: 70))).data))
    }

    @Test func notesLinksAndFields() async throws {
        let source = rawPDF([
            "<</Type/Catalog/Pages 2 0 R/PieceInfo<</X<</Private(SECRETO)>>>>/AcroForm<</Fields[7 0 R 9 0 R]/CO[7 0 R]/XFA(SECRETO)/DR<<\(helvetica)>>>>>>",
            "<</Type/Pages/Kids[3 0 R 11 0 R]/Count 2/MediaBox[0 0 300 200]>>",
            "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Annots[5 0 R 6 0 R 7 0 R 8 0 R 10 0 R]/PieceInfo<</X<</Private(SECRETO)>>>>>>", rawStream("0 0 10 10 re f"),
            "<</Type/Annot/Subtype/Link/Rect[50 100 90 120]/A<</S/URI/URI(http://SECRETO.example)>>>>",
            "<</Type/Annot/Subtype/Text/Rect[60 100 80 120]/Contents(SECRETO)>>",
            "<</Type/Annot/Subtype/Widget/FT/Tx/T(nombre)/V(SECRETO)/DV(SECRETO)/Rect[100 100 140 120]>>",
            "<</Type/Annot/Subtype/Widget/Parent 9 0 R/Rect[100 60 140 98]>>",
            "<</FT/Tx/T(doble)/V(repetido)/Kids[8 0 R 12 0 R]>>",
            "<</Type/Annot/Subtype/Square/Rect[200 20 250 60]/Contents(queda)>>",
            "<</Type/Page/Parent 2 0 R/Annots[12 0 R]>>", "<</Type/Annot/Subtype/Widget/Parent 9 0 R/Rect[100 60 140 98]>>",
        ])
        let engine = try await PDFEngine(data: source)
        let out = try await engine.redacting(.area(CGRect(x: 45, y: 75, width: 80, height: 40)), page: 0).engine, data = try await out.export(pages: [0, 1])
        #expect(!leaks("SECRETO", data) && leaks("queda", data) && leaks("repetido", data))
        #expect(PDFDocument(data: data)?.page(at: 0)?.annotations.count == 1 && PDFDocument(data: data)?.page(at: 1)?.annotations.count == 1)
        let both = try await out.redacting(.area(CGRect(x: 90, y: 90, width: 60, height: 60)), page: 1).engine
        #expect(!leaks("repetido", try await both.export(pages: [0, 1])))
    }
}

/// Primera página, dibujada por el sistema.
private func system(_ data: Data) -> CGImage? {
    guard let page = PDFDocument(data: data)?.page(at: 0) else { return nil }
    let size = page.bounds(for: .cropBox).size, turned = page.rotation % 180 != 0
    let w = Int(((turned ? size.height : size.width) * 1.5).rounded()), h = Int(((turned ? size.width : size.height) * 1.5).rounded())
    guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: w, height: h)); context.scaleBy(x: 1.5, y: 1.5)
    page.draw(with: .cropBox, to: context)
    return context.makeImage()
}

/// Con PDF de verdad: PDF_SAMPLES=carpeta.
@Suite struct RedactionSampleTests {
    static let files: [URL] = {
        guard let folder = ProcessInfo.processInfo.environment["PDF_SAMPLES"] else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension.lowercased() == "pdf" }
    }()

    @Test(arguments: files) func zonesAndLines(file: URL) async throws {
        let engine = try await PDFEngine(data: Data(contentsOf: file)), count = engine.pageSizes.count, clock = ContinuousClock()
        var done = 0, refused: [String] = [], problems: [String] = [], slowest = Duration.zero, more = 0
        for page in stride(from: 0, to: count, by: max(1, count / 14)) {
            let size = engine.pageSizes[page], before = try await engine.render(page: page, scale: 1.5).image
            let lines = try await engine.elements(page: page).items.filter { if case .text = $0.kind { $0.bounds.width > 30 } else { false } }
            var targets: [(RedactionTarget, CGRect)] = []
            let area = CGRect(x: size.width * 0.3, y: size.height * CGFloat(page % 5 + 1) / 8, width: size.width * 0.35, height: size.height * 0.15)
            targets.append((.area(area), area))
            if !lines.isEmpty, let span = try await engine.span(of: lines[lines.count / 2], page: page), !span.boxes.isEmpty { targets.append((.text(span), around(span))) }
            for (target, box) in targets {
                do {
                    var result: (engine: PDFEngine, removedMore: Bool)!
                    slowest = max(slowest, try await clock.measure { result = try await engine.redacting(target, page: page) })
                    if result.removedMore { more += 1; continue }
                    let after = try await result.engine.render(page: page, scale: 1.5).image
                    // Una letra que asoma de la zona se va entera, y un píxel de la imagen puede sobresalir.
                    var changed = pixelsChanged(before, after, outside: box.insetBy(dx: -14, dy: -14), scale: 1.5)
                    // PDFium redondea las anchuras de las letras y desplaza menos de un píxel lo que sigue: decide el sistema.
                    if changed > 0, let a = system(try await engine.export(pages: [page])), let b = system(try await result.engine.export(pages: [page])) {
                        changed = pixelsChanged(a, b, outside: box.insetBy(dx: -14, dy: -14), scale: 1.5)
                    }
                    if changed > 0 { problems.append("p\(page) \(target == .area(area) ? "zona" : "línea"): \(changed) píxeles fuera") }
                    done += 1
                } catch { refused.append("p\(page) \(target == .area(area) ? "zona" : "línea"): \(error)") }
            }
        }
        print("MUESTRA CENSURA \(file.lastPathComponent): \(done) hechas, \(more) con texto de más, máx \(slowest) | rechazadas \(refused.count) \(refused.prefix(6)) | problemas \(problems.count) \(problems.prefix(8))")
        #expect(problems.isEmpty)
    }
}
