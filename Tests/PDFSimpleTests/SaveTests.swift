import CoreGraphics
import Foundation
import PDFEngine
import PDFKit
import Testing
@testable import PDFSimple

/// Tres páginas cuyo contenido aparece también en marcadores, enlaces, formulario, etiquetas y recursos compartidos.
/// Cada secreto pertenece solo a la página 2.
func trickyPDF() -> Data {
    let objects = [
        "<</Type/Catalog/Pages 2 0 R/Outlines 10 0 R/AcroForm<</Fields[13 0 R 14 0 R]>>/StructTreeRoot 15 0 R/PageLabels<</Nums[0<</S/r>>2<</S/D>>]>>/OpenAction[4 0 R/Fit]>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R 5 0 R]/Count 3/MediaBox[0 0 200 100]/Resources 9 0 R>>",
        "<</Type/Page/Parent 2 0 R/Contents 6 0 R/Annots[<</Type/Annot/Subtype/Link/Rect[0 0 9 9]/Dest[4 0 R/Fit]>>14 0 R]>>",
        "<</Type/Page/Parent 2 0 R/Contents 7 0 R/Annots[13 0 R]>>",
        "<</Type/Page/Parent 2 0 R/Contents 8 0 R>>",
        stream("BT /F 20 Tf 10 40 Td (primera) Tj ET"),
        stream("BT /F 20 Tf 10 40 Td (SECRETO-texto) Tj ET /X Do"),
        stream("BT /F 20 Tf 10 40 Td (tercera) Tj ET"),
        "<</Font<</F<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>>>/XObject<</X 18 0 R>>>>",
        "<</First 11 0 R/Last 12 0 R/Count 2>>",
        "<</Title(SECRETO-marcador)/Parent 10 0 R/Next 12 0 R/Dest[4 0 R/Fit]>>",
        "<</Title(Final)/Parent 10 0 R/Prev 11 0 R/Dest[5 0 R/Fit]>>",
        "<</Type/Annot/Subtype/Widget/FT/Tx/T(a)/V(SECRETO-campo)/Rect[0 0 50 20]/P 4 0 R>>",
        "<</Type/Annot/Subtype/Widget/FT/Tx/T(b)/V(visible-campo)/Rect[0 0 50 20]/P 3 0 R>>",
        "<</Type/StructTreeRoot/K[16 0 R 17 0 R]>>",
        "<</S/Figure/P 15 0 R/Pg 4 0 R/Alt(SECRETO-alternativo)/K 0>>",
        "<</S/Figure/P 15 0 R/Pg 5 0 R/Alt(visible-alternativo)/K 0>>",
        stream("SECRETO-imagen!!", "/Type/XObject/Subtype/Image/Width 4/Height 4/BitsPerComponent 8/ColorSpace/DeviceGray"),
    ]
    let body = objects.enumerated().map { "\($0 + 1) 0 obj \($1) endobj" }.joined(separator: "\n")
    return Data("%PDF-1.7\n\(body)\ntrailer <</Root 1 0 R/Size \(objects.count + 1)>>\n".utf8)
}
private func stream(_ body: String, _ extra: String = "") -> String {
    "<</Length \(body.utf8.count)\(extra)>>stream\n\(body)\nendstream"
}

/// Todo lo legible del archivo, con los flujos descomprimidos.
func everything(in data: Data) -> String {
    var out = data, position = data.startIndex
    while let start = data.range(of: Data("stream\n".utf8), in: position..<data.endIndex),
          let end = data.range(of: Data("endstream".utf8), in: start.upperBound..<data.endIndex) {
        // NSData espera el flujo sin los 2 bytes de cabecera de zlib.
        let raw = data[start.upperBound..<end.lowerBound].dropFirst(2)
        if let plain = try? (Data(raw) as NSData).decompressed(using: .zlib) { out.append(plain as Data) }
        position = end.upperBound
    }
    return String(decoding: out, as: UTF8.self)
}

@Suite struct ExportTests {
    @Test func deletedPageLeavesNothingBehind() async throws {
        let source = trickyPDF()
        #expect(everything(in: source).components(separatedBy: "SECRETO").count == 6)
        let out = try await PDFEngine(data: source).export(pages: [0, 2])
        let text = everything(in: out)
        #expect(!text.contains("SECRETO"), "\(text.components(separatedBy: "\n").filter { $0.contains("SECRETO") })")
        for kept in ["primera", "tercera", "visible-campo", "visible-alternativo", "Final"] { #expect(text.contains(kept), "\(kept)") }
        let pdf = try #require(PDFDocument(data: out))
        #expect(pdf.pageCount == 2 && pdf.outlineRoot?.numberOfChildren == 1)
        #expect(pdf.outlineRoot?.child(at: 0)?.destination?.page === pdf.page(at: 1))
        // Las etiquetas acompañan a su página: era «i, ii, 1».
        #expect((0..<2).map { pdf.page(at: $0)?.label } == ["i", "1"])
    }

    @Test func noChangesGivesIdenticalFile() async throws {
        #expect(try await PDFEngine(data: trickyPDF()).export(pages: [0, 1, 2]) == trickyPDF())
    }

    @Test func protectionIsKept() async throws {
        let sources = [("clave", makePDF(pages: 3, password: "clave")),
                       ("contraseña", Data(base64Encoded: modernEncryptedPDF)!), ("contraseña", Data(base64Encoded: legacyEncryptedPDF)!)]
        for (password, source) in sources {
            await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: source) }
            let out = try await PDFEngine(data: source, password: password).export(pages: [1])
            await #expect(throws: PDFError.passwordRequired) { try await PDFEngine(data: out) }
            #expect(try await PDFEngine(data: out, password: password).pageSizes.count == 1)
        }
    }

    @Test func rejectsInvalidPages() async throws {
        let engine = try await PDFEngine(data: makePDF())
        await #expect(throws: PDFError.self) { try await engine.export(pages: []) }
        await #expect(throws: PDFError.self) { try await engine.export(pages: [3]) }
    }
}

@Suite struct CopyWriterTests {
    @Test func names() {
        #expect(CopyWriter.fileName(for: "Libro.PDF", attempt: 1) == "Libro - editado.pdf")
        #expect(CopyWriter.fileName(for: "Libro.pdf", attempt: 2) == "Libro - editado 2.pdf")
        #expect(CopyWriter.fileName(for: "Libro - editado 2.pdf", attempt: 3) == "Libro - editado 3.pdf")
    }

    @Test func neverOverwrites() throws {
        let folder = try tempFile(Data("existente".utf8), "a - editado.pdf").deletingLastPathComponent()
        #expect(try CopyWriter.write(Data("x".utf8), copyOf: "a.pdf", in: folder).lastPathComponent == "a - editado 2.pdf")
        #expect(try CopyWriter.write(Data("y".utf8), copyOf: "a.pdf", in: folder).lastPathComponent == "a - editado 3.pdf")
        #expect(try Data(contentsOf: folder.appendingPathComponent("a - editado.pdf")) == Data("existente".utf8))
    }
}

@MainActor @Suite struct EditingTests {
    private func opened(_ pages: Int) async throws -> (EditorModel, URL) {
        let model = EditorModel(), url = try tempFile(makePDF(pages: pages), "libro.pdf")
        await model.open(url)
        return (model, url)
    }

    @Test func deleteUndoRedo() async throws {
        let (model, _) = try await opened(4)
        #expect(!model.hasUnsavedChanges && !model.canUndo)
        model.goToPage(1)
        model.deleteCurrentPage()
        #expect(model.pages == [0, 2, 3] && model.currentPage == 1 && model.hasUnsavedChanges)
        model.goToPage(2)
        model.deleteCurrentPage()
        #expect(model.pages == [0, 2] && model.currentPage == 1)
        model.undo()
        #expect(model.pages == [0, 2, 3] && model.currentPage == 2)
        model.undo()
        #expect(model.pages == [0, 1, 2, 3] && model.currentPage == 1 && !model.hasUnsavedChanges && !model.canUndo)
        model.redo()
        #expect(model.pages == [0, 2, 3])
        model.deleteCurrentPage()
        #expect(!model.canRedo)
    }

    @Test func lastPageStays() async throws {
        let (model, _) = try await opened(2)
        model.deleteCurrentPage()
        #expect(!model.canDeletePage)
        model.deleteCurrentPage()
        #expect(model.pages == [1])
    }

    @Test func savesCopyAndLeavesOriginalUntouched() async throws {
        let (model, url) = try await opened(3)
        let original = try Data(contentsOf: url), folder = url.deletingLastPathComponent()
        model.deleteCurrentPage()
        #expect(await model.saveCopy(in: folder))
        let copy = try #require(model.savedCopy)
        #expect(copy.lastPathComponent == "libro - editado.pdf" && !model.hasUnsavedChanges)
        #expect(PDFDocument(url: copy)?.pageCount == 2)
        model.undo()
        #expect(model.hasUnsavedChanges)
        #expect(await model.saveCopy(in: folder))
        #expect(model.savedCopy?.lastPathComponent == "libro - editado 2.pdf")
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func failedSaveKeepsChanges() async throws {
        let (model, _) = try await opened(2)
        model.deleteCurrentPage()
        #expect(await model.saveCopy(in: URL(fileURLWithPath: "/System")) == false)
        #expect(model.hasUnsavedChanges && model.savedCopy == nil && !model.isSaving)
        #expect(model.errorMessage?.hasPrefix("No tienes permiso") == true, "\(model.errorMessage ?? "")")
    }
}

let sampleFiles: [URL] = ProcessInfo.processInfo.environment["PDF_SAMPLES"].map { dir in
    ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "pdf" }.sorted { $0.path < $1.path }
} ?? []

