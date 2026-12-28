import CoreGraphics
import Foundation
import Observation
import PDFEngine

/// Campo de texto abierto sobre la página.
@MainActor protocol TextEditorSession: AnyObject {
    /// Cierra el campo y devuelve lo escrito.
    func end() -> TextEntry
}

enum TextEntry {
    case replace(EditorModel.Selection, with: String)
    case add(NewText, page: Int)
}

/// Vista de la página, para colocar lo nuevo donde el usuario está mirando.
@MainActor protocol PageArea: AnyObject {
    /// Parte visible, en puntos de la página.
    var visiblePage: CGRect { get }
}

/// Archivo abierto y sus miniaturas. Sus páginas se identifican por su posición original.
@MainActor final class OpenDocument {
    let engine: PDFEngine
    let url: URL
    var name: String { url.lastPathComponent }
    /// Lo comparten todas las versiones del mismo archivo abierto.
    let fileID: UUID
    private let thumbnails: NSCache<NSString, CGImage>
    /// Versión de cada página editada, para no reutilizar una miniatura antigua.
    private let pageVersions: [Int: UUID]
    private var elementCache: [Int: PageElements] = [:]

    var pageSizes: [CGSize] { engine.pageSizes }

    init(engine: PDFEngine, url: URL) {
        self.engine = engine
        self.url = url
        fileID = UUID()
        pageVersions = [:]
        thumbnails = NSCache()
        thumbnails.totalCostLimit = 80_000_000
    }

    /// Versión nueva del mismo archivo, con una página cambiada.
    init(_ previous: OpenDocument, engine: PDFEngine, changedPage: Int) {
        self.engine = engine
        url = previous.url
        fileID = previous.fileID
        pageVersions = previous.pageVersions.merging([changedPage: UUID()]) { $1 }
        thumbnails = previous.thumbnails
    }

    func thumbnailKey(_ page: Int) -> String { "\(page)-\(pageVersions[page]?.uuidString ?? "")" }

    func elements(_ page: Int) async throws -> PageElements {
        if let known = elementCache[page] { return known }
        let found = try await engine.elements(page: page)
        elementCache[page] = found
        return found
    }

    func cachedThumbnail(_ page: Int) -> CGImage? { thumbnails.object(forKey: thumbnailKey(page) as NSString) }

    func thumbnail(_ page: Int, pixelWidth: CGFloat) async -> CGImage? {
        if let image = cachedThumbnail(page) { return image }
        guard let image = try? await engine.render(page: page, scale: pixelWidth / pageSizes[page].width).image
        else { return nil }
        thumbnails.setObject(image, forKey: thumbnailKey(page) as NSString, cost: image.bytesPerRow * image.height)
        return image
    }
}

@MainActor @Observable final class EditorModel {
    enum Zoom: Equatable { case fit, scale(CGFloat) }

    struct PasswordRequest {
        let data: Data
        let url: URL
        var wasWrong: Bool
    }

    static let zoomRange: ClosedRange<CGFloat> = 0.1...8

    /// Estado del documento en un momento dado. Deshacer es volver a uno anterior.
    struct Revision {
        let id: Int
        let document: OpenDocument
        /// Páginas que quedan, en su orden actual y por su posición en el archivo original.
        let pages: [Int]
    }

    /// Elemento seleccionado y la versión del documento a la que pertenece.
    struct Selection: Equatable {
        let element: PageElement
        let page: Int
    }

