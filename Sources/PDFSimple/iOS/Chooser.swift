#if os(iOS)
import ImageIO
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

    /// Una foto de la fototeca, en un formato que se puede leer. No necesita permiso: solo se recibe la elegida.
    static func photo() async -> Data? {
        let found: PickedPhoto? = await ask(nil) { reply in
            var options = PHPickerConfiguration()
            options.filter = .images
            options.preferredAssetRepresentationMode = .compatible
            let picker = PHPickerViewController(configuration: options)
            picker.delegate = reply
            return picker
        }
        guard let found else { return nil }
        return await withCheckedContinuation { done in
            _ = found.provider.loadDataRepresentation(for: .image) { data, _ in done.resume(returning: data ?? Data()) }
        }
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
private struct PickedPhoto: @unchecked Sendable { let provider: NSItemProvider }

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
        send(results.first.map { PickedPhoto(provider: $0.itemProvider) } as? T ?? none)
    }
}

/// Las fotos del iPhone suelen ser HEIC, que un PDF no admite: se pasan a JPEG. PNG y JPEG quedan como están.
enum PhotoFormat {
    static func compatible(_ data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let name = CGImageSourceGetType(source) as String?,
              let type = UTType(name), type != .png, type != .jpeg else { return data }
        let result = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return data }
        // Conserva la orientación.
        CGImageDestinationAddImageFromSource(target, source, 0, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(target) ? result as Data : data
    }
}
#endif
