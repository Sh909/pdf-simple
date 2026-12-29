import CoreGraphics
import CQPDF
import Foundation

extension PDFEngine {
    /// PDF sin protección con solo esas páginas y sus marcas y campos ya dibujados. Es para el sistema de impresión: no se guarda.
    public nonisolated func forPrinting(pages: [Int]) async throws -> Data {
        guard allowsPrinting else { throw PDFError.export("El autor no permite imprimir.") }
        let source = try await PDFEngine(data: try await export(pages: pages), password: password)
        let result = try await Task.detached(priority: .userInitiated) {
            try source.output { bytes, count, password, out, size, error, capacity in cq_flatten(bytes, count, password, out, size, error, capacity) }
        }.value
        guard let check = try? await PDFEngine(data: result), check.pageSizes == source.pageSizes,
              // Lo que imprime es el sistema: también tiene que saber abrirlo.
              CGDataProvider(data: result as CFData).flatMap(CGPDFDocument.init)?.numberOfPages == pages.count
        else { throw PDFError.export("La copia no ha superado la comprobación.") }
        return result
    }
}
