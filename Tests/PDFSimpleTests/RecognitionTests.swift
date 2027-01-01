#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// Texto dibujado como imagen, igual que lo entrega un escáner.
private func scanned(_ lines: [String], font: String = "Helvetica", angle: CGFloat = 0, quarter: Int = 0) -> CGImage {
    let size = quarter % 2 == 0 ? CGSize(width: 1240, height: 800) : CGSize(width: 800, height: 1240)
    let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(.white)
    context.fill(CGRect(origin: .zero, size: size))
    context.translateBy(x: size.width / 2, y: size.height / 2)
    context.rotate(by: CGFloat(quarter) * .pi / 2 + angle * .pi / 180)
    context.translateBy(x: -620, y: -400)
    for (i, line) in lines.enumerated() {
        context.textPosition = CGPoint(x: 120, y: 640 - 110 * CGFloat(i))
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: NSFont(name: font, size: 44)!])), context)
    }
    return context.makeImage()!
}
/// PDF de una página de 372 × 240 puntos por imagen, que la llena entera.
private func scanPDF(_ images: [CGImage], password: String? = nil) -> Data {
    let out = NSMutableData(), info = password.map { [kCGPDFContextUserPassword: $0, kCGPDFContextOwnerPassword: $0] as CFDictionary }
    let context = CGContext(consumer: CGDataConsumer(data: out)!, mediaBox: nil, info)!
    for image in images {
        var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) * 0.3, height: CGFloat(image.height) * 0.3)
        context.beginPage(mediaBox: &box)
        context.draw(image, in: box)
        context.endPage()
    }
    context.closePDF()
    return out as Data
}
private let sentences = ["El camión cruzó la montaña", "Pagó 125 euros en Logroño", "¿Cuándo volverá mañana?"]
private func recognize(_ engine: PDFEngine, _ pages: [Int]? = nil) async throws -> PDFEngine.Recognition {
    try await engine.recognizingText(pages: pages ?? Array(engine.pageSizes.indices), fonts: testFonts)
}

@Suite struct RecognitionEngineTests {
    /// El chino tradicional no debe leerse como simplificado, aunque el lector enumere antes el otro.
    @Test func readsInTheScriptOfTheDevice() {
        let known = ["en-US", "es-ES", "zh-Hans", "zh-Hant", "yue-Hans", "yue-Hant", "vi-VT"]
        for (preferred, expected) in [("zh-Hant-TW", "zh-Hant"), ("zh-TW", "zh-Hant"), ("zh-HK", "zh-Hant"), ("zh-Hans-CN", "zh-Hans"), ("yue-Hant-HK", "yue-Hant"), ("vi-VN", "vi-VT"), ("es-MX", "es-ES")] {
            #expect(TextRecognizer.languages(for: [preferred, "en"], among: known) == [expected, "en-US"])
        }
        #expect(TextRecognizer.languages(for: ["ca-ES", "es", "es-MX"], among: known) == ["es-ES"])
    }

