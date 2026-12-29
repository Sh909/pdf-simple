import Foundation
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// En iPhone y iPad el sistema puede cerrar la app: los cambios sin guardar se recuperan al volver.
@MainActor struct RecoveryTests {
    private func setUp() async throws -> (EditorModel, RecoveryStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pdf = rawPDF(["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 300]>>",
                          "<</Type/Page/Parent 2 0 R>>", "<</Type/Page/Parent 2 0 R/Rotate 90>>"])
        let file = folder.appendingPathComponent("informe.pdf")
        try pdf.write(to: file)
        let model = EditorModel()
        await model.open(file)
        #expect(model.pageCount == 2)
        return (model, RecoveryStore(folder: folder.appendingPathComponent("Recuperación")), folder)
    }

    @Test func unsavedChangesSurviveClosing() async throws {
        let (model, store, folder) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Sin cambios no hay nada que guardar.
        await model.keepRecovery(in: store)
        #expect(store.load() == nil)
        model.deletePage(at: 0)
        await model.keepRecovery(in: store)
        #expect(model.hasUnsavedChanges)

        let next = EditorModel()
        await next.recover(from: store)
        #expect(next.pageCount == 1 && next.document?.name == "informe.pdf" && next.hasUnsavedChanges)
        #expect(next.openNotice?.title == "Cambios recuperados")
        let saved = await next.saveCopy(in: folder)
        #expect(saved)
        let copy = try #require(PDFDocument(url: folder.appendingPathComponent("informe - editado.pdf")))
        #expect(copy.pageCount == 1 && copy.page(at: 0)?.rotation == 90)
        // Una vez guardado, no se vuelve a ofrecer.
        await next.keepRecovery(in: store)
        #expect(store.load() == nil)
    }

    @Test func laterDocumentsAreNotMarkedAsRecovered() async throws {
        let (model, store, folder) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        model.deletePage(at: 1)
        await model.keepRecovery(in: store)
        let next = EditorModel()
        await next.recover(from: store)
        await next.open(folder.appendingPathComponent("informe.pdf"))
        #expect(!next.hasUnsavedChanges && next.openNotice == nil && next.pageCount == 2)
    }

    @Test func sharingDoesNotCountAsSaving() async throws {
        let (model, _, folder) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        model.deletePage(at: 0)
        let url = try #require(await model.copyToShare(in: folder))
        #expect(url.lastPathComponent == "informe - editado.pdf" && PDFDocument(url: url)?.pageCount == 1)
        #expect(model.hasUnsavedChanges && model.savedCopy == nil)
    }
}
