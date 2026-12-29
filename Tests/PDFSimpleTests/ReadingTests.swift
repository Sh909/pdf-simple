import CoreGraphics
import Foundation
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// Seis páginas de 200×300, con índice de dos niveles, enlaces de cada clase y encuadernación a la derecha.
func bookPDF(rotate: Int = 0, direction: String = "/R2L") -> Data {
    let kids = (0..<6).map { "\(10 + $0) 0 R" }.joined(separator: " ")
    var s = """
    %PDF-1.7
    1 0 obj <</Type/Catalog/Pages 2 0 R/Outlines 3 0 R/ViewerPreferences<</Direction \(direction)>>>> endobj
    2 0 obj <</Type/Pages/Kids[\(kids)]/Count 6>> endobj
    3 0 obj <</First 4 0 R/Last 7 0 R/Count 3>> endobj
    4 0 obj <</Title(Primero)/Parent 3 0 R/Next 6 0 R/First 5 0 R/Last 5 0 R/Count 1/Dest[10 0 R/Fit]>> endobj
    5 0 obj <</Title<FEFF00C10072006200F3006C>/Parent 4 0 R/A<</S/GoTo/D[13 0 R/XYZ 0 300 0]>>>> endobj
    6 0 obj <</Title(Web)/Parent 3 0 R/Prev 4 0 R/Next 7 0 R/A<</S/URI/URI(https://example.com/a?b=c)>>>> endobj
    7 0 obj <</Title(Abre otro programa)/Parent 3 0 R/Prev 6 0 R/Next 4 0 R/A<</S/Launch/F(malo.app)>>>> endobj
    8 0 obj <</Type/Font/Subtype/Type1/BaseFont/Helvetica>> endobj

    """
    for i in 0..<6 {
        let links = i == 0 ? """
        /Annots[<</Subtype/Link/Rect[20 200 80 220]/Dest[12 0 R/Fit]>>
        <</Subtype/Link/Rect[100 200 180 220]/A<</S/URI/URI(mailto:a@example.com)>>>>
        <</Subtype/Link/Rect[100 150 180 170]/A<</S/URI/URI(file:///etc/passwd)>>>>
        <</Subtype/Link/Rect[100 100 180 120]/A<</S/JavaScript/JS(app.alert\\(1\\))>>>>]
        """ : ""
        s += "\(10 + i) 0 obj <</Type/Page/Parent 2 0 R/MediaBox[0 0 200 300]/Rotate \(rotate)/Resources<</Font<</F 8 0 R>>>>/Contents \(20 + i) 0 R\(links)>> endobj\n"
        let text = "BT /F 10 Tf 20 \(i == 0 ? 50 : 280) Td (\(i == 0 ? "Mira www.example.org/x ahora" : "hoja \(i + 1)")) Tj ET"
        s += "\(20 + i) 0 obj <</Length \(text.count)>> stream\n\(text)\nendstream endobj\n"
    }
    return Data((s + "trailer <</Root 1 0 R/Size 30>>").utf8)
}

@Suite struct ReadingEngineTests {
    @Test func readsTheOutline() async throws {
        let items = try await PDFEngine(data: bookPDF()).outline()
        #expect(items.map(\.title) == ["Primero", "Web", "Abre otro programa"])
        #expect(items.map(\.target) == [.page(0), .web(try #require(URL(string: "https://example.com/a?b=c"))), nil])
        // El último apunta otra vez al primero: no se repite sin fin.
        #expect(items[0].children?.map(\.title) == ["Árból"] && items[0].children?.first?.target == .page(3))
        #expect(items[1].children == nil)
        #expect(try await PDFEngine(data: makePDF()).outline().isEmpty)
    }