    private var revision: Revision?
    var document: OpenDocument? { revision?.document }
    private(set) var selection: Selection?
    private(set) var isEditing = false
    /// Aviso al abrir un PDF restringido o firmado.
    struct OpenNotice: Equatable { let title: String, message: String }
    var openNotice: OpenNotice?
    /// Ya se ha avisado de que este archivo tiene páginas que son una imagen.
    @ObservationIgnored private var hasExplainedPictures = false
    /// Aviso breve que desaparece solo.
    private(set) var hint: String?
    /// Campo donde se está escribiendo, si lo hay.
    @ObservationIgnored weak var textEditor: (any TextEditorSession)?
    private(set) var isEditingText = false
    /// Lo que se escribe es un texto nuevo.
    private(set) var isAddingText = false
    /// El próximo clic en la página coloca un texto nuevo.
    private(set) var isPlacingText = false
    /// Letra del texto nuevo. Sigue a la línea más cercana hasta que el usuario elige otra.
    private(set) var newTextStyle = NewText.Style()
    @ObservationIgnored private var hasChosenStyle = false
    /// El texto está arriba de lo que se ve: la barra de formato lo taparía y se pone abajo.
    private(set) var isFormattingNearTop = false
    /// Formato que se está aplicando; mientras tanto la línea deja de estar seleccionada.
    private var pendingFormat: TextFormat?
    @ObservationIgnored weak var pageArea: (any PageArea)?
    @ObservationIgnored private let fonts: FontLibrary
    /// Espacio máximo en disco para las versiones que permite recuperar «Deshacer».
    @ObservationIgnored var historyLimit = 2_000_000_000
    private var undoStack: [Revision] = []
    private var redoStack: [Revision] = []
    private var savedID = 0
    private(set) var isSaving = false
    var savedCopy: URL?
    private(set) var isLoading = false
    private(set) var currentPage = 0
    var zoom = Zoom.fit
    /// Escala que se ve ahora mismo; la informa la vista de página.
    var visibleScale: CGFloat = 1
    var errorMessage: String?
    private(set) var errorTitle = ""
    var passwordRequest: PasswordRequest?
    @ObservationIgnored private var openID = 0
    @ObservationIgnored private var lastRevisionID = 0
    /// Hay una pregunta sobre cambios sin guardar en pantalla.
    @ObservationIgnored var isConfirming = false
    @ObservationIgnored var keyMonitor: Any?

    var pages: [Int] { revision?.pages ?? [] }
    var pageCount: Int { pages.count }
    var hasUnsavedChanges: Bool { revision.map { $0.id != savedID } ?? false }
    var canDeletePage: Bool { pageCount > 1 && !isEditing }
    var canRotatePage: Bool { document != nil && !isEditing }
    var canDeleteSelection: Bool { selection?.element.isEditable == true && !isEditing && !isEditingText }
    var canReplaceImage: Bool { canDeleteSelection && selection?.element.kind == .image }
    var canAdd: Bool { document != nil && !isEditing && !isEditingText }
    var canUndo: Bool { !undoStack.isEmpty && !isEditing }
    var canRedo: Bool { !redoStack.isEmpty && !isEditing }
    var canGoBack: Bool { currentPage > 0 }
    var canGoForward: Bool { currentPage + 1 < pageCount }

    init(fonts: FontLibrary = .bundled) { self.fonts = fonts }

    // MARK: Abrir

    func open(_ url: URL) async {
        openID += 1
        let id = openID
        isLoading = true
        passwordRequest = nil
        let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
        guard id == openID else { return }
        guard let data else {
            isLoading = false
            errorTitle = "No se ha podido abrir el PDF"
            errorMessage = "No se puede leer «\(url.lastPathComponent)». Comprueba que existe y que tienes permiso para abrirlo."
            return
        }
        await load(data, url: url, password: nil, id: id)
    }

    /// Recibe la petición porque el diálogo la borra de `passwordRequest` al cerrarse.
    func submitPassword(_ password: String, for request: PasswordRequest) async {
        passwordRequest = nil
        openID += 1
        isLoading = true
        await load(request.data, url: request.url, password: password, id: openID)
    }

