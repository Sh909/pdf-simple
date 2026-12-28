import CPDFium
import Foundation

public enum Phase0Error: Error { case open(UInt), page, object, font, edit(String), save }

/// Envoltorio mínimo sobre PDFium. Uso desde un solo hilo.
public final class Doc {
    private let buffer: UnsafeMutableRawPointer
    let doc: FPDF_DOCUMENT
    nonisolated(unsafe) private static var ready = false

    public init(_ data: Data) throws {
        if !Self.ready { FPDF_InitLibrary(); Self.ready = true }
        buffer = .allocate(byteCount: max(data.count, 1), alignment: 16)
        data.copyBytes(to: UnsafeMutableRawBufferPointer(start: buffer, count: data.count))
        guard let d = FPDF_LoadMemDocument64(buffer, data.count, nil) else {
            buffer.deallocate()
            throw Phase0Error.open(UInt(FPDF_GetLastError()))
        }
        doc = d
    }
    deinit { FPDF_CloseDocument(doc); buffer.deallocate() }

    public var pageCount: Int { Int(FPDF_GetPageCount(doc)) }
    public func deletePage(_ i: Int) { FPDFPage_Delete(doc, Int32(i)) }

    public func edit(page i: Int, _ body: (Page) throws -> Void) throws {
        guard let p = FPDF_LoadPage(doc, Int32(i)) else { throw Phase0Error.page }
        defer { FPDF_ClosePage(p) }
        try body(Page(doc: doc, page: p))
        guard FPDFPage_GenerateContent(p) != 0 else { throw Phase0Error.edit("GenerateContent") }
    }

    public func serialized() throws -> Data {
        struct Writer { var base: FPDF_FILEWRITE; var sink: UnsafeMutableRawPointer }
        let out = NSMutableData()
        var w = Writer(
            base: FPDF_FILEWRITE(version: 1, WriteBlock: { me, data, size in
                guard let me, let data else { return 0 }
                let sink = UnsafeMutableRawPointer(me).assumingMemoryBound(to: Writer.self).pointee.sink
                Unmanaged<NSMutableData>.fromOpaque(sink).takeUnretainedValue().append(data, length: Int(size))
                return 1
            }),
            sink: Unmanaged.passUnretained(out).toOpaque())
        let ok = withUnsafeMutablePointer(to: &w) { p in
            FPDF_SaveAsCopy(doc, UnsafeMutableRawPointer(p).assumingMemoryBound(to: FPDF_FILEWRITE.self),
                            FPDF_DWORD(FPDF_NO_INCREMENTAL))
        }
        guard ok != 0 else { throw Phase0Error.save }
        return out as Data
    }
}

public struct Page {
    let doc: FPDF_DOCUMENT
    let page: FPDF_PAGE

    public var objects: [FPDF_PAGEOBJECT] {
        (0..<max(0, FPDFPage_CountObjects(page))).compactMap { FPDFPage_GetObject(page, $0) }
    }
    public var texts: [FPDF_PAGEOBJECT] { objects.filter { FPDFPageObj_GetType($0) == FPDF_PAGEOBJ_TEXT } }
    public var images: [FPDF_PAGEOBJECT] { objects.filter { FPDFPageObj_GetType($0) == FPDF_PAGEOBJ_IMAGE } }
    public var forms: [FPDF_PAGEOBJECT] { objects.filter { FPDFPageObj_GetType($0) == FPDF_PAGEOBJ_FORM } }

    public func string(_ o: FPDF_PAGEOBJECT) -> String {
        let tp = FPDFText_LoadPage(page)
        defer { FPDFText_ClosePage(tp) }
        let bytes = FPDFTextObj_GetText(o, tp, nil, 0)
        guard bytes > 2 else { return "" }
        var buf = [UInt16](repeating: 0, count: Int(bytes) / 2)
        _ = FPDFTextObj_GetText(o, tp, &buf, bytes)
        return String(decoding: buf.dropLast(), as: UTF16.self)
    }

    public func remove(_ o: FPDF_PAGEOBJECT) throws {
        guard FPDFPage_RemoveObject(page, o) != 0 else { throw Phase0Error.edit("RemoveObject") }
        FPDFPageObj_Destroy(o)
    }

    public func setText(_ o: FPDF_PAGEOBJECT, _ s: String) throws {
        let u = Array(s.utf16) + [0]
        guard FPDFText_SetText(o, u) != 0 else { throw Phase0Error.edit("SetText") }
    }

    /// Sustituye un texto por otro con una fuente TrueType completa, conservando matriz, color, tamaño y capa.
    public func replaceText(_ old: FPDF_PAGEOBJECT, _ s: String, font: Data) throws {
        guard let idx = objects.firstIndex(of: old) else { throw Phase0Error.object }
        var size: Float = 0
        FPDFTextObj_GetFontSize(old, &size)
        let f = font.withUnsafeBytes {
            FPDFText_LoadFont(doc, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(font.count),
                              Int32(FPDF_FONT_TRUETYPE), 1)
        }
        guard let f else { throw Phase0Error.font }
        defer { FPDFFont_Close(f) }
        guard let new = FPDFPageObj_CreateTextObj(doc, f, size) else { throw Phase0Error.object }
        try setText(new, s)
        var m = FS_MATRIX()
        FPDFPageObj_GetMatrix(old, &m)
        FPDFPageObj_SetMatrix(new, &m)
        var (r, g, b, a): (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 255)
        FPDFPageObj_GetFillColor(old, &r, &g, &b, &a)
        FPDFPageObj_SetFillColor(new, r, g, b, a)
        try remove(old)
        guard FPDFPage_InsertObjectAtIndex(page, new, idx) != 0 else { throw Phase0Error.edit("Insert") }
    }
}