/// Con PDF reales: PDF_SAMPLES=/carpeta scripts/test-parallel.sh. Solo lee la carpeta.
@Suite struct SampleTests {
    @Test(arguments: sampleFiles) func sample(file: URL) async throws {
        let data = try Data(contentsOf: file), clock = ContinuousClock()
        var engine: PDFEngine!
        let open = try await clock.measure { engine = try await PDFEngine(data: data) }
        let count = engine.pageSizes.count
        // Una página suelta y, aparte, la mitad del libro.
        for (what, keep) in [("una", Array(0..<count).filter { $0 != count / 2 }), ("mitad", Array(0..<count).filter { $0 % 2 == 0 })] {
            var out = Data()
            let time = try await clock.measure { out = try await engine.export(pages: keep) }
            let copy = try await PDFEngine(data: out)
            var different: [Int] = []
            for position in stride(from: 0, to: keep.count, by: max(1, keep.count / 30)) {
                let a = try await engine.render(page: keep[position], scale: 1).image.dataProvider?.data as Data?
                let b = try await copy.render(page: position, scale: 1).image.dataProvider?.data as Data?
                if a == nil || a != b { different.append(position) }
            }
            print("MUESTRA \(file.lastPathComponent) (\(count) págs, abrir \(open)): borrar \(what) → \(keep.count) págs en \(time), \(data.count / 1024) → \(out.count / 1024) KB, páginas distintas \(different)")
            #expect(different.isEmpty)
        }
    }
}