    private func load(_ data: Data, url: URL, password: String?, id: Int) async {
        let result: Result<PDFEngine, Error>
        do { result = .success(try await PDFEngine(data: data, password: password)) } catch { result = .failure(error) }
        guard id == openID else { return }
        isLoading = false
        switch result {
        case .success(let engine):
            undoStack = []
            redoStack = []
            selection = nil
            let opened = newRevision(OpenDocument(engine: engine, url: url), Array(engine.pageSizes.indices))
            revision = opened
            savedID = opened.id
            currentPage = 0
            openNotice = Self.notice(for: engine)
            hasExplainedPictures = false
            isPlacingText = false
            hasChosenStyle = false
            newTextStyle = NewText.Style()
            hint = nil
            zoom = .fit
        case .failure(PDFError.passwordRequired):
            passwordRequest = PasswordRequest(data: data, url: url, wasWrong: false)
        case .failure(PDFError.wrongPassword):
            passwordRequest = PasswordRequest(data: data, url: url, wasWrong: true)
        case .failure(let error):
            errorTitle = "No se ha podido abrir el PDF"
            errorMessage = Self.message(for: error, name: url.lastPathComponent)
        }
    }

    private static func notice(for engine: PDFEngine) -> OpenNotice? {
        let restricted = "El autor de este PDF ha restringido su edición. Puedes continuar si tienes permiso para modificarlo. La copia mantendrá la restricción."
        let signed = "Este PDF tiene una firma digital. Si cambias algo, la firma dejará de ser válida en la copia. El original no se modifica."
        return switch (engine.restrictsEditing, engine.isSigned) {
        case (true, true): OpenNotice(title: "Edición restringida y PDF firmado", message: restricted + "\n\n" + signed)
        case (true, false): OpenNotice(title: "Edición restringida", message: restricted)
        case (false, true): OpenNotice(title: "PDF firmado", message: signed)
        case (false, false): nil
        }
    }

    /// Explica que en una página escaneada no hay texto que editar. `asked`: el usuario ha intentado editarla.
    func explainPicture(asked: Bool = false) {
        guard asked || !hasExplainedPictures else { return }
        hasExplainedPictures = true
        showHint("Esta página es una imagen, quizá escaneada: su texto no se puede editar.")
    }

    private static func message(for error: Error, name: String) -> String {
        switch error as? PDFError {
        case .unsupportedSecurity: "«\(name)» usa un tipo de protección que PDF Simple no admite."
        case .noPages: "«\(name)» no contiene ninguna página."
        default: "«\(name)» no es un PDF o está dañado."
        }
    }

    /// Cierra el documento y descarta sus cambios.
    func close() {
        openID += 1
        revision = nil
        selection = nil
        undoStack = []
        redoStack = []
        savedID = 0
        currentPage = 0
        isPlacingText = false
        isLoading = false
    }

    // MARK: Cambios

    private func newRevision(_ document: OpenDocument, _ pages: [Int]) -> Revision {
        lastRevisionID += 1
        return Revision(id: lastRevisionID, document: document, pages: pages)
    }

    private func commit(_ next: Revision, at page: Int) {
        guard let revision else { return }
        undoStack.append(revision)
        redoStack = []
        show(next, at: page)
        trimHistory()
    }

    /// Olvida los pasos más antiguos si las versiones guardadas ocupan demasiado.
    private func trimHistory() {
        var seen: Set<ObjectIdentifier> = [], total = 0
        for (offset, step) in ([revision].compactMap { $0 } + undoStack.reversed()).enumerated() {
            if seen.insert(ObjectIdentifier(step.document)).inserted { total += step.document.engine.byteCount }
            if total > historyLimit, offset > 0 {
                undoStack.removeFirst(undoStack.count - offset + 1)
                return
            }
        }
    }

    // MARK: Selección

    func select(_ element: PageElement?) {
        guard let element, pages.indices.contains(currentPage) else { selection = nil; return }
        selection = Selection(element: element, page: pages[currentPage])
        updateBarPlace(element.bounds.minY)
    }

