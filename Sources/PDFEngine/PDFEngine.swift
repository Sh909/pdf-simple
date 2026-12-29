import CoreGraphics
import CPDFium
import CQPDF
import Foundation

public enum PDFError: Error, Equatable, Sendable {
    case passwordRequired
    case wrongPassword
    case damaged
    case unsupportedSecurity
    case noPages
    case page(Int)
    case export(String)
    case edit(String)
    /// Ninguna fuente disponible tiene todas las letras.
    case missingGlyphs
    /// El archivo elegido no es un PNG o un JPEG válido.
    case unreadableImage
    /// Hay algo en la zona que no se puede quitar por separado.
    case cannotRedact
    /// El grupo no se puede abrir sin que la página se vea distinta.
    case cannotUngroup
    /// El grupo no contiene texto ni imágenes.
    case onlyDrawings
}

/// Imagen ya dibujada. CGImage es inmutable, así que puede cruzar hilos.
public struct RenderedPage: @unchecked Sendable {
    public let image: CGImage
}

/// Un PDF abierto en memoria. Nunca escribe en el archivo de origen.
@PDFActor public final class PDFEngine {
    /// Tamaño de cada página en puntos, con su rotación ya aplicada.
    public nonisolated let pageSizes: [CGSize]
    private nonisolated let handle: Handle
    nonisolated let password: String?
    /// El autor ha restringido la edición (y no se ha abierto con la contraseña de propietario).
    public nonisolated let restrictsEditing: Bool
    /// El autor permite imprimirlo, o se ha abierto con la contraseña de propietario.
    public nonisolated let allowsPrinting: Bool
    /// Contiene alguna firma digital: cualquier cambio la invalida.
    public nonisolated let isSigned: Bool
    /// Se lee de derecha a izquierda: la encuadernación está a la derecha.
    public nonisolated let isRightToLeft: Bool
    public nonisolated var byteCount: Int { handle.storage.size }
    /// Se ha abierto con contraseña.
    public nonisolated var isProtected: Bool { password != nil }
    var document: FPDF_DOCUMENT? { handle.document }
    /// Campos del formulario; se leen la primera vez que hacen falta.
    var knownForm: Form?

    /// Límite por imagen (unos 160 MB) para que un zoom alto no agote la memoria.
    static let maxPixels: CGFloat = 40_000_000
    /// Una página puede declarar cualquier tamaño, y PDFium mide en enteros de 32 bits.
    static let maxSide: CGFloat = 1_000_000_000
    /// Unidades por punto para pedir medidas a PDFium.
    static func precision(for size: CGSize) -> CGFloat { min(100, maxSide / max(size.width, size.height)) }

    public init(data: Data, password: String? = nil) throws {
        PDFLibrary.start()
        let handle = Handle(DocumentStorage(data))
        for candidate in Self.encodings(of: password) where handle.document == nil {
            handle.document = FPDF_LoadMemDocument64(handle.storage.pointer, handle.storage.size, candidate)
        }
        guard let document = handle.document else {
            switch Int32(bitPattern: UInt32(truncatingIfNeeded: FPDF_GetLastError())) {
            case FPDF_ERR_PASSWORD: throw password == nil ? PDFError.passwordRequired : .wrongPassword
            case FPDF_ERR_SECURITY: throw PDFError.unsupportedSecurity
            default: throw PDFError.damaged
            }
        }
        let count = FPDF_GetPageCount(document)
        guard count > 0 else { throw PDFError.noPages }
        pageSizes = (0..<count).map { index in
            var size = FS_SIZEF()
            guard FPDF_GetPageSizeByIndexF(document, index, &size) != 0, size.width > 0, size.height > 0
            else { return CGSize(width: 612, height: 792) }
            return CGSize(width: CGFloat(size.width), height: CGFloat(size.height))
        }
        handle.openForm()
        self.handle = handle
        self.password = password
        // Bit 4 de los permisos: modificar el contenido.
        restrictsEditing = FPDF_GetDocPermissions(document) & 8 == 0
        // Bit 3: imprimir.
        allowsPrinting = FPDF_GetDocPermissions(document) & 4 != 0
        isRightToLeft = Self.readsRightToLeft(document)
        // También hay campos de firma vacíos, que no cuentan.
        isSigned = (0..<max(0, FPDF_GetSignatureCount(document))).contains {
            FPDFSignatureObj_GetContents(FPDF_GetSignatureObject(document, $0), nil, 0) > 0
        }
    }

