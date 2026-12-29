#if os(iOS)
import os
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Selectores y preguntas de iOS, como funciones que esperan la respuesta.
@MainActor enum Chooser {
    static func files(_ types: [UTType], multiple: Bool = false, startingAt place: URL? = nil) async -> [URL] {
        await ask([URL]()) { reply in
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types)
            picker.allowsMultipleSelection = multiple
            picker.directoryURL = place
            picker.delegate = reply
            return picker
        }
    }

    private static var lastFolder: URL?

    /// Empieza en la última elegida o en la de la app, y no en Recientes, donde no hay carpetas.
    static func folder() async -> URL? {
        guard let folder = await files([.folder], startingAt: lastFolder ?? .documentsDirectory).first else { return nil }
        lastFolder = folder
        return folder
    }

    /// Fotos de la fototeca, en un formato que se puede leer. No necesita permiso: solo se reciben las elegidas.
    private static func pick(limit: Int) async -> [PickedPhoto] {
        await ask([PickedPhoto]()) { reply in
            var options = PHPickerConfiguration()
            options.filter = .images
            options.preferredAssetRepresentationMode = .compatible
            options.selectionLimit = limit
            // Con números, en el orden en que se tocan.
            if limit != 1 { options.selection = .ordered }
            let picker = PHPickerViewController(configuration: options)
            picker.delegate = reply
            return picker
        }
    }

    static func photo() async -> Data? {
        guard let photo = await pick(limit: 1).first else { return nil }
        return await photo.load() ?? Data()
    }

    /// Varias fotos, en el orden elegido. Cada una se lee, o se baja de iCloud, cuando se usa.
    static func photos() async -> [EditorModel.Photo] {
        await pick(limit: 0).map { photo in EditorModel.Photo(name: photo.provider.suggestedName) { await photo.load() } }
    }

    /// Una imagen de Archivos; vacía si no se puede leer.
    static func imageFile() async -> Data? {
        guard let url = await files([.image]).first else { return nil }
        return await Task.detached { (try? FileAccess.read(url)) ?? Data() }.value
    }

    /// Pregunta con varios botones. Devuelve el elegido; nil si se cancela.
    static func ask(_ title: String, message: String, options: [(title: String, style: UIAlertAction.Style)]) async -> Int? {
        await ask(nil) { reply in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            for (index, option) in options.enumerated() {
                alert.addAction(UIAlertAction(title: option.title, style: option.style) { _ in reply.send(option.style == .cancel ? nil : index) })
            }
            return alert
        }
    }

    /// Envía un archivo con el menú Compartir. Vuelve al cerrarse.
    static func share(_ url: URL) async {
        await ask(()) { reply in
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            sheet.completionWithItemsHandler = { _, _, _, _ in reply.send(()) }
            return sheet
        }
    }

    /// Panel de impresión. Vuelve al cerrarse.
    static func print(_ data: Data, name: String) async {
        guard let top = await settledController() else { return }
        let info = UIPrintInfo.printInfo(), panel = UIPrintInteractionController.shared
        info.jobName = name
        info.outputType = .general
        panel.printInfo = info
        panel.printingItem = data
        defer { panel.printingItem = nil }
        await withCheckedContinuation { done in
            let finished: UIPrintInteractionController.CompletionHandler = { _, _, _ in done.resume() }
            let isShown = UIDevice.current.userInterfaceIdiom == .pad
                ? panel.present(from: CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 60, width: 1, height: 1), in: top.view, animated: true, completionHandler: finished)
                : panel.present(animated: true, completionHandler: finished)
            if !isShown { done.resume() }
        }
    }

    /// Opciones junto a un recuadro de la vista.
    static func menu(_ options: [(title: String, isOn: Bool)], title: String, from view: UIView, at box: CGRect) async -> Int? {
        await ask(nil) { reply in
            let sheet = UIAlertController(title: title.isEmpty ? nil : title, message: nil, preferredStyle: .actionSheet)
            for (index, option) in options.enumerated() {
                sheet.addAction(UIAlertAction(title: (option.isOn ? "✓ " : "") + option.title, style: .default) { _ in reply.send(index) })
            }
            sheet.addAction(UIAlertAction(title: L("Cancelar"), style: .cancel) { _ in reply.send(nil) })
            sheet.popoverPresentationController?.sourceView = view
            sheet.popoverPresentationController?.sourceRect = box
            return sheet
        }
    }

    private static func ask<T: Sendable>(_ none: T, _ make: (Reply<T>) -> UIViewController) async -> T {
        guard let top = await settledController() else { return none }
        return await withCheckedContinuation { done in
            let reply = Reply(none, done), controller = make(reply)
            // La respuesta vive lo mismo que la pantalla: si esta se cierra sin avisar, cuenta como cancelada.
            objc_setAssociatedObject(controller, &replyKey, reply, .OBJC_ASSOCIATION_RETAIN)
            if let popover = controller.popoverPresentationController, popover.sourceView == nil {
                popover.sourceView = top.view
                popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 60, width: 1, height: 1)
            }
            top.present(controller, animated: true)
        }
    }

    /// Pantalla que está delante, cuando terminan de cerrarse el menú o la hoja que han pedido esta.
    private static func settledController() async -> UIViewController? {
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(100))
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard var top = scenes.compactMap(\.keyWindow).first?.rootViewController else { continue }
            var isMoving = false
            while let next = top.presentedViewController {
                isMoving = isMoving || next.isBeingDismissed || next.isBeingPresented
                top = next
            }
            if !isMoving { return top }
        }
        return nil
    }
}

/// Solo se lee una vez, al recibirla.
private struct PickedPhoto: @unchecked Sendable {
    let provider: NSItemProvider

    func load() async -> Data? {
        // Bajarla de iCloud puede tardar: cancelar la tarea corta la descarga.
        let download = OSAllocatedUnfairLock<Progress?>(uncheckedState: nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                let progress = provider.loadDataRepresentation(for: .image) { data, _ in done.resume(returning: data) }
                download.withLockUnchecked { $0 = progress }
                if Task.isCancelled { progress.cancel() }
            }
        } onCancel: { download.withLockUnchecked { $0 }?.cancel() }
    }
}

private nonisolated(unsafe) var replyKey = 0

private final class Reply<T: Sendable>: NSObject, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    private let none: T
    private var done: CheckedContinuation<T, Never>?

    init(_ none: T, _ done: CheckedContinuation<T, Never>) {
        self.none = none
        self.done = done
    }
    deinit { done?.resume(returning: none) }

    func send(_ value: T) {
        done?.resume(returning: value)
        done = nil
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { send(urls as? T ?? none) }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { send(none) }
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        send(results.map { PickedPhoto(provider: $0.itemProvider) } as? T ?? none)
    }
}
#endif