    private func updateBarPlace(_ y: CGFloat) {
        guard let visible = pageArea?.visiblePage, visible.height > 0 else { return }
        isFormattingNearTop = y - visible.minY < 0.15 * visible.height
    }

    /// Explica por qué no se puede editar lo seleccionado.
    var selectionNotice: String? {
        guard let element = selection?.element, !element.isEditable else { return nil }
        return element.kind == .group
            ? "Este contenido está agrupado dentro del PDF y esta versión no puede editarlo."
            : "La estructura de esta página no permite editarla con seguridad."
    }

    func deleteSelection() async {
        guard canDeleteSelection, let selection else { return }
        await edit(page: selection.page, failure: "No se ha podido borrar") { engine in
            (try await engine.deleting(selection.element, page: selection.page), nil)
        }
    }

    func replaceText(_ selection: Selection, with text: String) async {
        guard selection.element.isEditable, !isEditing else { return }
        let fonts = fonts
        await edit(page: selection.page, failure: "No se ha podido cambiar el texto") { engine in
            let edit = try await engine.replacingText(of: selection.element, page: selection.page, with: text, fonts: fonts)
            return (edit.engine, edit.substituteFont.map { "La fuente original no incluye alguna letra. En esas palabras se ha usado \($0)." })
        }
    }

    /// Letra del texto nuevo o de la línea seleccionada; nil si no hay nada a lo que darle formato.
    var textFormat: TextFormat? {
        if isAddingText { return TextFormat(newTextStyle) }
        if let pendingFormat { return pendingFormat }
        guard canDeleteSelection, let element = selection?.element, case .text = element.kind else { return nil }
        return TextFormat(of: element)
    }

    func setTextFormat(_ format: TextFormat) async {
        if isAddingText { chooseStyle(format.style); return }
        guard canDeleteSelection, let selection, case .text = selection.element.kind, format != TextFormat(of: selection.element) else { return }
        pendingFormat = format
        defer { pendingFormat = nil }
        let fonts = fonts, wantsSameFont = format.family == nil
        var changed: PageElement?
        _ = await editAndSelect(page: selection.page, failure: "No se ha podido cambiar el formato", { engine in
            let result = try await engine.formatting(selection.element, page: selection.page, as: format, fonts: fonts)
            changed = result.element
            return (result.engine, wantsSameFont ? result.font.map { "Se ha usado \($0), la fuente disponible más parecida." } : nil)
        }) { found in changed.flatMap { new in found.items.first { $0.id == new.id } } }
    }

    /// Mueve el texto o la imagen, o cambia el tamaño de la imagen.
    func move(_ selection: Selection, to target: CGRect) async -> Bool {
        guard case .text = selection.element.kind else { return await moveImage(selection, to: target) }
        guard selection.element.isEditable, !isEditing, !isEditingText else { return false }
        return await editAndSelect(page: selection.page, failure: "No se ha podido mover el texto", {
            (try await $0.movingText(selection.element, page: selection.page, to: target.origin), nil)
        }) { $0.line(like: selection.element) }
    }

    /// Devuelve si se ha podido. La imagen queda seleccionada para seguir ajustándola.
    @discardableResult func moveImage(_ selection: Selection, to target: CGRect) async -> Bool {
        guard selection.element.kind == .image, selection.element.isEditable, !isEditing, !isEditingText else { return false }
        return await editImage(selection, failure: "No se ha podido mover la imagen") { engine in
            try await engine.moving(selection.element, page: selection.page, to: target)
        }
    }

    @discardableResult func replaceImage(with url: URL) async -> Bool {
        guard canReplaceImage, let selection else { return false }
        return await editImage(selection, failure: "No se ha podido reemplazar la imagen") { engine in
            try await engine.replacingImage(selection.element, page: selection.page, with: Self.readImage(url))
        }
    }