    /// La contraseña en UTF-8 ; para los PDF antiguos, en Latin-1.
    private nonisolated static func encodings(of password: String?) -> [[CChar]?] {
        guard let password else { return [nil] }
        var all = [password.data(using: .utf8), password.data(using: .isoLatin1)].compactMap { $0 }
        // La forma en la que se guardan las contraseñas modernas (véase CopyOptions).
        let normal = Data(password.precomposedStringWithCompatibilityMapping.utf8)
        if !all.contains(normal) { all.append(normal) }
        return all.map { $0.map { CChar(bitPattern: $0) } + [0] }
    }

    /// PDF nuevo con solo las páginas indicadas y en ese orden, ya comprobado. No bloquea el dibujo de páginas.
    public nonisolated func export(pages: [Int]) async throws -> Data {
        let result = try await Task.detached(priority: .userInitiated) { [self] in try makeCopy(pages: pages) }.value
        guard let check = try? await PDFEngine(data: result, password: password), check.pageSizes == pages.map({ pageSizes[$0] })
        else { throw PDFError.export("La copia no ha superado la comprobación.") }
        return result
    }

    /// Documento nuevo con las páginas de otro al final.
    public nonisolated func appending(_ other: PDFEngine) async throws -> PDFEngine {
        let data = try await Task.detached(priority: .userInitiated) { [self] in
            let bytes = UnsafePointer(other.handle.storage.pointer.assumingMemoryBound(to: UInt8.self)), count = other.handle.storage.size
            return try output { mine, size, password, out, outSize, error, capacity in
                var status: Int32 = 1
                for candidate in Self.encodings(of: other.password) where status != 0 {
                    status = if let candidate { cq_append_pages(mine, size, password, bytes, count, candidate, out, outSize, error, capacity) }
                        else { cq_append_pages(mine, size, password, bytes, count, nil, out, outSize, error, capacity) }
                }
                return status
            }
        }.value
        let result = try await PDFEngine(data: data, password: password)
        guard result.pageSizes == pageSizes + other.pageSizes else { throw PDFError.edit("La unión no ha superado la comprobación.") }
        return result
    }

    /// Documento nuevo con las páginas giradas 90 grados.
    public nonisolated func rotating(pages: [Int], clockwise: Bool) async throws -> PDFEngine {
        guard !pages.isEmpty, Set(pages).count == pages.count, pages.allSatisfy(pageSizes.indices.contains) else { throw PDFError.edit("Lista de páginas no válida.") }
        let list = pages.map(Int32.init)
        let data = try await Task.detached(priority: .userInitiated) { [self] in
            try output { bytes, size, password, out, outSize, error, capacity in
                cq_rotate_pages(bytes, size, password, list, list.count, clockwise ? 90 : -90, out, outSize, error, capacity)
            }
        }.value
        let result = try await PDFEngine(data: data, password: password)
        var expected = pageSizes
        for page in pages { expected[page] = CGSize(width: pageSizes[page].height, height: pageSizes[page].width) }
        guard result.pageSizes == expected else { throw PDFError.edit("El giro no ha superado la comprobación.") }
        return result
    }

    private nonisolated func makeCopy(pages: [Int]) throws -> Data {
        guard !pages.isEmpty, pages.allSatisfy(pageSizes.indices.contains) else { throw PDFError.export("Lista de páginas no válida.") }
        // Sin cambios, la copia es idéntica al original.
        if pages == Array(pageSizes.indices) { return Data(bytes: handle.storage.pointer, count: handle.storage.size) }
        let list = pages.map(Int32.init)
        return try output { bytes, size, password, out, outSize, error, capacity in
            cq_keep_pages(bytes, size, password, list, list.count, out, outSize, error, capacity)
        }
    }

    typealias Bytes = UnsafePointer<UInt8>?
    typealias Message = UnsafeMutablePointer<CChar>?