    @Test(arguments: [0, 90, 180, 270]) func readsTheLinks(rotate: Int) async throws {
        let engine = try await PDFEngine(data: bookPDF(rotate: rotate, direction: "/L2R")), links = try await engine.links(page: 0)
        // Ni archivos ni programas: solo páginas y direcciones.
        #expect(links.map(\.target) == [.page(2), .web(try #require(URL(string: "mailto:a@example.com"))), .web(try #require(URL(string: "http://www.example.org/x")))])
        let expected = switch rotate {
        case 90: CGRect(x: 200, y: 20, width: 20, height: 60)
        case 180: CGRect(x: 120, y: 200, width: 60, height: 20)
        case 270: CGRect(x: 80, y: 120, width: 20, height: 60)
        default: CGRect(x: 20, y: 80, width: 60, height: 20)
        }
        let box = try #require(links.first?.areas.first)
        #expect(abs(box.minX - expected.minX) < 0.1 && abs(box.minY - expected.minY) < 0.1 && abs(box.maxX - expected.maxX) < 0.1 && abs(box.maxY - expected.maxY) < 0.1)
        #expect(try await engine.links(page: 1).isEmpty)
    }

    /// Un índice escrito por Core Graphics, que cuenta las páginas desde 1.
    @Test func readsAnOutlineMadeByTheSystem() async throws {
        let data = NSMutableData(), consumer = try #require(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 200, height: 100)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for _ in 0..<40 { context.beginPDFPage(nil); context.endPDFPage() }
        let chapters = (0..<4).map { chapter -> [CFString: Any] in
            [kCGPDFOutlineTitle: "Capítulo \(chapter) 日本", kCGPDFOutlineDestination: chapter * 10 + 1,
             kCGPDFOutlineChildren: (0..<3).map { [kCGPDFOutlineTitle: "Parte \($0)", kCGPDFOutlineDestination: chapter * 10 + $0 + 2] as [CFString: Any] }]
        }
        CGPDFContextSetOutline(context, [kCGPDFOutlineChildren: chapters] as CFDictionary)
        context.closePDF()
        let engine = try await PDFEngine(data: data as Data), items = await engine.outline()
        try #require(items.count == 4)
        #expect(items.map(\.title) == (0..<4).map { "Capítulo \($0) 日本" } && items.map(\.target) == [0, 10, 20, 30].map { .page($0) })
        #expect(items[2].children?.map(\.target) == [21, 22, 23].map { .page($0) })
        // Unido detrás de otro PDF, cada entrada lleva a su página en el resultado.
        let joined = try await PDFEngine(data: makePDF(pages: 5)).appending(engine).outline()
        func targets(_ items: [OutlineItem]) -> [LinkTarget] { items.flatMap { [$0.target].compactMap { $0 } + targets($0.children ?? []) } }
        #expect(Set(targets(joined)) == Set(targets(items).map { if case .page(let page) = $0 { .page(page + 5) } else { $0 } }))
    }

    /// Un índice que no lleva a ninguna parte no se enseña.
    @MainActor @Test func hidesAUselessOutline() async throws {
        let data = Data("%PDF-1.4\n1 0 obj <</Type/Catalog/Pages 2 0 R/Outlines 4 0 R>> endobj 2 0 obj <</Type/Pages/Kids[3 0 R]/Count 1>> endobj 3 0 obj <</Type/Page/Parent 2 0 R/MediaBox[0 0 9 9]>> endobj 4 0 obj <</First 5 0 R/Last 5 0 R/Count 1>> endobj 5 0 obj <</Title(Nada)/Parent 4 0 R>> endobj trailer <</Root 1 0 R/Size 6>>".utf8)
        let engine = try await PDFEngine(data: data)
        #expect(await engine.outline().count == 1)
        #expect(await OpenDocument(engine: engine, url: URL(fileURLWithPath: "/a.pdf")).outline().isEmpty)
    }

    @Test func knowsTheBinding() async throws {
        #expect(try await PDFEngine(data: bookPDF()).isRightToLeft)
        #expect(try await !PDFEngine(data: bookPDF(direction: "/L2R")).isRightToLeft)
        #expect(try await !PDFEngine(data: makePDF()).isRightToLeft)
    }