    private func editImage(_ selection: Selection, failure: String, _ change: (PDFEngine) async throws -> PDFEngine) async -> Bool {
        await editAndSelect(page: selection.page, failure: failure, { (try await change($0), nil) }) { found in
            found.items.first { $0.id == selection.element.id }
        }
    }

    /// Aplica un cambio y deja seleccionado un elemento del resultado. Devuelve si se ha podido.
    private func editAndSelect(page: Int, failure: String, reason: String? = nil, _ change: (PDFEngine) async throws -> (PDFEngine, String?),
                               _ pick: (PageElements) -> PageElement?) async -> Bool {
        let previous = revision?.id
        await edit(page: page, failure: failure, reason: reason, change)
        guard let document, let id = revision?.id, id != previous else { return false }
        let found = (try? await document.elements(page)).flatMap(pick)
        // Mientras tanto se ha podido seleccionar otra cosa.
        if revision?.id == id, self.selection == nil, pages.indices.contains(currentPage), pages[currentPage] == page { select(found) }
        return true
    }

    /// Aplica un cambio a la página y lo añade al historial. Si falla, el documento queda como estaba.
    private func edit(page: Int, failure: String, reason: String? = nil,
                      _ change: (PDFEngine) async throws -> (PDFEngine, String?)) async {
        guard let revision else { return }
        isEditing = true
        defer { isEditing = false }
        do {
            let (engine, note) = try await change(revision.document.engine)
            if engine === revision.document.engine { return }
            // Mientras tanto se ha podido abrir otro documento.
            guard self.revision?.id == revision.id, let position = pages.firstIndex(of: page) else { return }
            let next = OpenDocument(revision.document, engine: engine, changedPage: page)
            commit(newRevision(next, revision.pages), at: position)
            if let note { showHint(note) }
        } catch {
            guard self.revision?.id == revision.id else { return }
            errorTitle = failure
            errorMessage = switch error as? PDFError {
            case .missingGlyphs: "Ninguna fuente disponible tiene todas esas letras o símbolos. El documento no ha cambiado."
            case .unreadableImage: "No se puede leer esa imagen. Elige un archivo PNG o JPEG. El documento no ha cambiado."
            default: reason ?? "Este elemento no se puede modificar sin afectar al resto de la página. El documento no ha cambiado."
            }
        }
    }

    private func showHint(_ text: String) {
        hint = text
        Task {
            try? await Task.sleep(for: .seconds(6))
            if hint == text { hint = nil }
        }
    }

    // MARK: Añadir

    private static let cannotAdd = "La estructura de esta página no permite añadir nada con seguridad. El documento no ha cambiado."

    /// Espera a que el usuario elija dónde escribir. Repetirlo lo cancela.
    func startPlacingText() async {
        if isPlacingText { isPlacingText = false; return }
        await finishTextEditing()
        guard canAdd, let document, pages.indices.contains(currentPage) else { return }
        let page = pages[currentPage], found = try? await document.elements(page)
        guard canAdd, document === self.document, pages.indices.contains(currentPage), pages[currentPage] == page else { return }
        guard found?.isEditable != false else {
            errorTitle = "No se ha podido añadir texto"
            errorMessage = Self.cannotAdd
            return
        }
        select(nil)
        isPlacingText = true
    }

    func cancelPlacingText() { isPlacingText = false }

    /// El usuario ha elegido el sitio. Devuelve la página, o nil si no se puede escribir ahora.
    func placeText(at point: CGPoint, in elements: PageElements?) -> Int? {
        guard isPlacingText, canAdd, pages.indices.contains(currentPage) else { return nil }
        isPlacingText = false
        updateBarPlace(point.y)
        if !hasChosenStyle {
            let lines = (elements?.items ?? []).filter { if case .text = $0.kind { $0.bounds.width > $0.bounds.height } else { false } }
            let nearest = lines.min { distance($0.bounds, point) < distance($1.bounds, point) }
            newTextStyle = nearest.map(NewText.Style.init(matching:)) ?? NewText.Style()
        }
        return pages[currentPage]
    }

