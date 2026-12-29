#if os(macOS)
import AppKit

/// Páginas de un PDF, una por hoja, tal como las pide el sistema de impresión. Se dibujan como texto y líneas, no como imagen.
final class PrintView: NSView {
    private let pdf: CGPDFDocument

    init?(_ data: Data) {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else { return nil }
        self.pdf = pdf
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }

    /// El papel se puede cambiar en el panel: se consulta cada vez.
    private var paper: NSPrintInfo { NSPrintOperation.current?.printInfo ?? .shared }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: pdf.numberOfPages)
        setFrameSize(NSSize(width: paper.paperSize.width, height: paper.paperSize.height * CGFloat(pdf.numberOfPages)))
        return true
    }

    /// De abajo arriba: la primera página es la más baja.
    override func rectForPage(_ page: Int) -> NSRect {
        let size = paper.paperSize
        return NSRect(x: 0, y: CGFloat(page - 1) * size.height, width: size.width, height: size.height)
    }

    /// Cada hoja se dibuja entera. Si no, el sistema la desplaza hasta la zona imprimible.
    override func locationOfPrintRect(_ rect: NSRect) -> NSPoint { .zero }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for number in 1...pdf.numberOfPages {
            let sheet = rectForPage(number)
            guard sheet.intersects(dirtyRect), let page = pdf.page(at: number) else { continue }
            Self.draw(page, on: sheet, within: paper.imageablePageBounds.offsetBy(dx: sheet.minX, dy: sheet.minY), context)
        }
    }

    /// Centra la página en la hoja sin salirse de la zona imprimible. La reduce si no cabe, pero no la amplía, y gira las apaisadas si el papel está de pie, o al revés.
    static func draw(_ page: CGPDFPage, on sheet: CGRect, within area: CGRect, _ context: CGContext) {
        let box = page.getBoxRect(.cropBox), turn = (Int(page.rotationAngle) % 360 + 360) % 360
        let size = turn % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        guard size.width > 0, size.height > 0 else { return }
        let isSideways = (size.width > size.height) != (area.width > area.height) && size.width != size.height
        let shown = isSideways ? CGSize(width: size.height, height: size.width) : size
        let scale = min(1, area.width / shown.width, area.height / shown.height)
        // La zona imprimible puede no estar centrada en el papel.
        func center(_ middle: CGFloat, _ low: CGFloat, _ high: CGFloat, _ length: CGFloat) -> CGFloat { min(max(middle, low + length / 2), high - length / 2) }
        context.saveGState()
        context.translateBy(x: center(sheet.midX, area.minX, area.maxX, shown.width * scale), y: center(sheet.midY, area.minY, area.maxY, shown.height * scale))
        context.scaleBy(x: scale, y: scale)
        // Los giros del PDF van en el sentido del reloj.
        context.rotate(by: -CGFloat(turn) * .pi / 180 + (isSideways ? .pi / 2 : 0))
        context.translateBy(x: -box.midX, y: -box.midY)
        context.clip(to: box)
        context.drawPDFPage(page)
        context.restoreGState()
    }

    /// `info`: copia de los ajustes de impresión, para no cambiar los de otros trabajos.
    func operation(name: String, info: NSPrintInfo) -> NSPrintOperation {
        info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
        info.horizontalPagination = .clip
        info.verticalPagination = .clip
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        // Papel de pie o apaisado, como la primera página. Se puede cambiar en el panel.
        if let page = pdf.page(at: 1) {
            let box = page.getBoxRect(.cropBox), isTurned = page.rotationAngle % 180 != 0
            info.orientation = (isTurned ? box.height > box.width : box.width > box.height) ? .landscape : .portrait
        }
        let operation = NSPrintOperation(view: self, printInfo: info)
        operation.jobTitle = name
        operation.printPanel.options = [.showsCopies, .showsPageRange, .showsPaperSize, .showsOrientation, .showsPreview]
        return operation
    }
}

extension EditorModel {
    /// Abre el panel de impresión, que deja elegir las páginas. Con `position`, solo esa página o las seleccionadas con ella.
    func printPages(at position: Int? = nil, on window: NSWindow? = nil) async {
        guard let name = document?.name, let data = await dataToPrint(at: position), let view = PrintView(data),
              let window = window ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }), window.attachedSheet == nil
        else { return }
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        view.operation(name: name, info: info).runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
}
#endif