/// Tres páginas vacías cifradas con «contraseña»: AES-256 (UTF-8) y AES-128 (Latin-1).
let modernEncryptedPDF = "JVBERi0xLjcKJb/3ov4KMSAwIG9iago8PCAvRXh0ZW5zaW9ucyA8PCAvQURCRSA8PCAvQmFzZVZlcnNpb24gLzEuNyAvRXh0ZW5zaW9uTGV2ZWwgOCA+PiA+PiAvUGFnZXMgMiAwIFIgL1R5cGUgL0NhdGFsb2cgPj4KZW5kb2JqCjIgMCBvYmoKPDwgL0NvdW50IDMgL0tpZHMgWyAzIDAgUiA0IDAgUiA1IDAgUiBdIC9NZWRpYUJveCBbIDAgMCAyMDAgMTAwIF0gL1R5cGUgL1BhZ2VzID4+CmVuZG9iagozIDAgb2JqCjw8IC9QYXJlbnQgMiAwIFIgL1Jlc291cmNlcyA8PCA+PiAvVHlwZSAvUGFnZSA+PgplbmRvYmoKNCAwIG9iago8PCAvUGFyZW50IDIgMCBSIC9SZXNvdXJjZXMgPDwgPj4gL1R5cGUgL1BhZ2UgPj4KZW5kb2JqCjUgMCBvYmoKPDwgL1BhcmVudCAyIDAgUiAvUmVzb3VyY2VzIDw8ID4+IC9UeXBlIC9QYWdlID4+CmVuZG9iago2IDAgb2JqCjw8IC9DRiA8PCAvU3RkQ0YgPDwgL0F1dGhFdmVudCAvRG9jT3BlbiAvQ0ZNIC9BRVNWMyAvTGVuZ3RoIDMyID4+ID4+IC9GaWx0ZXIgL1N0YW5kYXJkIC9MZW5ndGggMjU2IC9PIDxiYzljYjRkY2QxYzA1NDgxYWEwOTQ2NGQ0YjgxYjk5YzBjODZiNjY5NGMzZjFiM2RiNzM1OWU2OWI3MGU0ZTQ5MzU3YzNjNjcyMTMwMDQ1Nzg5NzNkYzlkYjc2NmI2NDA+IC9PRSA8ZWI2MmQ3NmE4YzA0N2M2ZmI5OTI4YjI3Zjk4MWFmYWUyZWY4NmJkOGM2ZTc0MjQ5NThmOWJjNmFlMTEyNzJiMD4gL1AgLTQgL1Blcm1zIDxkYTMyN2EzYjNhNGQ5ZDcyY2Y0NTIwMTIwNTIxZjRjMj4gL1IgNiAvU3RtRiAvU3RkQ0YgL1N0ckYgL1N0ZENGIC9VIDw4YWUzZTFjOTVkZWRkM2NmODk3YWI5MTNiMjY5ZjNlNzg4ODE1MjQ1OThmYmM4ZDVjMjc5ZTg4MDM5MzVmYzU5Y2E0ZTEwMGNkNWExNDFhNGVlNWJkNGE5MGMyMzVmYjc+IC9VRSA8ZGUyODFjODM3OGVkMzJiOTRiNTRhY2RkOTUwZDU5ZGRjNDNiZGEzZGIyMmFkNWIxZGRmNzM3ZmY1Zjk5MzQ1Mj4gL1YgNSA+PgplbmRvYmoKeHJlZgowIDcKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAxMzAgMDAwMDAgbiAKMDAwMDAwMDIyNyAwMDAwMCBuIAowMDAwMDAwMjkxIDAwMDAwIG4gCjAwMDAwMDAzNTUgMDAwMDAgbiAKMDAwMDAwMDQxOSAwMDAwMCBuIAp0cmFpbGVyIDw8IC9Sb290IDEgMCBSIC9TaXplIDcgL0lEIFs8YjNlMWUxNzJlMzU2MGM2YzI3YTc0ZTQ5MmZlMWI0NGE+PGIzZTFlMTcyZTM1NjBjNmMyN2E3NGU0OTJmZTFiNDRhPl0gL0VuY3J5cHQgNiAwIFIgPj4Kc3RhcnR4cmVmCjk2NgolJUVPRgo="
let legacyEncryptedPDF = "JVBERi0xLjYKJb/3ov4KMSAwIG9iago8PCAvUGFnZXMgMiAwIFIgL1R5cGUgL0NhdGFsb2cgPj4KZW5kb2JqCjIgMCBvYmoKPDwgL0NvdW50IDMgL0tpZHMgWyAzIDAgUiA0IDAgUiA1IDAgUiBdIC9NZWRpYUJveCBbIDAgMCAyMDAgMTAwIF0gL1R5cGUgL1BhZ2VzID4+CmVuZG9iagozIDAgb2JqCjw8IC9QYXJlbnQgMiAwIFIgL1Jlc291cmNlcyA8PCA+PiAvVHlwZSAvUGFnZSA+PgplbmRvYmoKNCAwIG9iago8PCAvUGFyZW50IDIgMCBSIC9SZXNvdXJjZXMgPDwgPj4gL1R5cGUgL1BhZ2UgPj4KZW5kb2JqCjUgMCBvYmoKPDwgL1BhcmVudCAyIDAgUiAvUmVzb3VyY2VzIDw8ID4+IC9UeXBlIC9QYWdlID4+CmVuZG9iago2IDAgb2JqCjw8IC9DRiA8PCAvU3RkQ0YgPDwgL0F1dGhFdmVudCAvRG9jT3BlbiAvQ0ZNIC9BRVNWMiAvTGVuZ3RoIDE2ID4+ID4+IC9GaWx0ZXIgL1N0YW5kYXJkIC9MZW5ndGggMTI4IC9PIDxkMTk1N2EzNjIxYWFhNzA5N2NlZjJlOGFmYTdhMzVlYTI1Y2E3OTZkZjljZGMyN2U0YmYyOTQ5ODA4Nzc0Mjk3PiAvT0UgPD4gL1AgLTQgL1IgNCAvU3RtRiAvU3RkQ0YgL1N0ckYgL1N0ZENGIC9VIDw2ZjJlMzE4Y2IxYjdlYTZmMmVjYzI3OWI0Y2RiMzQxNDAwMjE0NDY5OTBiOWU0MTE0MDcxYTRkOTEwNDk4NGMxPiAvVUUgPD4gL1YgNCA+PgplbmRvYmoKeHJlZgowIDcKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAwNjQgMDAwMDAgbiAKMDAwMDAwMDE2MSAwMDAwMCBuIAowMDAwMDAwMjI1IDAwMDAwIG4gCjAwMDAwMDAyODkgMDAwMDAgbiAKMDAwMDAwMDM1MyAwMDAwMCBuIAp0cmFpbGVyIDw8IC9Sb290IDEgMCBSIC9TaXplIDcgL0lEIFs8NWI3OTk5Y2UzMTc2MWE0MTk3YjQxNDRjNGIxNTg4MTE+PDViNzk5OWNlMzE3NjFhNDE5N2I0MTQ0YzRiMTU4ODExPl0gL0VuY3J5cHQgNiAwIFIgPj4Kc3RhcnR4cmVmCjY2NgolJUVPRgo="