    private func distance(_ box: CGRect, _ p: CGPoint) -> CGFloat {
        hypot(max(box.minX - p.x, 0, p.x - box.maxX), max(box.minY - p.y, 0, p.y - box.maxY))
    }

    func chooseStyle(_ style: NewText.Style) {
        newTextStyle = style
        hasChosenStyle = true
    }

    func addText(_ text: NewText, page: Int) async {
        guard !isEditing else { return }
        let fonts = fonts
        _ = await editAndSelect(page: page, failure: "No se ha podido añadir el texto", reason: Self.cannotAdd, { engine in
            let result = try await engine.addingText(text, page: page, fonts: fonts)
            return (result.engine, result.fits ? nil : "El texto es más ancho que la página: una parte no se ve.")
        }) { $0.lastText }
    }

    /// Añade un PNG o un JPEG en el centro de lo que se ve y lo deja seleccionado para ajustarlo.
    @discardableResult func addImage(from url: URL) async -> Bool {
        await finishTextEditing()
        guard canAdd, let document, pages.indices.contains(currentPage) else { return false }
        isPlacingText = false
        let page = pages[currentPage], size = document.pageSizes[page]
        let visible = (pageArea?.visiblePage ?? .null).intersection(CGRect(origin: .zero, size: size))
        let center = visible.isEmpty ? CGPoint(x: size.width / 2, y: size.height / 2) : CGPoint(x: visible.midX, y: visible.midY)
        return await editAndSelect(page: page, failure: "No se ha podido añadir la imagen", reason: Self.cannotAdd, { engine in
            let image = try await Self.readImage(url)
            return (try await engine.addingImage(image, page: page, in: image.initialBox(around: center, page: size)), nil)
        }) { $0.lastImage }
    }