    @Test(arguments: [0.0, 2.0]) func readsAScanWithoutChangingHowItLooks(angle: Double) async throws {
        let engine = try await PDFEngine(data: scanPDF([scanned(sentences, angle: angle)])), done = try await recognize(engine)
        #expect(done.found == [0] && done.read == 1)
        let text = try await done.engine.plainText(page: 0)
        for sentence in sentences { #expect(text.contains(sentence), "\(text)") }
        let looks = try await same(engine, 0, done.engine, 0)
        #expect(looks)
        // Otro motor lee lo mismo, y encuentra la palabra donde se ve.
        let out = try await done.engine.export(pages: [0]), kit = try #require(PDFDocument(data: out))
        #expect(kit.string?.contains("Logroño") == true)
        let found = try #require(kit.findString("Logroño", withOptions: []).first), box = found.bounds(for: kit.page(at: 0)!)
        let page = try await done.engine.text(page: 0), boxes = try await done.engine.boxes(of: page.matches(of: "logrono"), page: 0)
        let mine = try #require(boxes.first?.first)
        // La palabra ocupa el final de la segunda línea: x de 120 + 44 × (letras anteriores).
        let start = 0.3 * (120 + (NSString("Pagó 125 euros en ").size(withAttributes: [.font: NSFont(name: "Helvetica", size: 44)!]).width))
        #expect(abs(mine.minX - start) < 6 && abs(box.minX - start) < 6 && abs(mine.width - 50) < 14, "\(mine) \(box) \(start)")
        if angle == 0 { #expect(mine.contains(CGPoint(x: mine.midX, y: 0.3 * (800 - 640 + 110 - 14))) && mine.height < 16, "\(mine)") }
    }

    /// Página con giro propio, escaneada de lado, o girada después: se lee según se ve.
    @Test func readsTurnedPages() async throws {
        let engine = try await PDFEngine(data: scanPDF([scanned(sentences, quarter: 1)])).rotating(pages: [0], clockwise: true)
        let done = try await recognize(engine), text = try await done.engine.plainText(page: 0), looks = try await same(engine, 0, done.engine, 0)
        #expect(text.contains(sentences[0]) && looks, "\(text)")
        let page = try await done.engine.text(page: 0), box = try #require(try await done.engine.boxes(of: page.matches(of: "montaña"), page: 0).first?.first)
        #expect(box.width > 2 * box.height && box.minY < 80)
        let sideways = try await recognize(PDFEngine(data: scanPDF([scanned(sentences, quarter: 1)])))
        print("De lado:", try await sideways.engine.plainText(page: 0).prefix(80))
    }

    @Test func readsOnlyWhatNeedsIt() async throws {
        let typed = try await PDFEngine(data: elementsPDF()), none = try await recognize(typed)
        #expect(none.engine === typed && none.read == 0)
        let blank = try await recognize(PDFEngine(data: scanPDF([scanned([])])))
        #expect(blank.read == 1 && blank.found.isEmpty)
        // La segunda vez no hay nada que hacer.
        let once = try await recognize(PDFEngine(data: scanPDF([scanned(sentences), scanned(sentences)])), [1])
        #expect(once.found == [1])
        let twice = try await recognize(once.engine)
        #expect(twice.found == [0] && twice.read == 1)
    }

    /// Al borrar la imagen se va también lo reconocido, y mientras tanto no se ofrece como texto editable.
    @Test func recognizedTextBelongsToTheImage() async throws {
        let done = try await recognize(PDFEngine(data: scanPDF([scanned(sentences)]))).engine, found = try await done.elements(page: 0)
        #expect(found.items.map(\.kind) == [.image] && found.isPicture && found.isEditable)
        let empty = try await done.deleting(found.items[0], page: 0), text = try await empty.plainText(page: 0)
        let left = everything(in: try await empty.export(pages: [0]))
        #expect(text.isEmpty && !left.contains(" Tj"))
        // Se puede resaltar.
        let span = try #require(try await done.span(from: CGPoint(x: 40, y: 45), to: CGPoint(x: 160, y: 45), page: 0))
        #expect(!span.boxes.isEmpty)
    }

    @Test func worksInsideFormsAndWithAPassword() async throws {
        let image = scanned(sentences), context = NSMutableData()
        let jpeg = CGImageDestinationCreateWithData(context, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(jpeg, image, nil)
        CGImageDestinationFinalize(jpeg)
        var parts = [Data("<</Type/Catalog/Pages 2 0 R>>".utf8), Data("<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 372 240]>>".utf8),
                     Data("<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</XObject<</F 5 0 R>>>>>>".utf8), Data(rawStream("/F Do").utf8),
                     Data("<</Type/XObject/Subtype/Form/BBox[0 0 372 240]/Resources<</XObject<</I 6 0 R>>>>/Length 27>>stream\nq 372 0 0 240 0 0 cm /I Do Q\nendstream".utf8)]
        parts.append(Data("<</Type/XObject/Subtype/Image/Width 1240/Height 800/BitsPerComponent 8/ColorSpace/DeviceRGB/Filter/DCTDecode/Length \(context.length)>>stream\n".utf8) + (context as Data) + Data("\nendstream".utf8))
        var file = Data("%PDF-1.7\n".utf8)
        for (i, part) in parts.enumerated() { file += Data("\(i + 1) 0 obj ".utf8) + part + Data(" endobj\n".utf8) }
        file += Data("trailer <</Root 1 0 R/Size 7>>\n".utf8)
        let nested = try await recognize(PDFEngine(data: file)), text = try await nested.engine.plainText(page: 0), kinds = try await nested.engine.elements(page: 0).items.map(\.kind)
        #expect(text.contains(sentences[1]) && kinds == [.group])
        let locked = try await recognize(PDFEngine(data: scanPDF([image], password: "clave"), password: "clave")).engine.export(pages: [0])
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: locked) }
        let inside = try await PDFEngine(data: locked, password: "clave").plainText(page: 0)
        #expect(inside.contains(sentences[1]))
    }

    /// Letras que la fuente de la app no tiene.
    @Test func writesAnyAlphabet() async throws {
        let word = RecognizedWord(text: "漢字😀ж", start: CGPoint(x: 20, y: 60), end: CGPoint(x: 120, y: 60), height: 20, isFollowed: false)
        let engine = try await PDFEngine(data: scanPDF([scanned([])])).addingHidden([0: [word]], fonts: testFonts), text = try await engine.plainText(page: 0), out = try await engine.export(pages: [0])
        #expect(text == "漢字😀ж" && PDFDocument(data: out)?.string?.contains("漢字") == true)
    }

    /// Las columnas de un escaneado, que el lector de siempre no ve. Se escriben como columnas: se buscan, se marcan y se censuran como las demás.
    @Test(arguments: [0, 1]) func placesColumns(turns: Int) async throws {
        func column(_ text: String, _ x: CGFloat) -> RecognizedWord {
            RecognizedWord(text: text, start: CGPoint(x: x, y: 30), end: CGPoint(x: x, y: 30 + 20 * CGFloat(text.count)), height: 20, isFollowed: false, isVertical: true)
        }
        var engine = try await PDFEngine(data: scanPDF([scanned([])]))
        if turns == 1 { engine = try await engine.rotating(pages: [0], clockwise: true) }
        let across = RecognizedWord(text: "título", start: CGPoint(x: 20, y: 20), end: CGPoint(x: 80, y: 20), height: 12, isFollowed: false)
        let done = try await engine.addingHidden([0: [across, column("吾輩は猫である", 180), column("名前はまだ無い", 150)]], fonts: testFonts), looks = try await same(engine, 0, done, 0)
        let plain = try await done.plainText(page: 0)
        #expect(looks && plain == "título\n吾輩は猫である\n名前はまだ無い", "\(plain)")
        let text = try await done.text(page: 0), match = try #require(text.matches(of: "である名前").first), boxes = try await done.boxes(of: [match], page: 0)[0]
        #expect(boxes.count == 2 && boxes[0].insetBy(dx: -1, dy: -1).contains(CGRect(x: 181, y: 111, width: 18, height: 58)) && boxes[1].insetBy(dx: -1, dy: -1).contains(CGRect(x: 151, y: 31, width: 18, height: 38)), "\(boxes)")
        let redacted = try await done.redacting(.text(TextSpan(ranges: [match], boxes: boxes)), page: 0).engine
        let left = try await redacted.plainText(page: 0).filter { !$0.isWhitespace }, kinds = try await done.elements(page: 0).items.map(\.kind)
        // La lectura pequeña que hubiera junto a las letras, a su derecha, tampoco se ve; la columna de al lado, sí.
        let image = try await redacted.render(page: 0, scale: 1).image
        #expect(pixel(image, 208, 140)[0] < 10 && pixel(image, 178, 50)[0] < 10 && pixel(image, 216, 140)[0] > 200 && pixel(image, 208, 60)[0] > 200)
        #expect(left == "título吾輩は猫はまだ無い" && kinds == [.image], "\(left) \(kinds)")
    }

    @Test func readsScannedColumns() async throws {
        guard #available(macOS 26, iOS 26, *) else { return }
        let size = CGSize(width: 1240, height: 1240), context = CGContext(data: nil, width: 1240, height: 1240, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(.white)
        context.fill(CGRect(origin: .zero, size: size))
        let text = NSAttributedString(string: "今日は朝から雨が降っていた。\n明日は友だちと東京へ行く。\n新しい本を三冊買いました。", attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("HiraMinProN-W3" as CFString, 60, nil), .init(kCTVerticalFormsAttributeName as String): true])
        let path = CGPath(rect: CGRect(x: 300, y: 120, width: 640, height: 1000), transform: nil), attributes = [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary
        CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(), path, attributes), context)
        let engine = try await PDFEngine(data: scanPDF([context.makeImage()!])), done = try await recognize(engine), read = try await done.engine.plainText(page: 0), looks = try await same(engine, 0, done.engine, 0)
        #expect(looks && read.contains("友だちと東京へ行く"), "\(read)")
        let found = try await done.engine.text(page: 0), box = try #require(try await done.engine.boxes(of: found.matches(of: "東京へ"), page: 0).first?.first)
        #expect(box.height > 2 * box.width, "\(box)")
    }

    @Test func canBeCancelled() async throws {
        let engine = try await PDFEngine(data: scanPDF(Array(repeating: scanned(sentences), count: 12)))
        let task = Task { try await recognize(engine) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let wait = try await ContinuousClock().measure { await #expect(throws: CancellationError.self) { try await task.value } }
        #expect(wait < .seconds(5))
    }
}

@MainActor @Suite struct RecognitionModelTests {
    @Test func recognizesUndoesAndFinds() async throws {
        let original = scanPDF([scanned(sentences), scanned([]), scanned(sentences)]), url = try tempFile(original, "acta.pdf"), model = EditorModel(fonts: testFonts)
        await model.open(url)
        model.goToPage(1)
        await model.recognizeText(inWholeDocument: true)
        #expect(model.currentPage == 1 && model.recognition == nil && model.hasUnsavedChanges && model.errorMessage == nil)
        #expect(model.hint?.contains("2 páginas") == true, "\(model.hint ?? "")")
        model.search.open()
        model.search.query = "logroño"
        for _ in 0..<300 where model.search.isRunning || model.search.results.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.search.results.map(\.page) == [0, 2])
        // Ya no queda nada que leer.
        await model.recognizeText(inWholeDocument: true)
        #expect(model.hint?.contains("No se ha encontrado texto") == true)
        model.undo()
        #expect(!model.hasUnsavedChanges && !model.canUndo)
        let after = try Data(contentsOf: url)
        #expect(after == original)
    }

    @Test func cancellingChangesNothing() async throws {
        let model = EditorModel(fonts: testFonts)
        await model.open(try tempFile(scanPDF(Array(repeating: scanned(sentences), count: 10)), "acta.pdf"))
        let task = Task { await model.recognizeText(inWholeDocument: true) }
        for _ in 0..<500 where model.recognition == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.cancelRecognition()
        await task.value
        #expect(model.recognition == nil && !model.hasUnsavedChanges && model.errorMessage == nil && !model.isEditing)
    }
}

@Suite struct RecognitionSampleTests {
    /// Páginas de libros convertidas en escaneados: torcidas, con ruido y en JPEG. Se comparan con el texto verdadero.
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let book = try await PDFEngine(data: Data(contentsOf: file)), clock = ContinuousClock()
        var images: [CGImage] = [], truth: [Set<String>] = []
        func words(_ text: String) -> Set<String> { Set(text.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count > 3 }) }
        for page in stride(from: book.pageSizes.count / 5, to: book.pageSizes.count, by: max(1, book.pageSizes.count / 12)) where images.count < 2 {
            let known = words(try await book.plainText(page: page))
            guard known.count > 60 else { continue }
            let clean = try await book.render(page: page, scale: 200 / 72).image
            let context = CGContext(data: nil, width: clean.width, height: clean.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(gray: 0.95, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: clean.width, height: clean.height))
            context.translateBy(x: CGFloat(clean.width) / 2, y: CGFloat(clean.height) / 2)
            context.rotate(by: .pi / 180)
            context.draw(clean, in: CGRect(x: -clean.width / 2, y: -clean.height / 2, width: clean.width, height: clean.height))
            let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
            var seed: UInt32 = 3
            for i in stride(from: 0, to: context.bytesPerRow * clean.height, by: 4) {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Int(seed >> 27) - 16
                for c in 0..<3 { bytes[i + c] = UInt8(min(max(Int(bytes[i + c]) + noise, 0), 255)) }
            }
            images.append(context.makeImage()!)
            truth.append(known)
        }
        guard !images.isEmpty else { return }
        let engine = try await PDFEngine(data: scanPDF(images))
        var done: PDFEngine.Recognition?
        let time = try await clock.measure { done = try await recognize(engine) }
        let result = try #require(done).engine
        var hits = 0, total = 0, looks = true
        for page in images.indices {
            let read = words(try await result.plainText(page: page))
            hits += truth[page].intersection(read).count
            total += truth[page].count
            let isSame = try await same(engine, page, result, page)
            looks = looks && isSame
        }
        print("MUESTRA OCR \(file.lastPathComponent): \(images.count) páginas en \(time), \(hits) de \(total) palabras (\(hits * 100 / total) %), aspecto igual: \(looks)")
        #expect(looks && hits * 100 > total * 85)
        if let dir = ProcessInfo.processInfo.environment["PDF_COPIES_OUT"] {
            try await engine.export(pages: Array(images.indices)).write(to: URL(fileURLWithPath: dir).appendingPathComponent("escaneado \(file.lastPathComponent)"))
        }
    }
}
