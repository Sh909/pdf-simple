#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// Diferencia media por canal entre dos dibujos, de 0 a 255.
private func difference(_ a: CGImage, _ b: CGImage) -> Double {
    guard a.width == b.width, a.height == b.height, let x = a.dataProvider?.data as Data?, let y = b.dataProvider?.data as Data?, x.count == y.count else { return 255 }
    return x.withUnsafeBytes { x in y.withUnsafeBytes { y in
        var total = 0
        for i in 0..<x.count { total += abs(Int(x[i]) - Int(y[i])) }
        return Double(total) / Double(x.count)
    } }
}
/// Degradado suave con algo de ruido, como una foto. `n` canales.
private func photo(_ w: Int, _ h: Int, _ n: Int) -> Data {
    var seed: UInt32 = 7
    var out = Data(capacity: w * h * n)
    for y in 0..<h { for x in 0..<w { for c in 0..<n {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        let base = [x * 200 / w, y * 200 / h, (x + y) * 200 / (w + h), 20][c]
        out.append(UInt8(20 + base + Int(seed >> 28)))
    } } }
    return out
}
/// Una imagen sin comprimir, con máscara suave, dibujada a 2×2 pulgadas dentro de un formulario; y metadatos internos.
private func photoPDF(space: String = "/DeviceRGB", channels: Int = 3, side: Int = 900, extra: String = "", also: String = "") -> Data {
    func object(_ dict: String, _ data: Data) -> Data { Data("<<\(dict)/Length \(data.count)>>stream\n".utf8) + data + Data("\nendstream".utf8) }
    let parts: [Data] = [
        Data("<</Type/Catalog/Pages 2 0 R/Metadata 9 0 R>>".utf8),
        Data("<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 300 300]>>".utf8),
        Data("<</Type/Page/Parent 2 0 R/Contents 4 0 R/PieceInfo<</App<</Private(DATOSINTERNOS)>>>>/Resources<<\(helvetica)/XObject<</F 5 0 R>>\(also)>>>>".utf8),
        object("", Data("q 2 0 0 2 0 0 cm /F Do Q BT /F 20 Tf 20 270 Td (Texto intacto) Tj ET".utf8)),
        object("/Type/XObject/Subtype/Form/BBox[0 0 150 150]/Matrix[1 0 0 1 10 10]/Resources<</XObject<</I 6 0 R>>>>", Data("q 72 0 0 72 0 0 cm /I Do Q".utf8)),
        object("/Type/XObject/Subtype/Image/Width \(side)/Height \(side)/BitsPerComponent 8/ColorSpace \(space)/SMask 7 0 R/Metadata 8 0 R\(extra)", photo(side, side, channels)),
        object("/Type/XObject/Subtype/Image/Width \(side)/Height \(side)/BitsPerComponent 8/ColorSpace/DeviceGray", photo(side, side, 1)),
        object("/Type/Metadata/Subtype/XML", Data(String(repeating: "METADATOIMAGEN ", count: 50).utf8)),
        object("/Type/Metadata/Subtype/XML", Data("<x>AUTORDELDOCUMENTO</x>".utf8)),
    ]
    var out = Data("%PDF-1.7\n".utf8)
    for (i, part) in parts.enumerated() { out += Data("\(i + 1) 0 obj ".utf8) + part + Data(" endobj\n".utf8) }
    return out + Data("trailer <</Root 1 0 R/Size \(parts.count + 1)>>\n".utf8)
}
private func imageWidth(_ data: Data) throws -> Int {
    let document = try #require(CGPDFDocument(CGDataProvider(data: data as CFData)!)), page = try #require(document.page(at: 1)?.dictionary)
    var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?, form: CGPDFStreamRef?, image: CGPDFStreamRef?, width = 0
    CGPDFDictionaryGetDictionary(page, "Resources", &resources)
    CGPDFDictionaryGetDictionary(try #require(resources), "XObject", &objects)
    CGPDFDictionaryGetStream(try #require(objects), "F", &form)
    CGPDFDictionaryGetDictionary(CGPDFStreamGetDictionary(try #require(form))!, "Resources", &resources)
    CGPDFDictionaryGetDictionary(try #require(resources), "XObject", &objects)
    CGPDFDictionaryGetStream(try #require(objects), "I", &image)
    CGPDFDictionaryGetInteger(CGPDFStreamGetDictionary(try #require(image))!, "Width", &width)
    return width
}

@Suite struct CopyOptionsEngineTests {
    @Test(arguments: [("/DeviceRGB", 3), ("/DeviceGray", 1), ("/DeviceCMYK", 4), ("[/Separation/Verde/DeviceCMYK<</FunctionType 2/Domain[0 1]/C0[0 0 0 0]/C1[1 0 1 0]/N 1>>]", 1)])
    func shrinksImagesToWhatIsSeen(space: String, channels: Int) async throws {
        let data = photoPDF(space: space, channels: channels), engine = try await PDFEngine(data: data), before = try await engine.render(page: 0, scale: 1).image
        var sizes = [data.count]
        // La imagen se ve a 2 pulgadas.
        for (size, width) in [(CopyOptions.Size.lossless, 900), (.medium, 300), (.small, 192)] {
            let out = try await engine.export(pages: [0], options: CopyOptions(size: size)), copy = try await PDFEngine(data: out)
            let change = difference(before, try await copy.render(page: 0, scale: 1).image), seen = try imageWidth(out)
            #expect(seen == width && change < 1.5, "\(size) \(seen) \(change)")
            let text = everything(in: out)
            #expect(!text.contains("METADATOIMAGEN") && !text.contains("DATOSINTERNOS") && text.contains("AUTORDELDOCUMENTO"))
            #expect(PDFDocument(data: out)?.string?.contains("Texto intacto") == true)
            sizes.append(out.count)
        }
        #expect(sizes == sizes.sorted(by: >) && sizes[2] < sizes[0] / 10, "\(sizes)")
    }

    /// Lo que no se sabe reducir sin cambiar el aspecto se queda como está.
    @Test(arguments: [("[/Indexed/DeviceRGB 255<\(String(repeating: "102030", count: 256))>]", ""), ("/DeviceGray", "/Mask[0 10]"), ("/DeviceGray", "/DecodeParms<</ColorTransform 0>>")])
    func leavesOddImagesAlone(space: String, extra: String) async throws {
        let out = try await PDFEngine(data: photoPDF(space: space, channels: 1, extra: extra)).export(pages: [0], options: CopyOptions(size: .small))
        #expect(try imageWidth(out) == 900)
    }

    /// La misma imagen se usa también en un motivo, donde no se sabe a qué tamaño se ve.
    @Test func leavesImagesUsedElsewhereAlone() async throws {
        let pattern = "/Pattern<</P 5 0 R>>"
        let out = try await PDFEngine(data: photoPDF(also: pattern)).export(pages: [0], options: CopyOptions(size: .small))
        #expect(try imageWidth(out) == 900)
    }

    @Test func alreadySmallStaysIdentical() async throws {
        let engine = try await PDFEngine(data: photoPDF()), once = try await engine.export(pages: [0], options: CopyOptions(size: .small))
        let again = try await PDFEngine(data: once).export(pages: [0], options: CopyOptions(size: .small)), same = try await engine.export(pages: [0], options: CopyOptions())
        #expect(again.count <= once.count && again.count > once.count * 9 / 10 && same == photoPDF())
    }

    @Test func setsChangesAndRemovesThePassword() async throws {
        let engine = try await PDFEngine(data: elementsPDF()), secret = "clavé ñ €"
        let locked = try await engine.export(pages: [1, 0], options: CopyOptions(protection: .password(secret)))
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: locked) }
        await #expect(throws: PDFError.wrongPassword) { try await PDFEngine(data: locked, password: "otra") }
        #expect(!everything(in: locked).contains("SECRETO"))
        let kit = try #require(PDFDocument(data: locked))
        #expect(kit.isLocked && !kit.unlock(withPassword: "clave") && kit.unlock(withPassword: secret) && kit.pageCount == 2)
        #expect(kit.allowsCopying && kit.allowsPrinting && kit.string?.contains("SECRETO") == true)
        // Escrita con los acentos separados, como en algunos teclados.
        let opened = try await PDFEngine(data: locked, password: secret.decomposedStringWithCanonicalMapping)
        #expect(!opened.restrictsEditing && opened.isProtected && opened.canChangeProtection)
        let kept = try await opened.export(pages: [0], options: CopyOptions(size: .lossless))
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: kept) }
        let changed = try await opened.export(pages: [0], options: CopyOptions(protection: .password("nueva")))
        await #expect(throws: PDFError.wrongPassword) { try await PDFEngine(data: changed, password: secret) }
        _ = try await PDFEngine(data: changed, password: "nueva")
        let free = try await opened.export(pages: [0], options: CopyOptions(protection: .none))
        #expect(PDFDocument(data: free)?.isEncrypted == false)
    }

    /// Quien abre un PDF restringido sin ser su autor no puede quitarle la protección.
    @Test func restrictedFilesKeepTheirProtection() async throws {
        let plain = try #require(PDFDocument(data: makePDF())), url = try tempFile(Data(), "r.pdf")
        #expect(plain.write(to: url, withOptions: [.ownerPasswordOption: "autor", .accessPermissionsOption: 0]))
        let engine = try await PDFEngine(data: Data(contentsOf: url))
        #expect(engine.restrictsEditing && !engine.canChangeProtection)
        await #expect(throws: PDFError.self) { try await engine.export(pages: [0], options: CopyOptions(protection: .none)) }
        await #expect(throws: PDFError.self) { try await engine.export(pages: [0], options: CopyOptions(protection: .password("x"))) }
        #expect(!CopyOptions.isValid(password: "") && !CopyOptions.isValid(password: String(repeating: "ñ", count: 64)) && CopyOptions.isValid(password: String(repeating: "a", count: 127)))
    }
}

@MainActor @Suite struct CopyOptionsModelTests {
    @Test func savesAReducedAndProtectedCopy() async throws {
        let original = photoPDF(), url = try tempFile(original, "foto.pdf"), model = EditorModel(fonts: testFonts)
        await model.open(url)
        #expect(await model.saveCopy(in: url.deletingLastPathComponent(), options: CopyOptions(size: .small, protection: .password("clave"))))
        let copy = try Data(contentsOf: try #require(model.savedCopy))
        #expect(copy.count < original.count / 10 && PDFDocument(data: copy)?.isLocked == true && !model.hasUnsavedChanges)
        #expect(model.savedNote?.contains("antes") == true && model.savedNote?.contains("contraseña") == true)
        #expect(try Data(contentsOf: url) == original)
        // El aviso no se repite en la copia siguiente.
        #expect(await model.saveCopy(in: url.deletingLastPathComponent()))
        #expect(model.savedNote == nil && model.savedCopy?.lastPathComponent == "foto - editado 2.pdf")
    }
}

@Suite struct CopyOptionsSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let data = try Data(contentsOf: file), engine = try await PDFEngine(data: data), all = Array(engine.pageSizes.indices), clock = ContinuousClock()
        // Sobre todo páginas con imágenes, que son las que cambian.
        var checked: [Int] = []
        for page in stride(from: 0, to: all.count, by: max(1, all.count / 20)) where checked.count < 6 {
            if try await engine.elements(page: page).items.contains(where: { $0.kind == .image && $0.bounds.width > 80 }) { checked.append(page) }
        }
        checked += [2, all.count / 2]
        var report: [String] = [], problems: [String] = []
        for size in [CopyOptions.Size.lossless, .medium, .small] {
            var out = Data()
            let time = try await clock.measure { out = try await engine.export(pages: all, options: CopyOptions(size: size)) }
            let copy = try await PDFEngine(data: out)
            var worst = 0.0
            for page in checked {
                let old = try await engine.render(page: page, scale: 1).image, new = try await copy.render(page: page, scale: 1).image, change = difference(old, new)
                worst = max(worst, change)
                if change > (size == .lossless ? 0 : 3) { problems.append("\(size) pág. \(page + 1): \(change)") }
                let a = try await engine.elements(page: page).items.map(\.kind), b = try await copy.elements(page: page).items.map(\.kind)
                if a != b { problems.append("\(size) pág. \(page + 1): elementos") }
            }
            if let dir = ProcessInfo.processInfo.environment["PDF_COPIES_OUT"] { try out.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(size) \(file.lastPathComponent)")) }
            report.append("\(size) \(out.count * 100 / data.count) % en \(time.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))), diferencia ≤ \(String(format: "%.2f", worst)) en \(checked.count) págs.")
        }
        print("MUESTRA COPIA \(file.lastPathComponent) (\(data.count / 1_000_000) MB): \(report.joined(separator: " | ")), problemas \(problems)")
        #expect(problems.isEmpty)
    }
}
