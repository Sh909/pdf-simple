import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple
#if os(iOS)
import UIKit
#endif

/// Una página con texto, un subrayado que se imprime (verde) y otro que no (rojo), un campo relleno y otra página detrás.
private func printablePDF(rotate: Int = 0, box: String = "[0 0 300 200]") -> Data {
    rawPDF([
        "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[9 0 R]/NeedAppearances true/DR<</Font<</Helv 10 0 R>>>>/DA(/Helv 12 Tf 0 g)>>>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 200]/Resources<<\(helvetica)>>>>",
        "<</Type/Page/Parent 2 0 R/Rotate \(rotate)/CropBox\(box)/Contents 5 0 R/Annots[6 0 R 7 0 R 9 0 R]>>",
        "<</Type/Page/Parent 2 0 R/Contents 8 0 R>>",
        rawStream("BT /F 20 Tf 40 150 Td (Primera) Tj ET"),
        "<</Type/Annot/Subtype/Square/F 4/Rect[40 100 80 120]/AP<</N 11 0 R>>>>",
        "<</Type/Annot/Subtype/Square/F 0/Rect[100 100 140 120]/AP<</N 12 0 R>>>>",
        rawStream("BT /F 20 Tf 40 150 Td (Segunda) Tj ET"),
        "<</Type/Annot/Subtype/Widget/FT/Tx/T(campo)/F 4/V(Relleno)/Rect[40 40 200 60]/DA(/Helv 12 Tf 0 g)>>",
        "<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>",
        rawStream("0 1 0 rg 0 0 40 20 re f", "/Type/XObject/Subtype/Form/BBox[0 0 40 20]"),
        rawStream("1 0 0 rg 0 0 40 20 re f", "/Type/XObject/Subtype/Form/BBox[0 0 40 20]"),
    ])
}
private func rgb(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> [Int] { pixel(image, Int(x), Int(y)).prefix(3).map(Int.init) }

/// Recuadro de lo que está pintado de verde.
private func green(_ image: CGImage) -> CGRect {
    guard let data = image.dataProvider?.data as Data? else { return .null }
    var found = CGRect.null
    data.withUnsafeBytes { bytes in
        for y in 0..<image.height { for x in 0..<image.width {
            let i = y * image.bytesPerRow + x * 4
            if bytes[i] < 5, bytes[i + 1] > 250, bytes[i + 2] < 5 { found = found.union(CGRect(x: x, y: y, width: 1, height: 1)) }
        } }
    }
    return found
}

@Suite struct PrintEngineTests {
    @Test func drawsWhatIsPrintedAndNothingElse() async throws {
        let data = printablePDF(), engine = try await PDFEngine(data: data), out = try await engine.forPrinting(pages: [1, 0])
        let pdf = try #require(PDFDocument(data: out)), first = try #require(pdf.page(at: 0)), second = try #require(pdf.page(at: 1))
        #expect(pdf.pageCount == 2 && first.string?.contains("Segunda") == true && second.string?.contains("Primera") == true)
        // El campo ya es texto de la página, y no queda ninguna anotación.
        #expect(second.string?.contains("Relleno") == true && second.annotations.isEmpty)
        let image = try await PDFEngine(data: out).render(page: 1, scale: 1).image
        #expect(rgb(image, 60, 90) == [0, 255, 0] && rgb(image, 120, 90) == [255, 255, 255])
        #expect(engine.pageSizes.count == 2)
    }

    @Test func marksAreKept() async throws {
        let engine = try await PDFEngine(data: elementsPDF()), found = try await engine.elements(page: 0)
        let text = try #require(found.items.first { if case .text = $0.kind { true } else { false } })
        let marked = try await engine.marking(try #require(try await engine.span(of: text, page: 0)), as: .highlight, color: .yellow, page: 0)
        let out = try await PDFEngine(data: try await marked.forPrinting(pages: [0]))
        let old = try await marked.render(page: 0, scale: 2).image, new = try await out.render(page: 0, scale: 2).image
        // Solo cambia el suavizado de las letras: el amarillo y el negro ocupan lo mismo.
        func count(_ image: CGImage, _ matches: (Int, Int, Int) -> Bool) throws -> Double {
            let data = try #require(image.dataProvider?.data as Data?)
            return Double((0..<image.width * image.height).count { let i = $0 / image.width * image.bytesPerRow + $0 % image.width * 4; return matches(Int(data[i + 2]), Int(data[i + 1]), Int(data[i])) })
        }
        for matches in [{ r, g, b in r > 200 && g > 150 && b < 120 }, { r, g, b in max(r, g, b) < 40 }] as [(Int, Int, Int) -> Bool] {
            let before = try count(old, matches), after = try count(new, matches)
            #expect(before > 1000 && abs(before - after) < 0.15 * before, "\(before) \(after)")
        }
    }

    /// El sistema no sabe la contraseña: recibe las páginas sin ella.
    @Test func protectedFilesCanBePrinted() async throws {
        let engine = try await PDFEngine(data: makePDF(pages: 2, password: "clave"), password: "clave")
        let pdf = try #require(PDFDocument(data: try await engine.forPrinting(pages: [1])))
        #expect(!pdf.isEncrypted && pdf.pageCount == 1)
    }

    @Test func respectsAFileThatCannotBePrinted() async throws {
        let locked = try #require(PDFDocument(data: makePDF())?.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "autor", .accessPermissionsOption: 0]))
        let engine = try await PDFEngine(data: locked)
        #expect(!engine.allowsPrinting)
        await #expect(throws: PDFError.self) { try await engine.forPrinting(pages: [0]) }
        #expect(try await PDFEngine(data: makePDF()).allowsPrinting)
    }
}

@MainActor @Suite struct PrintModelTests {
    @Test func printsTheDocumentOrTheChosenPages() async throws {
        let data = makePDF(pages: 5), url = try tempFile(data, "informe.pdf"), model = EditorModel()
        #expect(!model.canPrint)
        let nothing = await model.dataToPrint()
        #expect(nothing == nil)
        await model.open(url)
        model.deletePage(at: 0)
        #expect(PDFDocument(data: try #require(await model.dataToPrint()))?.pageCount == 4)
        #expect(PDFDocument(data: try #require(await model.dataToPrint(at: 1)))?.pageCount == 1)
        model.selectPages([model.pages[0], model.pages[2], model.pages[3]])
        #expect(PDFDocument(data: try #require(await model.dataToPrint(at: 2)))?.pageCount == 3)
        // Imprimir no guarda ni cambia nada.
        #expect(model.hasUnsavedChanges && model.savedCopy == nil && model.pageCount == 4 && model.errorMessage == nil && model.canPrint)
        #expect(try Data(contentsOf: url) == data)
    }

    @Test func explainsWhyItCannotPrint() async throws {
        let locked = try #require(PDFDocument(data: makePDF())?.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "autor", .accessPermissionsOption: 0]))
        let model = EditorModel()
        await model.open(try tempFile(locked, "cerrado.pdf"))
        let nothing = await model.dataToPrint()
        #expect(nothing == nil && model.errorTitle == "No se ha podido imprimir" && model.errorMessage == "El autor de este PDF no permite imprimirlo.")
    }

    #if os(iOS)
    @Test func theSystemAcceptsThePages() async throws {
        let out = try await PDFEngine(data: printablePDF()).forPrinting(pages: [0, 1])
        #expect(UIPrintInteractionController.canPrint(out))
    }
    #endif
}

#if os(macOS)
/// Con PDF reales (véase SampleTests): las primeras páginas se preparan para imprimir y se ven igual que en la pantalla.
@Suite struct PrintSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let engine = try await PDFEngine(data: try Data(contentsOf: file)), all = Array(engine.pageSizes.indices), clock = ContinuousClock()
        var out = Data()
        let time = try await clock.measure { out = try await engine.forPrinting(pages: all) }
        let copy = try await PDFEngine(data: out)
        var different: [Int] = []
        for page in stride(from: 0, to: all.count, by: max(1, all.count / 20)) {
            let a = try await engine.render(page: page, scale: 1).image, b = try await copy.render(page: page, scale: 1).image
            if pixelsChanged(a, b, outside: .null, scale: 1) != 0 { different.append(page) }
        }
        print("MUESTRA \(file.lastPathComponent): preparar \(all.count) págs para imprimir en \(time), \(out.count / 1024) KB, páginas distintas \(different)")
        #expect(different.isEmpty)
    }
}

