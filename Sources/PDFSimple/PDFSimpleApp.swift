import SwiftUI

@main struct PDFSimpleApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var model: EditorModel { delegate.model }

    var body: some Scene {
        Window("PDF Simple", id: "main") {
            MainView(model: model).frame(minWidth: 700, minHeight: 480)
        }
        .defaultSize(width: 1000, height: 720)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("Acerca de PDF Simple") { delegate.about.show() }
            }
            // No hay libro de ayuda: el comando estándar solo mostraría un error.
            CommandGroup(replacing: .help) {}
            CommandGroup(replacing: .newItem) {
                Button("Abrir…") { model.chooseFile() }.keyboardShortcut("o")
                Button("Unir varios PDF…") { model.chooseFilesAndMerge() }.keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                Button("Cerrar") { closeKeyWindow() }.keyboardShortcut("w")
                Button("Guardar copia…") { Task { await model.chooseFolderAndSave() } }.keyboardShortcut("s")
                    .disabled(model.document == nil || model.isSaving || model.isEditing)
                Button("Dividir en varios PDF…") { model.isChoosingSplit = true }.disabled(!model.canSplit)
            }
            CommandGroup(replacing: .undoRedo) {
                // Mientras se escribe, deshacer actúa sobre el campo de texto.
                Button("Deshacer") { if model.isEditingText { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } else { model.undo() } }
                    .keyboardShortcut("z").disabled(!model.canUndo && !model.isEditingText)
                Button("Rehacer") { if model.isEditingText { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) } else { model.redo() } }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo && !model.isEditingText)
                Divider()
                Button("Añadir texto") { Task { await model.startPlacingText() } }.keyboardShortcut("t", modifiers: [.command, .control]).disabled(!model.canAdd)
                Button("Añadir imagen…") { Task { await model.chooseImageAndAdd() } }.keyboardShortcut("i", modifiers: [.command, .control]).disabled(!model.canAdd)
                Divider()
                Button("Borrar selección") { Task { await model.deleteSelection() } }.disabled(!model.canDeleteSelection)
                Button("Reemplazar imagen…") { Task { await model.chooseImageAndReplace() } }.disabled(!model.canReplaceImage)
            }
            CommandMenu("Página") { PageCommands(model: model, position: model.currentPage, hasShortcuts: true) }
            CommandGroup(before: .toolbar) {
                Group {
                    Button("Acercar") { model.zoomIn() }.keyboardShortcut("+")
                    Button("Alejar") { model.zoomOut() }.keyboardShortcut("-")
                    Button("Tamaño real") { model.setScale(1) }.keyboardShortcut("0")
                    Button("Ajustar a la ventana") { model.zoom = .fit }.keyboardShortcut("9")
                }
                .disabled(model.document == nil)
                Divider()
                Button("Página anterior") { model.goToPage(model.currentPage - 1) }
                    .disabled(!model.canGoBack)
                Button("Página siguiente") { model.goToPage(model.currentPage + 1) }
                    .disabled(!model.canGoForward)
                Divider()
            }
        }
    }

    private func closeKeyWindow() {
        guard let window = NSApp.keyWindow else { return }
        // Los paneles y otras ventanas (Acerca de) se cierran sin preguntar.
        if window === NSApp.mainWindow, !(window is NSPanel) { model.confirmAndClose(window) } else { window.performClose(nil) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) lazy var model = EditorModel()
    let about = AboutPanel()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.hasUnsavedChanges || model.isEditingText else { return .terminateNow }
        Task { sender.reply(toApplicationShouldTerminate: await model.confirmDiscardingChanges()) }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