    @Test(arguments: ["javascript:alert(1)", "file:///etc/passwd", "x-apple.systempreferences:", "http://", "nada", ""]) func rejectsOtherAddresses(_ address: String) {
        #expect(LinkTarget(address: address) == nil)
    }
}

/// Preferencias propias de cada test, para no tocar las de la app.
private func ownSettings() throws -> UserDefaults { try #require(UserDefaults(suiteName: "local.pdfsimple.tests." + UUID().uuidString)) }

@MainActor @Suite struct ReadingModelTests {
    @Test(arguments: [(7, false, true, [[0], [1], [2], [3], [4], [5], [6]]), (7, true, true, [[0], [1, 2], [3, 4], [5, 6]]), (6, true, true, [[0], [1, 2], [3, 4], [5]]),
                      (5, true, false, [[0, 1], [2, 3], [4]]), (1, true, false, [[0]])] as [(Int, Bool, Bool, [[Int]])])
    func pairsThePages(count: Int, isDouble: Bool, coverAlone: Bool, expected: [[Int]]) {
        for (position, group) in expected.flatMap({ group in group.map { ($0, group) } }) {
            #expect(Array(EditorModel.spread(at: position, of: count, isDouble: isDouble, coverAlone: coverAlone)) == group)
        }
        #expect(EditorModel.spread(at: 0, of: 0, isDouble: isDouble, coverAlone: coverAlone).isEmpty)
    }

    private func opened(_ settings: UserDefaults) async throws -> EditorModel {
        let model = EditorModel(fonts: testFonts, settings: settings)
        await model.open(try tempFile(bookPDF(), "libro.pdf"))
        return model
    }

    @Test func turnsTwoPagesAtATime() async throws {
        let settings = try ownSettings(), model = try await opened(settings)
        #expect(model.isRightToLeft && !model.isReading)
        model.showsTwoPages = true
        // Al editar siempre se ve una.
        #expect(model.spread == 0..<1 && model.pageStatus == "1 de 6")
        await model.setReading(true)
        #expect(model.isReading && !model.canGoBack)
        model.turnPage(1)
        #expect(model.spread == 1..<3 && model.pageStatus == "2–3 de 6")
        model.turnPage(1)
        model.turnPage(1)
        #expect(model.spread == 5..<6 && !model.canGoForward)
        model.turnPage(1)
        model.turnPage(-1)
        #expect(model.spread == 3..<5 && model.currentPage == 3)
        model.showsCoverAlone = false
        #expect(model.spread == 2..<4)
        // Se recuerda cómo se lee, pero no el sentido: depende de cada libro.
        let other = EditorModel(fonts: testFonts, settings: settings)
        #expect(other.showsTwoPages && !other.showsCoverAlone && !other.isRightToLeft)
        await model.open(try tempFile(makePDF(pages: 2), "otro.pdf"))
        #expect(!model.isRightToLeft)
        model.close()
        #expect(!model.isReading)
    }

    @Test func followsLinksAndComesBack() async throws {
        let model = try await opened(try ownSettings())
        await model.setReading(true)
        model.follow(.page(2))
        model.follow(.page(4))
        #expect(model.currentPage == 4 && model.returnPosition == 2)
        model.goBackFromLink()
        #expect(model.currentPage == 2 && model.returnPosition == 0)
        model.goToPage(0)
        #expect(model.returnPosition == nil)
        model.goToPage(2)
        // Los destinos siguen a su página aunque cambie de sitio o desaparezca.
        model.deletePage(at: 3)
        model.goToPage(2)
        model.follow(.page(3))
        #expect(model.currentPage == 2 && model.hint != nil)
        model.follow(.page(5))
        #expect(model.currentPage == 4 && model.pages[4] == 5)
        // Una dirección solo se abre si el usuario lo confirma.
        let url = try #require(URL(string: "https://example.com"))
        model.follow(.web(url))
        #expect(model.linkToOpen == url && model.currentPage == 4)
        // Leer no cambia el documento, y empezar a editar sale del modo lectura.
        #expect(model.isReading)
        await model.startPlacingText()
        #expect(!model.isReading && model.tool == .text)
    }
}
