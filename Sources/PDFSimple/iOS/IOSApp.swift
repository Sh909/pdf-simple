#if os(iOS)
import SwiftUI
import UIKit

@main struct PDFSimpleApp: App {
    @ViewState private var model = EditorModel()
    /// Recupera lo que quedó sin guardar antes de atender a otro archivo.
    @ViewState private var recovery: Task<Void, Never>?
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MainView(model: model)
                .task { await recover() }
                .onOpenURL { url in
                    Task {
                        await recover()
                        await model.confirmAndOpen(url)
                        // iOS a veces entrega una copia en la carpeta de la app en lugar del archivo: ya está leída.
                        if url.deletingLastPathComponent().standardizedFileURL == URL.documentsDirectory.appendingPathComponent("Inbox").standardizedFileURL {
                            try? FileManager.default.removeItem(at: url)
                        }
                    }
                }
        }
        .onChange(of: phase) { _, new in if new == .background { keepChanges() } }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Abrir…") { model.chooseFile() }.keyboardShortcut("o")
                Button("Unir varios PDF…") { model.chooseFilesAndMerge() }.keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                Button("Guardar copia…") { Task { await model.chooseFolderAndSave() } }.keyboardShortcut("s").disabled(model.document == nil || model.isSaving || model.isEditing)
                Button("Reducir o proteger la copia…") { Task { await model.chooseCopyOptions() } }.keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.document == nil || model.isSaving || model.isEditing)
            }
            CommandGroup(replacing: .undoRedo) {
                // Mientras se escribe, deshacer actúa sobre el campo de texto.
                Button("Deshacer") { if let field = typingField { field.undoManager?.undo() } else { model.undo() } }
                    .keyboardShortcut("z").disabled(!model.canUndo && !model.isEditingText)
                Button("Rehacer") { if let field = typingField { field.undoManager?.redo() } else { model.redo() } }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo && !model.isEditingText)
                Divider()
                Button("Buscar…") { Task { await model.startSearch() } }.keyboardShortcut("f").disabled(model.document == nil)
                Button("Resultado siguiente") { model.search.step(1) }.keyboardShortcut("g").disabled(model.search.results.isEmpty)
                Button("Resultado anterior") { model.search.step(-1) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(model.search.results.isEmpty)
            }
            CommandMenu("Anotar") { AnnotationCommands(model: model, hasShortcuts: true) }
            CommandMenu("Página") { PageCommands(model: model, position: model.currentPage, hasShortcuts: true, isCurrentPage: true) }
            CommandGroup(before: .toolbar) {
                Button("Acercar") { model.zoomIn() }.keyboardShortcut("+").disabled(model.document == nil)
                Button("Alejar") { model.zoomOut() }.keyboardShortcut("-").disabled(model.document == nil)
                Button("Ajustar a la pantalla") { model.zoom = .fit }.keyboardShortcut("9").disabled(model.document == nil)
            }
        }
    }

    private var typingField: UIResponder? { model.isEditingText ? model.textEditor as? UIResponder : nil }

    private func recover() async {
        if recovery == nil { recovery = Task { await model.recover(from: .standard) } }
        await recovery?.value
    }

    /// El sistema puede cerrar la app en segundo plano sin avisar.
    private func keepChanges() {
        let app = UIApplication.shared
        var id = UIBackgroundTaskIdentifier.invalid
        func finish() {
            app.endBackgroundTask(id)
            id = .invalid
        }
        id = app.beginBackgroundTask { MainActor.assumeIsolated { finish() } }
        Task {
            await model.keepRecovery(in: .standard)
            finish()
        }
    }
}
#endif
