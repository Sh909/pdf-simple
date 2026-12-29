#if os(macOS)
import SwiftUI

struct PDFSimpleApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var model: EditorModel { delegate.model }

    var body: some Scene {
        Window("PDF Simple", id: "main") {
            MainView(model: model).frame(minWidth: 700, minHeight: 480)
                .task {
                    // Se enseña para que se pueda abrir con otro programa.
                    if let file = await model.startRecovery(in: .standard) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
        }
        .defaultSize(width: 1000, height: 720)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L("Acerca de PDF Simple")) { delegate.about.show() }
                LanguageMenu()
            }
            // No hay libro de ayuda: el comando estándar solo mostraría un error.
            CommandGroup(replacing: .help) {}
            CommandGroup(replacing: .newItem) {
                Button(L("Abrir…")) { model.chooseFile() }.keyboardShortcut("o")
                Button(L("Unir varios PDF…")) { model.chooseFilesAndMerge() }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button(L("Crear PDF con fotos…")) { model.choosePhotosAndCreate() }.keyboardShortcut("n")
            }
            CommandGroup(replacing: .saveItem) {
                Button(L("Cerrar")) { closeKeyWindow() }.keyboardShortcut("w")
                Button(L("Guardar copia…")) { Task { await model.chooseFolderAndSave() } }.keyboardShortcut("s")
                    .disabled(model.document == nil || model.isSaving || model.isEditing)
                Button(L("Reducir o proteger la copia…")) { Task { await model.chooseCopyOptions() } }.keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.document == nil || model.isSaving || model.isEditing)
                Button(L("Dividir en varios PDF…")) { model.isChoosingSplit = true }.disabled(!model.canSplit)
            }
            CommandGroup(replacing: .printItem) {
                Button(L("Imprimir…")) { Task { await model.printPages() } }.keyboardShortcut("p").disabled(!model.canPrint)
            }
            CommandGroup(replacing: .undoRedo) {
                // Mientras se escribe, deshacer actúa sobre el campo de texto.
                Button(L("Deshacer")) { if isTyping { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } else { model.undo() } }
                    .keyboardShortcut("z").disabled(!model.canUndo && !model.isEditingText && !model.search.isVisible)
                Button(L("Rehacer")) { if isTyping { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) } else { model.redo() } }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo && !model.isEditingText && !model.search.isVisible)
                Divider()
                Button(L("Buscar…")) { Task { await model.startSearch() } }.keyboardShortcut("f").disabled(model.document == nil)
                Button(L("Resultado siguiente")) { model.search.step(1) }.keyboardShortcut("g").disabled(model.search.results.isEmpty)
                Button(L("Resultado anterior")) { model.search.step(-1) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(model.search.results.isEmpty)
                Divider()
                Button(L("Añadir texto")) { Task { await model.startPlacingText() } }.keyboardShortcut("t", modifiers: [.command, .control]).disabled(!model.canAdd)
                Button(L("Añadir imagen…")) { Task { await model.chooseImageAndAdd() } }.keyboardShortcut("i", modifiers: [.command, .control]).disabled(!model.canAdd)
                Divider()
                Button(L("Duplicar selección")) { Task { await model.duplicateSelection() } }.keyboardShortcut("d").disabled(!model.canDuplicateSelection)
                Button(L("Desagrupar")) { Task { await model.ungroupSelection() } }.keyboardShortcut("g", modifiers: [.command, .option]).disabled(!model.canUngroup)
                Button(L("Borrar selección")) { Task { await model.deleteSelection() } }.disabled(!model.canDeleteSelection)
                Button(L("Reemplazar imagen…")) { Task { await model.chooseImageAndReplace() } }.disabled(!model.canReplaceImage)
            }
            CommandMenu(L("Anotar")) { AnnotationCommands(model: model, hasShortcuts: true) }
            CommandMenu(L("Página")) { PageCommands(model: model, position: model.currentPage, hasShortcuts: true, isCurrentPage: true) }
            CommandGroup(before: .toolbar) {
                Toggle(L("Leer"), isOn: Binding { model.isReading } set: { on in Task { await model.setReading(on) } }).keyboardShortcut("l", modifiers: [.command, .control])
                    .disabled(model.document == nil)
                ReadingOptions(model: model, hasShortcuts: true)
                Divider()
                Group {
                    Button(L("Acercar")) { model.zoomIn() }.keyboardShortcut("+")
                    Button(L("Alejar")) { model.zoomOut() }.keyboardShortcut("-")
                    Button(L("Tamaño real")) { model.setScale(1) }.keyboardShortcut("0")
                    Button(L("Ajustar a la ventana")) { model.zoom = .fit }.keyboardShortcut("9")
                }
                .disabled(model.document == nil)
                Divider()
                Button(L("Página anterior")) { model.turnPage(-1) }
                    .disabled(!model.canGoBack)
                Button(L("Página siguiente")) { model.turnPage(1) }
                    .disabled(!model.canGoForward)
                Divider()
            }
        }
    }

    /// El cursor está en un campo: el de la página o el de búsqueda.
    private var isTyping: Bool { model.isEditingText || NSApp.keyWindow?.firstResponder is NSText }

    private func closeKeyWindow() {
        guard let window = NSApp.keyWindow else { return }
        // Los paneles y otras ventanas (Acerca de) se cierran sin preguntar.
        if window === NSApp.mainWindow, !(window is NSPanel) { model.confirmAndClose(window) } else { window.performClose(nil) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) lazy var model: EditorModel = {
        let model = EditorModel()
        model.recoversChanges = true
        model.rememberStyle(in: .standard)
        return model
    }()
    let about = AboutPanel()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.hasUnsavedChanges || model.isEditingText else { return .terminateNow }
        Task { sender.reply(toApplicationShouldTerminate: await model.confirmDiscardingChanges()) }
        return .terminateLater
    }

    /// Los cambios que quedaban ya se han guardado o descartado.
    func applicationWillTerminate(_ notification: Notification) { model.endRecovery() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif
