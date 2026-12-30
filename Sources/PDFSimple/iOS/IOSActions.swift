#if os(iOS)
import Foundation
import PDFEngine
import UIKit
import UniformTypeIdentifiers

/// Órdenes que preguntan algo al usuario. Se llaman igual que en el Mac.
extension EditorModel {
    enum ImageSource { case photos, files }

    func chooseFile() {
        Task { if let url = await Chooser.files([.pdf]).first { await confirmAndOpen(url) } }
    }

    func confirmAndOpen(_ url: URL) async {
        guard await confirmDiscardingChanges() else { return }
        await open(url)
    }

    private func choosePDFs() async -> [URL] {
        await Chooser.files([.pdf], multiple: true).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func chooseFilesAndMerge() {
        Task {
            let urls = await choosePDFs()
            if !urls.isEmpty { await confirmAndMerge(urls) }
        }
    }

    func confirmAndMerge(_ urls: [URL]) async {
        guard await confirmDiscardingChanges() else { return }
        await merge(urls)
    }

    func chooseFilesAndAdd(after position: Int) {
        guard canAdd, !isAddingFiles else { return }
        Task {
            let urls = await choosePDFs()
            if !urls.isEmpty { await addPages(from: urls, at: position + 1) }
        }
    }

    /// De Fotos llegan en el orden en que se tocan; de Archivos, por orden de nombre.
    func choosePhotosAndCreate(from source: ImageSource = .photos) async {
        let photos = source == .photos ? await Chooser.photos() : Self.photos(from: await Chooser.files([.image], multiple: true))
        await confirmAndAskAboutPhotos(photos, folder: .documentsDirectory)
    }

    private func chooseImage(_ source: ImageSource) async -> Data? {
        guard let data = source == .photos ? await Chooser.photo() : await Chooser.imageFile() else { return nil }
        return await Task.detached(priority: .userInitiated) { NewImage.compatible(data) }.value
    }

    func chooseImageAndAdd(from source: ImageSource = .photos) async {
        guard canAdd, let data = await chooseImage(source) else { return }
        await addImage(data: data)
    }

    func chooseImageAndReplace(from source: ImageSource = .photos) async {
        guard canReplaceImage, let data = await chooseImage(source) else { return }
        await replaceImage(with: data)
    }

    /// Pide una carpeta y la usa mientras dura el permiso.
    private func withChosenFolder(_ use: (URL) async -> Bool) async -> Bool {
        guard document != nil, let folder = await Chooser.folder() else { return false }
        let isScoped = folder.startAccessingSecurityScopedResource()
        defer { if isScoped { folder.stopAccessingSecurityScopedResource() } }
        return await use(folder)
    }

    /// Pide la carpeta y guarda. Devuelve si la copia se ha guardado.
    @discardableResult func chooseFolderAndSave(options: CopyOptions = CopyOptions()) async -> Bool {
        await finishTextEditing()
        guard !isSaving else { return false }
        return await withChosenFolder { await saveCopy(in: $0, options: options) }
    }

    func chooseCopyOptions() async {
        await finishTextEditing()
        isChoosingCopy = document != nil && !isSaving
    }

    func chooseFolderAndExtract(at position: Int) async {
        await finishTextEditing()
        guard !isSaving else { return }
        _ = await withChosenFolder { await extractPages(at: position, in: $0) }
    }

    func chooseFolderAndSplit(every size: Int) async {
        await finishTextEditing()
        guard canSplit else { return }
        _ = await withChosenFolder { await split(every: size, in: $0) }
    }

    /// Envía una copia con el menú Compartir.
    func shareCopy() async {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return }
        defer { try? FileManager.default.removeItem(at: folder) }
        if let url = await copyToShare(in: folder) { await Chooser.share(url) }
    }

    /// Abre el panel de impresión, que deja elegir las páginas. Con `position`, solo esa página o las seleccionadas con ella.
    func printPages(at position: Int? = nil) async {
        guard let name = document?.name, let data = await dataToPrint(at: position) else { return }
        await Chooser.print(data, name: name)
    }

    func confirmAndClose() async {
        guard await confirmDiscardingChanges() else { return }
        close()
        RecoveryStore.standard.clear()
    }

    /// Si hay cambios sin guardar, pregunta qué hacer. Devuelve si se puede continuar.
    func confirmDiscardingChanges() async -> Bool {
        await finishTextEditing()
        await finishChange()
        guard hasUnsavedChanges, document != nil else { return true }
        guard !isConfirming else { return false }
        isConfirming = true
        defer { isConfirming = false }
        let answer = await Chooser.ask(unsavedQuestion.title,
                                       message: unsavedQuestion.message,
                                       options: [(L("Guardar copia…"), .default), (L("No guardar"), .destructive), (L("Cancelar"), .cancel)])
        switch answer {
        case 0:
            guard await chooseFolderAndSave() else { return false }
            savedCopy = nil
            return true
        case 1: return true
        default: return false
        }
    }

    /// Nombre de una carpeta como lo enseña la app Archivos.
    static func shownName(of folder: URL) -> String {
        if folder.standardizedFileURL == URL.documentsDirectory.standardizedFileURL { return L("PDF Simple") }
        if folder.lastPathComponent == "File Provider Storage" { return UIDevice.current.userInterfaceIdiom == .pad ? L("En mi iPad") : L("En mi iPhone") }
        return (try? folder.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? folder.lastPathComponent
    }
}
#endif
