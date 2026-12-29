import CoreGraphics
import CPDFium
import Foundation

/// Adónde lleva un enlace o una entrada del índice.
public enum LinkTarget: Sendable, Hashable {
    /// Página, por su posición en el archivo.
    case page(Int)
    case web(URL)

    /// Solo direcciones que abren el navegador, el correo o el teléfono: un PDF no puede lanzar otra cosa.
    init?(address: String) {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme) ? url.host()?.isEmpty == false : ["mailto", "tel"].contains(scheme) else { return nil }
        self = .web(url)
    }
}

/// Entrada del índice (los marcadores del PDF).
public struct OutlineItem: Sendable, Identifiable {
    public let id: Int
    public let title: String
    /// nil si no lleva a ninguna parte que se pueda abrir.
    public let target: LinkTarget?
    /// nil si no tiene, y no una lista vacía: así lo distinguen las listas de SwiftUI.
    public let children: [OutlineItem]?
}

public struct PageLink: Sendable, Equatable, Identifiable {
    public let id: Int
    /// Recuadros, en puntos de la vista. Un enlace partido entre dos líneas tiene varios.
    public let areas: [CGRect]
    public let target: LinkTarget
}

extension PDFEngine {
    /// Un archivo dañado puede tener un índice sin fin.
    private static let maxOutlineItems = 20_000, maxOutlineDepth = 32

    public func outline() -> [OutlineItem] {
        var seen: Set<OpaquePointer> = []
        func items(under parent: FPDF_BOOKMARK?, depth: Int) -> [OutlineItem] {
            var found: [OutlineItem] = [], next = FPDFBookmark_GetFirstChild(document, parent)
            while let bookmark = next, seen.count < Self.maxOutlineItems, seen.insert(bookmark).inserted {
                let id = seen.count
                let title = Self.string { FPDFBookmark_GetTitle(bookmark, $0, $1) }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let children = depth < Self.maxOutlineDepth ? items(under: bookmark, depth: depth + 1) : []
                let target = target(FPDFBookmark_GetDest(document, bookmark), FPDFBookmark_GetAction(bookmark))
                if !title.isEmpty || !children.isEmpty { found.append(OutlineItem(id: id, title: title, target: target, children: children.isEmpty ? nil : children)) }
                next = FPDFBookmark_GetNextSibling(document, bookmark)
            }
            return found
        }
        return items(under: nil, depth: 0)
    }

    /// Enlaces de la página, y las direcciones escritas en su texto.
    public func links(page index: Int) throws -> [PageLink] {
        try withText(page: index) { page, text in
            let frame = CGRect(origin: .zero, size: pageSizes[index])
            var found: [PageLink] = []
            func add(_ areas: [CGRect], _ target: LinkTarget?) {
                let seen = areas.map { $0.intersection(frame) }.filter { !$0.isNull && $0.width >= 1 && $0.height >= 1 }
                if let target, !seen.isEmpty { found.append(PageLink(id: found.count, areas: seen, target: target)) }
            }
            var position: Int32 = 0, link: FPDF_LINK?
            while FPDFLink_Enumerate(page, &position, &link) != 0 {
                guard let link else { continue }
                var areas = (0..<max(0, FPDFLink_CountQuadPoints(link))).compactMap { i -> CGRect? in
                    var q = FS_QUADPOINTSF()
                    guard FPDFLink_GetQuadPoints(link, i, &q) != 0 else { return nil }
                    let x = [q.x1, q.x2, q.x3, q.x4].map(CGFloat.init), y = [q.y1, q.y2, q.y3, q.y4].map(CGFloat.init)
                    guard let left = x.min(), let right = x.max(), let bottom = y.min(), let top = y.max() else { return nil }
                    return toView(CGRect(x: left, y: bottom, width: right - left, height: top - bottom), page: page, index: index)
                }
                var r = FS_RECTF()
                if areas.isEmpty, FPDFLink_GetAnnotRect(link, &r) != 0 {
                    areas = [toView(CGRect(x: CGFloat(min(r.left, r.right)), y: CGFloat(min(r.top, r.bottom)), width: CGFloat(abs(r.right - r.left)),
                                           height: CGFloat(abs(r.top - r.bottom))), page: page, index: index)]
                }
                add(areas, target(FPDFLink_GetDest(document, link), FPDFLink_GetAction(link)))
            }
            let real = found.flatMap(\.areas)
            guard let written = FPDFLink_LoadWebLinks(text) else { return found }
            defer { FPDFLink_CloseWebLinks(written) }
            for i in 0..<max(0, FPDFLink_CountWebLinks(written)) {
                let areas = (0..<max(0, FPDFLink_CountRects(written, i))).compactMap { k -> CGRect? in
                    var (l, t, r, b) = (0.0, 0.0, 0.0, 0.0)
                    guard FPDFLink_GetRect(written, i, k, &l, &t, &r, &b) != 0 else { return nil }
                    return toView(CGRect(x: l, y: b, width: r - l, height: t - b), page: page, index: index)
                }
                // Si ya hay un enlace encima, manda el que puso el autor.
                guard !areas.contains(where: { area in real.contains { $0.intersects(area) } }) else { continue }
                var letters = [UInt16](repeating: 0, count: Int(max(0, FPDFLink_GetURL(written, i, nil, 0))))
                FPDFLink_GetURL(written, i, &letters, Int32(letters.count))
                add(areas, LinkTarget(address: String(decoding: letters.prefix { $0 != 0 }, as: UTF16.self)))
            }
            return found
        }
    }

    /// El autor indica que se lee de derecha a izquierda, como los libros japoneses.
    static func readsRightToLeft(_ document: FPDF_DOCUMENT) -> Bool {
        var name = [CChar](repeating: 0, count: 16)
        let size = FPDF_VIEWERREF_GetName(document, "Direction", &name, UInt(name.count))
        return size > 0 && size <= name.count && String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) == "R2L"
    }

    private func target(_ destination: FPDF_DEST?, _ action: FPDF_ACTION?) -> LinkTarget? {
        func page(_ destination: FPDF_DEST) -> LinkTarget? {
            let index = Int(FPDFDest_GetDestPageIndex(document, destination))
            return pageSizes.indices.contains(index) ? .page(index) : nil
        }
        if let destination { return page(destination) }
        guard let action else { return nil }
        switch Int32(FPDFAction_GetType(action)) {
        case PDFACTION_GOTO: return FPDFAction_GetDest(document, action).flatMap(page)
        case PDFACTION_URI:
            var bytes = [UInt8](repeating: 0, count: Int(FPDFAction_GetURIPath(document, action, nil, 0)))
            _ = FPDFAction_GetURIPath(document, action, &bytes, UInt(bytes.count))
            return LinkTarget(address: String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self))
        default: return nil
        }
    }

    private static func string(_ read: (UnsafeMutableRawPointer?, UInt) -> UInt) -> String {
        let size = Int(read(nil, 0))
        guard size > 2 else { return "" }
        var letters = [UInt16](repeating: 0, count: size / 2)
        _ = letters.withUnsafeMutableBytes { read($0.baseAddress, UInt($0.count)) }
        return String(decoding: letters.prefix { $0 != 0 }, as: UTF16.self)
    }
}
