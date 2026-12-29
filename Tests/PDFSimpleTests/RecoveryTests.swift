import Foundation
import PDFKit
import Testing
@testable import PDFEngine
@testable import PDFSimple

/// Los cambios sin guardar se recuperan si el sistema cierra la app (iPhone y iPad) o se cierra de golpe (Mac).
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

    // MARK: En el Mac, mientras se trabaja

    private func wait(_ ready: () -> Bool) async throws -> Bool {
        for _ in 0..<3000 where !ready() { try await Task.sleep(for: .milliseconds(10)) }
        return ready()
    }

    @Test func changesAreKeptWhileWorking() async throws {
        let (model, store, folder) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        model.recoveryDelay = .milliseconds(30)
        await model.startRecovery(in: store)
        model.deletePage(at: 0)
        #expect(try await wait { store.load() != nil })
        // La app sigue abierta: otra copia de ella no toca sus cambios.
        #expect(RecoveryKeeper(store: store) == nil)
        let other = EditorModel()
        await other.startRecovery(in: store)
        #expect(other.document == nil && store.load() != nil)
        // Deshacer todo no deja nada pendiente; rehacer, sí.
        model.undo()
        #expect(try await wait { store.load() == nil })
        model.redo()
        #expect(try await wait { store.load() != nil })
        // Lo que haya en la carpeta es solo de este usuario, y propone guardar donde estaba el original.
        let mode = try FileManager.default.attributesOfItem(atPath: store.folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700 && store.load()?.url.standardizedFileURL == folder.appendingPathComponent("informe.pdf").standardizedFileURL)
        let saved = try tempFile(Data(), "x").deletingLastPathComponent()
        #expect(await model.saveCopy(in: saved))
        #expect(try await wait { store.load() == nil })
    }

    /// Editar sin parar no retrasa la copia: la espera no vuelve a empezar con cada cambio.
    @Test func keepsChangesDuringConstantEditing() async throws {
        let (model, store, folder) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        model.recoveryDelay = .milliseconds(400)
        await model.startRecovery(in: store)
        var kept = false
        for _ in 0..<200 where !kept {
            await model.rotatePage(at: 0, clockwise: true)
            try await Task.sleep(for: .milliseconds(20))
            kept = store.load() != nil
        }
        #expect(kept)
    }

    /// Cierre de golpe: se suelta la carpeta sin borrar nada, y al volver todo sigue pendiente de guardar.
    @Test func reopensAfterACrash() async throws {
        let (_, store, folder) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            let model = EditorModel()
            model.recoveryDelay = .milliseconds(30)
            await model.startRecovery(in: store)
            let photo = EditorModel.Photo { picture(.jpeg) }
            await model.createPDF(from: .init(photos: [photo, photo], folder: folder), paper: .a4)
            #expect(try await wait { store.load() != nil })
        }
        var next: EditorModel? = EditorModel()
        next?.recoveryDelay = .milliseconds(30)
        #expect(await next?.startRecovery(in: store) == nil)
        #expect(next?.pageCount == 2 && next?.hasUnsavedChanges == true && next?.document?.isNew == true && next?.openNotice?.title == "Cambios recuperados")
        #expect(next?.document?.url.standardizedFileURL == folder.appendingPathComponent("Fotos.pdf").standardizedFileURL)
        // Descartarlos y salir los borra.
        next?.close()
        next?.endRecovery()
        next = nil
        #expect(store.load() == nil)
    }

    /// Lo que cierra la app una y otra vez, o no se puede leer, se aparta en vez de impedir que se use.
    @Test(arguments: [true, false]) func setsAsideWhatCannotBeOpened(isDamaged: Bool) async throws {
        let (_, store, folder) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = isDamaged ? Data("roto".utf8) : makePDF()
        try store.save(data, name: "malo.pdf")
        if !isDamaged {
            for _ in 0..<RecoveryKeeper.maxAttempts {
                let keeper = try #require(RecoveryKeeper(store: store))
                guard case .changes = keeper.find() else { Issue.record("no los ofrece"); return }
            }
        }
        let model = EditorModel(), aside = try #require(await model.startRecovery(in: store))
        #expect(try Data(contentsOf: aside) == data && aside.lastPathComponent == "malo.pdf")
        #expect(model.document == nil && model.errorMessage?.contains("malo.pdf") == true && store.load() == nil)
    }

    /// Un PDF protegido sigue protegido en la carpeta, y si no se escribe la contraseña no se pierde.
    @Test func protectedChangesWaitForTheirPassword() async throws {
        let (_, store, folder) = try await setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(makePDF(pages: 2, password: "clave"), name: "cerrado.pdf")
        let model = EditorModel()
        model.recoveryDelay = .milliseconds(10)
        #expect(await model.startRecovery(in: store) == nil)
        let request = try #require(model.passwordRequest)
        try await Task.sleep(for: .milliseconds(60))
        #expect(store.load() != nil)
        model.cancelPassword(request)
        model.endRecovery()
        #expect(store.load() != nil)
        let next = EditorModel()
        await next.startRecovery(in: store)
        await next.submitPassword("clave", for: try #require(next.passwordRequest))
        #expect(next.pageCount == 2 && next.hasUnsavedChanges)
    }

    @Test func anInterruptedSwapIsNotLost() throws {
        let store = RecoveryStore(folder: try tempFile(Data(), "x").deletingLastPathComponent().appendingPathComponent("Recuperación"))
        try store.save(Data("a".utf8), name: "a.pdf")
        try FileManager.default.moveItem(at: store.folder, to: store.folder.appendingPathExtension("nueva"))
        #expect(store.load()?.data == Data("a".utf8))
        store.clear()
        #expect(store.load() == nil)
    }
}