    private static func readImage(_ url: URL) async throws -> NewImage {
        try await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { throw PDFError.unreadableImage }
            return try NewImage(data: data)
        }.value
    }

    // MARK: Escribir texto

    func beginTextEditing(_ session: any TextEditorSession, isNew: Bool = false) {
        textEditor = session
        isEditingText = true
        isAddingText = isNew
    }

    /// Termina de escribir y aplica el cambio. Hay que llamarla antes de guardar, cerrar o cambiar de documento.
    func finishTextEditing(cancel: Bool = false) async {
        isEditingText = false
        isAddingText = false
        guard let session = textEditor else { return }
        textEditor = nil
        let entry = session.end()
        guard !cancel else { return }
        switch entry {
        case .replace(let selection, let text): await replaceText(selection, with: text)
        case .add(let text, let page): await addText(text, page: page)
        }
    }

    func deleteCurrentPage() {
        deletePage(at: currentPage)
    }

    /// Las operaciones con páginas usan su posición actual, no la del archivo original.
    func deletePage(at position: Int) {
        guard canDeletePage, let document, pages.indices.contains(position) else { return }
        var pages = pages
        pages.remove(at: position)
        commit(newRevision(document, pages), at: position)
    }

    func canMovePage(from position: Int, by step: Int) -> Bool {
        document != nil && !isEditing && pages.indices.contains(position) && pages.indices.contains(position + step)
    }

    /// Lleva una página a otra posición y la deja a la vista.
    func movePage(from position: Int, to target: Int) {
        guard position != target, canMovePage(from: position, by: target - position), let document else { return }
        var pages = pages
        pages.insert(pages.remove(at: position), at: target)
        commit(newRevision(document, pages), at: target)
    }

    func rotatePage(at position: Int, clockwise: Bool) async {
        guard canRotatePage, pages.indices.contains(position) else { return }
        // Lo que se esté escribiendo pertenece a la página sin girar.
        let page = pages[position], file = document?.fileID
        await finishTextEditing()
        guard canRotatePage, document?.fileID == file, pages.contains(page) else { return }
        await edit(page: page, failure: "No se ha podido girar la página",
                   reason: "Este PDF no permite girar la página con seguridad. El documento no ha cambiado.") { engine in
            (try await engine.rotating(page: page, clockwise: clockwise), nil)
        }
    }

    func undo() {
        guard canUndo, let revision, let previous = undoStack.popLast() else { return }
        redoStack.append(revision)
        show(previous, at: firstDifference(previous))
    }

    func redo() {
        guard canRedo, let revision, let next = redoStack.popLast() else { return }
        undoStack.append(revision)
        show(next, at: firstDifference(next))
    }

    /// Página donde se nota el cambio, para enseñarla.
    private func firstDifference(_ other: Revision) -> Int {
        if let moved = movedPage(other) { return moved }
        return zip(pages, other.pages).enumerated().first { position, page in
            page.0 != page.1 || document?.thumbnailKey(page.0) != other.document.thumbnailKey(page.1)
        }?.offset ?? min(pages.count, other.pages.count)
    }

    /// Si la única diferencia es una página cambiada de sitio, su posición en la otra versión.
    private func movedPage(_ other: Revision) -> Int? {
        let different = pages.indices.filter { pages.count == other.pages.count && pages[$0] != other.pages[$0] }
        guard let first = different.first, let last = different.last else { return nil }
        let targets = [(first, last), (last, first)].filter { from, to in
            var moved = pages
            moved.insert(moved.remove(at: from), at: to)
            return moved == other.pages
        }
        // Entre dos páginas vecinas, cualquiera pudo ser la que se movió: mejor la que se está viendo.
        return (targets.first { $0.0 == currentPage } ?? targets.first)?.1
    }

    private func show(_ revision: Revision, at page: Int) {
        self.revision = revision
        selection = nil
        goToPage(page)
    }

    // MARK: Guardar

    /// Guarda una copia en la carpeta. Devuelve si se ha podido.
    @discardableResult func saveCopy(in folder: URL) async -> Bool {
        guard let revision, !isSaving, !isEditing else { return false }
        isSaving = true
        defer { isSaving = false }
        let document = revision.document, name = document.name
        do {
            let data = try await document.engine.export(pages: revision.pages)
            let url = try await Task.detached { try CopyWriter.write(data, copyOf: name, in: folder) }.value
            if document.fileID == self.document?.fileID { savedID = revision.id }
            savedCopy = url
            return true
        } catch {
            errorTitle = "No se ha podido guardar"
            errorMessage = Self.saveMessage(for: error, folder: folder)
            return false
        }
    }

    private static func saveMessage(for error: Error, folder: URL) -> String {
        let folder = folder.lastPathComponent
        return switch (error as? POSIXError)?.code ?? (error as NSError).underlyingErrors.lazy.compactMap({ ($0 as? POSIXError)?.code }).first {
        case .EACCES?, .EPERM?, .EROFS?: "No tienes permiso para guardar en «\(folder)». Elige otra carpeta."
        case .ENOSPC?: "No hay espacio suficiente en el disco de «\(folder)»."
        default: "No se ha podido guardar la copia en «\(folder)». El original sigue intacto."
        }
    }

    // MARK: Navegación y zoom

    func goToPage(_ page: Int) {
        guard pageCount > 0 else { return }
        let target = min(max(page, 0), pageCount - 1)
        if target != currentPage { selection = nil }
        currentPage = target
    }

    func zoomIn() { setScale(currentScale * 1.25) }
    func zoomOut() { setScale(currentScale / 1.25) }
    /// `visibleScale` llega con retraso: con pulsaciones rápidas manda el zoom ya pedido.
    private var currentScale: CGFloat { if case .scale(let scale) = zoom { scale } else { visibleScale } }
    func setScale(_ scale: CGFloat) {
        zoom = .scale(min(max(scale, Self.zoomRange.lowerBound), Self.zoomRange.upperBound))
    }
}
