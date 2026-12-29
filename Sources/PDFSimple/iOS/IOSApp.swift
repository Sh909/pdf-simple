#if os(iOS)
import SwiftUI
import UIKit

struct PDFSimpleApp: App {
    @ViewState private var model = {
        let model = EditorModel()
        model.rememberStyle(in: .standard)
        return model
    }()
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
                Button(L("Abrir…")) { model.chooseFile() }.keyboardShortcut("o")
                Button(L("Unir varios PDF…")) { model.chooseFilesAndMerge() }.keyboardShortcut("o", modifiers: [.command, .shift])
                PhotoPDFMenu(model: model)
            }
            CommandGroup(replacing: .saveItem) {
                Button(L("Guardar copia…")) { Task { await model.chooseFolderAndSave() } }.keyboardShortcut("s").disabled(model.document == nil || model.isSaving || model.isEditing)
                Button(L("Reducir o proteger la copia…")) { Task { await model.chooseCopyOptions() } }.keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.document == nil || model.isSaving || model.isEditing)
            }
            CommandGroup(replacing: .printItem) {
                Button(L("Imprimir…")) { Task { await model.printPages() } }.keyboardShortcut("p").disabled(!model.canPrint)
            }
            CommandGroup(replacing: .undoRedo) {
                // Mientras se escribe, deshacer actúa sobre el campo de texto.
                Button(L("Deshacer")) { if let field = typingField { field.undoManager?.undo() } else { model.undo() } }
                    .keyboardShortcut("z").disabled(!model.canUndo && !model.isEditingText)
                Button(L("Rehacer")) { if let field = typingField { field.undoManager?.redo() } else { model.redo() } }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo && !model.isEditingText)
                Divider()
                Button(L("Duplicar selección")) { Task { await model.duplicateSelection() } }.keyboardShortcut("d").disabled(!model.canDuplicateSelection)
                Button(L("Desagrupar")) { Task { await model.ungroupSelection() } }.keyboardShortcut("g", modifiers: [.command, .option]).disabled(!model.canUngroup)
                Divider()
                Button(L("Buscar…")) { Task { await model.startSearch() } }.keyboardShortcut("f").disabled(model.document == nil)
                Button(L("Resultado siguiente")) { model.search.step(1) }.keyboardShortcut("g").disabled(model.search.results.isEmpty)
                Button(L("Resultado anterior")) { model.search.step(-1) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(model.search.results.isEmpty)
            }
            CommandMenu(L("Anotar")) { AnnotationCommands(model: model, hasShortcuts: true) }
            CommandMenu(L("Página")) { PageCommands(model: model, position: model.currentPage, hasShortcuts: true, isCurrentPage: true) }
            CommandGroup(before: .toolbar) {
                Toggle(L("Leer"), isOn: Binding { model.isReading } set: { on in Task { await model.setReading(on) } }).keyboardShortcut("l", modifiers: [.command, .control])
                    .disabled(model.document == nil)
                ReadingOptions(model: model, hasShortcuts: true)
                Button(L("Acercar")) { model.zoomIn() }.keyboardShortcut("+").disabled(model.document == nil)
                Button(L("Alejar")) { model.zoomOut() }.keyboardShortcut("-").disabled(model.document == nil)
                Button(L("Ajustar a la pantalla")) { model.zoom = .fit }.keyboardShortcut("9").disabled(model.document == nil)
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