@MainActor @Suite struct PrintViewTests {
    /// Imprime en un archivo, sin panel ni impresora.
    private func printed(_ data: Data, paper: NSSize = NSSize(width: 595, height: 842), range: ClosedRange<Int>? = nil) throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        var settings: [NSPrintInfo.AttributeKey: Any] = [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: file]
        if let range {
            settings[.allPages] = false
            settings[.firstPage] = range.lowerBound
            settings[.lastPage] = range.upperBound
        }
        let info = NSPrintInfo(dictionary: settings)
        info.paperSize = paper
        let operation = try #require(PrintView(data)).operation(name: "prueba", info: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        #expect(operation.run())
        return try Data(contentsOf: file)
    }

    @Test func eachPageGoesOnItsSheet() async throws {
        let data = makePDF(pages: 5)
        let all = try #require(PDFDocument(data: try printed(data)))
        #expect(all.pageCount == 5)
        for number in 0..<5 { #expect(all.page(at: number)?.string == PDFDocument(data: data)?.page(at: number)?.string) }
        let some = try #require(PDFDocument(data: try printed(data, range: 2...3)))
        #expect(some.pageCount == 2 && some.page(at: 0)?.string == PDFDocument(data: data)?.page(at: 1)?.string)
    }

    /// Página entera, centrada, a su tamaño y derecha, con cualquier giro y con un recorte que no empieza en cero.
    @Test(arguments: [0, 90, 180, 270], ["[0 0 300 200]", "[20 30 260 190]"]) func pagesKeepTheirPlace(rotate: Int, box: String) async throws {
        let source = try await PDFEngine(data: printablePDF(rotate: rotate, box: box)), size = source.pageSizes[0]
        let sheet = try await PDFEngine(data: try printed(try await source.forPrinting(pages: [0])))
        let paper = sheet.pageSizes[0]
        #expect((paper.width > paper.height) == (size.width > size.height))
        let area = CGRect(x: (paper.width - size.width) / 2, y: (paper.height - size.height) / 2, width: size.width, height: size.height)
        let expected = try await PDFEngine(data: try await source.forPrinting(pages: [0])).render(page: 0, scale: 1).image
        let got = try await sheet.render(page: 0, scale: 1).image
        let a = green(expected), b = green(got)
        #expect(!a.isNull && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2)
        #expect(abs(a.minX + area.minX - b.minX) <= 1 && abs(a.minY + area.minY - b.minY) <= 1, "\(a) \(b) \(area)")
        #expect(PDFDocument(data: try await source.forPrinting(pages: [0]))?.page(at: 0)?.string?.contains("Primera") == true)
    }

    /// Una página mayor que el papel se reduce entera; una apaisada entre páginas de pie se gira.
    @Test func bigAndSidewaysPagesFit() async throws {
        let data = rawPDF([
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/Resources<<>>>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 1190 1684]/Contents 5 0 R>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 800 500]/Contents 6 0 R>>",
            rawStream("0 1 0 rg 0 0 1190 1684 re f"), rawStream("0 1 0 rg 0 0 800 500 re f"),
        ])
        let sheet = try await PDFEngine(data: try printed(data))
        #expect(sheet.pageSizes == [CGSize(width: 595, height: 842), CGSize(width: 595, height: 842)])
        for page in 0...1 {
            let box = green(try await sheet.render(page: page, scale: 1).image)
            let shape = page == 0 ? 1684.0 / 1190 : 800.0 / 500
            #expect(abs(box.height / box.width - shape) < 0.02 && box.height > 700 && box.minX > 0 && box.maxX < 595, "\(box)")
        }
    }
}
#endif