    /// Llama a qpdf con cada codificación posible de la contraseña.
    nonisolated func withPassword(_ call: (Bytes, Int, UnsafePointer<CChar>?, Message, Int) -> Int32) throws {
        var message = [CChar](repeating: 0, count: 256)
        let bytes = UnsafePointer(handle.storage.pointer.assumingMemoryBound(to: UInt8.self))
        for candidate in Self.encodings(of: password) {
            let status = if let candidate { call(bytes, handle.storage.size, candidate, &message, message.count) }
                else { call(bytes, handle.storage.size, nil, &message, message.count) }
            if status == 0 { return }
        }
        throw PDFError.edit(String(decoding: message.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
    }

    nonisolated func output(_ call: (Bytes, Int, UnsafePointer<CChar>?, UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
                                     UnsafeMutablePointer<Int>, Message, Int) -> Int32) throws -> Data {
        var out: UnsafeMutablePointer<UInt8>?, size = 0
        try withPassword { bytes, count, password, error, capacity in call(bytes, count, password, &out, &size, error, capacity) }
        guard let out else { throw PDFError.edit("qpdf no ha devuelto nada.") }
        return Data(bytesNoCopy: out, count: size, deallocator: .custom { pointer, _ in
            cq_free(pointer.assumingMemoryBound(to: UInt8.self))
        })
    }

    /// Dibuja una página, o solo la parte `area`, en puntos y con el origen arriba. `scale` son píxeles por punto.
    public func render(page index: Int, scale: CGFloat, area: CGRect? = nil) throws -> RenderedPage {
        // Las peticiones canceladas mientras esperaban turno no gastan tiempo.
        try Task.checkCancellation()
        guard pageSizes.indices.contains(index), let page = FPDF_LoadPage(handle.document, Int32(index))
        else { throw PDFError.page(index) }
        defer { FPDF_ClosePage(page) }

        let size = pageSizes[index], area = area ?? CGRect(origin: .zero, size: size)
        let scale = min(scale, (Self.maxPixels / max(1, area.width * area.height)).squareRoot(), 100_000 / max(1, area.width, area.height), Self.maxSide / max(size.width, size.height))
        let width = max(1, Int((area.width * scale).rounded())), height = max(1, Int((area.height * scale).rounded()))
        let left = -Int32((area.minX * scale).rounded()), top = -Int32((area.minY * scale).rounded())
        let fullWidth = max(1, Int32((size.width * scale).rounded())), fullHeight = max(1, Int32((size.height * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            let pixels = context.data,
            let bitmap = FPDFBitmap_CreateEx(Int32(width), Int32(height), Int32(FPDFBitmap_BGRx), pixels,
                                             Int32(context.bytesPerRow))
        else { throw PDFError.page(index) }
        defer { FPDFBitmap_Destroy(bitmap) }
        FPDFBitmap_FillRect(bitmap, 0, 0, Int32(width), Int32(height), 0xFFFF_FFFF)
        FPDF_RenderPageBitmap(bitmap, page, left, top, fullWidth, fullHeight, 0, Int32(FPDF_ANNOT))
        // Los campos de formulario los dibuja aparte otro módulo de PDFium.
        if let form = handle.form {
            FORM_OnAfterLoadPage(page, form)
            FPDF_FFLDraw(form, bitmap, page, left, top, fullWidth, fullHeight, 0, Int32(FPDF_ANNOT))
            FORM_OnBeforeClosePage(page, form)
        }
        guard let image = context.makeImage() else { throw PDFError.page(index) }
        return RenderedPage(image: image)
    }
}

/// Dueño del documento de PDFium y de los bytes que este sigue leyendo mientras está abierto.
/// Solo se usa desde PDFActor; al liberarse, se cierra también allí.
private final class Handle: @unchecked Sendable {
    let storage: DocumentStorage
    var document: FPDF_DOCUMENT?
    /// Solo si el documento tiene formulario. PDFium sigue leyendo `info` mientras está abierto.
    private(set) var form: FPDF_FORMHANDLE?
    private var info: UnsafeMutablePointer<FPDF_FORMFILLINFO>?

    /// Sin funciones de respuesta: el formulario se dibuja, pero PDFium no lo rellena.
    @PDFActor func openForm() {
        guard form == nil, FPDF_GetFormType(document) != FORMTYPE_NONE else { return }
        let info = UnsafeMutablePointer<FPDF_FORMFILLINFO>.allocate(capacity: 1)
        info.initialize(to: FPDF_FORMFILLINFO())
        info.pointee.version = 1
        self.info = info
        form = FPDFDOC_InitFormFillEnvironment(document, info)
        FPDF_SetFormFieldHighlightAlpha(form, 0)
    }

    init(_ storage: DocumentStorage) { self.storage = storage }

    deinit {
        nonisolated(unsafe) let document = document, form = form, info = info
        let storage = storage
        Task { @PDFActor in
            if let form { FPDFDOC_ExitFormFillEnvironment(form) }
            if let document { FPDF_CloseDocument(document) }
            info?.deallocate()
            withExtendedLifetime(storage) {}
        }
    }
}
