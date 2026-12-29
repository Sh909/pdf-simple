#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PDFEngine
import PDFKit
import SwiftUI
import Testing
@testable import PDFSimple

private func words(_ pdf: PDFDocument) -> [String] {
    (0..<pdf.pageCount).map { pdf.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
}

/// Dos páginas con recursos heredados, un enlace y un marcador con destino por nombre, un campo «b»
/// (también existe en trickyPDF) y una capa oculta.
private func guestPDF() -> Data {
    rawPDF([
        "<</Type/Catalog/Pages 2 0 R/Outlines 8 0 R/Names<</Dests<</Names[(meta)[4 0 R/Fit]]>>>>/AcroForm<</Fields[10 0 R]>>/OCProperties<</OCGs[11 0 R 12 0 R]/D<</OFF[11 0 R]>>>>>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 200]/Resources 7 0 R>>",
        "<</Type/Page/Parent 2 0 R/Contents 5 0 R/StructParents 0/Annots[<</Type/Annot/Subtype/Link/Rect[0 0 9 9]/Border[0 0 0]/Dest(meta)>>10 0 R]>>",
        "<</Type/Page/Parent 2 0 R/Contents 6 0 R/Rotate 90>>",
        rawStream("BT /F 20 Tf 10 40 Td (invitada) Tj ET /OC /H BDC 0 0 1 rg 100 100 50 50 re f EMC /OC /V BDC 1 0 0 rg 200 100 50 50 re f EMC"),
        rawStream("BT /F 20 Tf 10 40 Td (segunda) Tj ET"),
        "<</Font<</F<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>>>/Properties<</H 11 0 R/V 12 0 R>>>>",
        "<</First 9 0 R/Last 9 0 R/Count 1>>",
        "<</Title(Invitado)/Parent 8 0 R/A<</S/GoTo/D(meta)>>>>",
        "<</Type/Annot/Subtype/Widget/FT/Tx/T(b)/V(valor-invitado)/Rect[0 0 50 20]/P 3 0 R>>",
        "<</Type/OCG/Name(Oculta)>>", "<</Type/OCG/Name(Visible)>>",
    ])
}

@Suite struct AppendTests {
    @Test func appendedPagesKeepTheirLooksLinksAndFields() async throws {
        let host = try await PDFEngine(data: trickyPDF()), guest = try await PDFEngine(data: guestPDF())
        let joined = try await host.appending(guest)
        for page in 0..<3 { #expect(try await same(host, page, joined, page)) }
        // Incluye la capa oculta: si se viera, el dibujo sería distinto.
        for page in 0..<2 { #expect(try await same(guest, page, joined, 3 + page), "añadida \(page)") }

        let pdf = try #require(PDFDocument(data: try await joined.export(pages: Array(0..<5))))
        #expect(words(pdf)[3].contains("invitada") && words(pdf)[4].contains("segunda"))
        let root = try #require(pdf.outlineRoot)
        #expect((0..<root.numberOfChildren).map { root.child(at: $0)?.label } == ["SECRETO-marcador", "Final", "Invitado"])
        #expect(root.child(at: 2)?.destination?.page === pdf.page(at: 4) || (root.child(at: 2)?.action as? PDFActionGoTo)?.destination.page === pdf.page(at: 4))
        let link = try #require(pdf.page(at: 3)?.annotations.first { $0.type == "Link" })
        #expect((link.destination ?? (link.action as? PDFActionGoTo)?.destination)?.page === pdf.page(at: 4))
        #expect((0..<5).map { pdf.page(at: $0)?.label } == ["i", "ii", "1", "1", "2"])
        // Dos campos «b» serían el mismo campo: el añadido cambia de nombre y conserva su valor.
        let fields = (0..<5).flatMap { pdf.page(at: $0)?.annotations.filter { $0.type == "Widget" } ?? [] }
        #expect(Set(fields.map(\.fieldName)).count == 3)
        #expect(Set(fields.map(\.widgetStringValue)) == ["SECRETO-campo", "visible-campo", "valor-invitado"])
    }

    @Test func removingEitherHalfLeavesNothingOfIt() async throws {
        let joined = try await PDFEngine(data: guestPDF()).appending(PDFEngine(data: trickyPDF()))
        #expect(!everything(in: try await joined.export(pages: [0, 1, 2, 4])).contains("SECRETO"))
        let other = everything(in: try await joined.export(pages: [2, 3, 4]))
        for gone in ["invitada", "segunda", "valor-invitado", "Invitado"] { #expect(!other.contains(gone), "\(gone)") }
    }

    @Test func passwordsOfBothFiles() async throws {
        let open = try await PDFEngine(data: makePDF(pages: 2)), closed = try await PDFEngine(data: makePDF(pages: 3, password: "clave"), password: "clave")
        let out = try await closed.appending(open).export(pages: Array(0..<5))
        await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: out) }
        #expect(try await open.appending(closed).pageSizes.count == 5)
        // Contraseña con ñ en los dos formatos.
        for source in [modernEncryptedPDF, legacyEncryptedPDF] {
            let other = try await PDFEngine(data: Data(base64Encoded: source)!, password: "contraseña")
            #expect(try await open.appending(other).pageSizes.count == 2 + other.pageSizes.count)
        }
    }

    @Test func canBeAppendedToItself() async throws {
        let one = try await PDFEngine(data: trickyPDF()), twice = try await one.appending(one)
        for page in 0..<3 { #expect(try await same(one, page, twice, page + 3)) }
    }
}

@MainActor @Suite struct MergeAndSplitModelTests {
    private func opened(_ data: Data, _ name: String = "libro.pdf") async throws -> EditorModel {
        let model = EditorModel(fonts: testFonts)
        await model.open(try tempFile(data, name))
        return model
    }
    private func newFolder() throws -> URL { try tempFile(Data(), "vacío").deletingLastPathComponent() }

    @Test func addsUndoesAndKeepsEditing() async throws {
        let model = try await opened(makePDF(pages: 3)), guest = try tempFile(guestPDF(), "otro.pdf"), original = try Data(contentsOf: guest)
        model.goToPage(1)
        #expect(await model.addPages(from: [guest], at: 1))
        #expect(model.pages == [0, 3, 4, 1, 2] && model.currentPage == 1 && model.selectedPages == [3])
        model.undo()
        #expect(model.pages == [0, 1, 2] && !model.hasUnsavedChanges)
        // Otro PDF ocupa los mismos números: su miniatura no puede ser la del anterior.
        _ = await model.document?.thumbnail(0, pixelWidth: 20)
        #expect(await model.addPages(from: [try tempFile(trickyPDF(), "tercero.pdf"), guest]))
        #expect(model.pages == Array(0..<8) && model.currentPage == 3 && model.document?.cachedThumbnail(3) == nil)
        model.goToPage(6)
        let found = try await model.document?.elements(6).items.first { if case .text = $0.kind { true } else { false } }
        model.select(try #require(found))
        await model.deleteSelection()
        #expect(model.errorMessage == nil)
        let folder = try newFolder()
        #expect(await model.saveCopy(in: folder))
        let saved = try #require(model.savedCopy), copy = try #require(PDFDocument(url: saved))
        #expect(copy.pageCount == 8 && !words(copy)[6].contains("invitada") && words(copy)[7].contains("segunda"))
        #expect(try Data(contentsOf: guest) == original)
    }

    @Test func mergesFilesInOrder() async throws {
        let model = EditorModel(fonts: testFonts)
        await model.merge([try tempFile(trickyPDF(), "a.pdf"), try tempFile(guestPDF(), "b.pdf")])
        #expect(model.pageCount == 5 && model.currentPage == 0 && model.document?.name == "a.pdf" && model.hasUnsavedChanges)
    }

    private func answer(_ model: EditorModel, _ password: String?) async throws {
        for _ in 0..<500 where model.passwordRequest == nil { try await Task.sleep(for: .milliseconds(10)) }
        let request = try #require(model.passwordRequest)
        if let password { await model.submitPassword(password, for: request) } else { model.cancelPassword(request) }
    }

    @Test func asksForThePasswordOfTheAddedFile() async throws {
        let model = try await opened(makePDF(pages: 2)), closed = try tempFile(makePDF(pages: 1, password: "clave"), "cerrado.pdf")
        let adding = Task { await model.addPages(from: [closed], at: 1) }
        try await answer(model, "mal")
        // Mientras se espera la contraseña, las páginas pueden moverse: cuenta la que iba delante.
        model.movePage(from: 0, to: 1)
        try await answer(model, "clave")
        let added = await adding.value
        #expect(added && model.pages == [1, 0, 2] && model.hint?.contains("contraseña") == true)
        let cancelled = Task { await model.addPages(from: [closed]) }
        try await answer(model, nil)
        let second = await cancelled.value
        #expect(!second && model.errorMessage == nil && model.pageCount == 3 && !model.isAddingFiles)
        // Abrir otro archivo mientras se pide la contraseña abandona la unión.
        let abandoned = Task { await model.addPages(from: [closed]) }
        for _ in 0..<500 where model.passwordRequest == nil { try await Task.sleep(for: .milliseconds(10)) }
        await model.open(try tempFile(makePDF(pages: 4), "nuevo.pdf"))
        let third = await abandoned.value
        #expect(!third && model.pageCount == 4 && !model.isAddingFiles)
    }

    @Test func badFilesChangeNothing() async throws {
        let model = try await opened(makePDF(pages: 2))
        #expect(await !model.addPages(from: [try tempFile(guestPDF(), "bien.pdf"), try tempFile(Data("no".utf8), "mal.pdf")]))
        #expect(model.errorMessage?.contains("mal.pdf") == true && model.pageCount == 2 && !model.hasUnsavedChanges)
    }

    @Test func restrictedFilesAreNotAdded() async throws {
        let restricted = try #require(PDFDocument(data: makePDF())?.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "autor",
            PDFDocumentWriteOption.accessPermissionsOption: PDFAccessPermissions.allowsHighQualityPrinting.rawValue,
        ]))
        let model = try await opened(makePDF(pages: 2))
        #expect(await !model.addPages(from: [try tempFile(restricted, "limitado.pdf")]))
        #expect(model.errorMessage?.contains("restringido") == true && model.pageCount == 2)
    }

    @Test func severalPagesAtOnce() async throws {
        let model = try await opened(makePDF(pages: 6))
        model.selectPages([1, 2])
        #expect(model.currentPage == 1 && model.selectedPages == [1, 2])
        model.selectPages([1, 2, 4]) // añadir a la selección no cambia la página que se ve
        #expect(model.currentPage == 1 && model.targets(at: 2) == [1, 2, 4] && model.targets(at: 0) == [0])
        #expect(!model.canMovePage(from: 1, by: 1)) // no están seguidas
        let before = try #require(model.document).pageSizes
        await model.rotatePage(at: 1, clockwise: true)
        let after = try #require(model.document).pageSizes
        for page in 0..<6 { #expect(after[page] == ([1, 2, 4].contains(page) ? CGSize(width: before[page].height, height: before[page].width) : before[page])) }
        #expect(model.selectedPages == [1, 2, 4] && model.currentPage == 1)
        model.movePages(from: [1, 2, 4], before: 6)
        #expect(model.pages == [0, 3, 5, 1, 2, 4] && model.selectedPages == [1, 2, 4] && model.currentPage == 3)
        model.movePage(from: 3, by: -1)
        #expect(model.pages == [0, 3, 1, 2, 4, 5] && model.currentPage == 2)
        model.deletePage(at: 2)
        #expect(model.pages == [0, 3, 5] && model.selectedPages == [5])
        model.selectPages([0, 3, 5])
        #expect(!model.canDeletePage) // tiene que quedar una
        model.undo()
        #expect(model.pageCount == 6 && model.selectedPages.count == 1)
    }

    @Test func extractsWithoutTouchingTheDocument() async throws {
        let model = try await opened(trickyPDF(), "tesis.pdf"), folder = try newFolder()
        model.movePage(from: 2, to: 0)
        model.selectPages([2, 0])
        #expect(await model.extractPages(at: 0, in: folder))
        let first = try #require(model.savedCopy)
        #expect(first.lastPathComponent == "tesis - páginas 1-2.pdf" && model.hasUnsavedChanges && model.pageCount == 3)
        #expect(try PDFDocument(url: first).map(words)?.map { String($0.prefix(7)) } == ["tercera", "primera"])
        #expect(!everything(in: try Data(contentsOf: first)).contains("SECRETO"))
        #expect(await model.extractPages(at: 0, in: folder))
        #expect(model.savedCopy?.lastPathComponent == "tesis - páginas 1-2 2.pdf")
        #expect(EditorModel.describe([2]) == "página 3" && EditorModel.describe([0, 2, 3, 4]) == "páginas 1, 3-5")
        #expect(EditorModel.describe([0, 2, 4, 6, 8]) == "5 páginas")
    }

    @Test func splitsInOrder() async throws {
        let model = try await opened(makePDF(pages: 11)), folder = try newFolder()
        model.movePage(from: 10, to: 0)
        #expect(await model.split(every: 1, in: folder))
        let target = try #require(model.savedCopy)
        let names = try FileManager.default.contentsOfDirectory(atPath: target.path).sorted()
        #expect(target.lastPathComponent == "libro - dividido" && names.count == 11 && names.first == "libro - parte 01.pdf")
        let whole = try #require(model.document).engine
        for (index, name) in names.enumerated() {
            let part = try await PDFEngine(data: Data(contentsOf: target.appendingPathComponent(name)))
            let equal = try await same(part, 0, whole, model.pages[index])
            #expect(part.pageSizes.count == 1 && equal)
        }
        #expect(await model.split(every: 4, in: folder))
        #expect(model.savedCopy?.lastPathComponent == "libro - dividido 2" && model.splitProgress == nil)
        let sizes = try FileManager.default.contentsOfDirectory(at: try #require(model.savedCopy), includingPropertiesForKeys: nil)
            .sorted { $0.path < $1.path }.map { PDFDocument(url: $0)?.pageCount }
        #expect(sizes == [4, 4, 3])
        for bad in [0, 11] { #expect(await !model.split(every: bad, in: folder)) }
    }

    @Test func cancelledSplitLeavesNothing() async throws {
        let model = try await opened(makePDF(pages: 200)), folder = try newFolder()
        let start = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let splitting = Task { await model.split(every: 1, in: folder) }
        for _ in 0..<2000 where (model.splitProgress?.done ?? 0) < 2 { try await Task.sleep(for: .milliseconds(1)) }
        #expect((model.splitProgress?.done ?? 0) >= 2)
        model.cancelSplit()
        let finished = await splitting.value
        #expect(!finished && model.errorMessage == nil && model.splitProgress == nil && !model.isSaving)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == start)
    }
}

/// Con PDF reales: une cada libro con el más pequeño, en los dos órdenes, y extrae un tramo.
@Suite struct MergeSampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let clock = ContinuousClock(), book = try await PDFEngine(data: try Data(contentsOf: file))
        let small = try #require(sampleFiles.min { ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) })
        let other = try await PDFEngine(data: try Data(contentsOf: small))
        var bad: [String] = [], slowest = Duration.zero
        for (a, b) in [(book, other), (other, book)] {
            var joined = a
            slowest = max(slowest, try await clock.measure { joined = try await a.appending(b) })
            let first = a.pageSizes.count
            for page in stride(from: 0, to: first, by: max(1, first / 8)) where try await !same(a, page, joined, page) { bad.append("a\(page)") }
            for page in stride(from: 0, to: b.pageSizes.count, by: max(1, b.pageSizes.count / 8)) where try await !same(b, page, joined, first + page) { bad.append("b\(page)") }
        }
        let count = book.pageSizes.count, pages = Array(count / 2..<min(count, count / 2 + 5))
        var out = Data()
        let time = try await clock.measure { out = try await book.export(pages: pages) }
        let part = try await PDFEngine(data: out)
        for (index, page) in pages.enumerated() where try await !same(book, page, part, index) { bad.append("x\(page)") }
        print("MUESTRA \(file.lastPathComponent): unir ≤ \(slowest), extraer \(pages.count) págs en \(time) (\(out.count / 1000) KB), mal \(bad)")
        #expect(bad.isEmpty)
    }
}
