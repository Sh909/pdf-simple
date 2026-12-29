import CoreGraphics
import CQPDF
import Foundation

extension PDFEngine {
    /// Dibuja otra vez un texto, una imagen o una anotación, un poco desplazado. Devuelve también la copia.
    public nonisolated func duplicating(_ element: PageElement, page: Int) async throws -> (engine: PDFEngine, element: PageElement) {
        guard element.isEditable, pageSizes.indices.contains(page) else { throw PDFError.edit("No se puede duplicar.") }
        let box = element.bounds, frame = CGRect(origin: .zero, size: pageSizes[page]), toPage = try await viewToPage(page: page)
        let isText = if case .text = element.kind { true } else { false }
        // Media línea más abajo: a una línea entera caería justo sobre la siguiente.
        let half = isText ? max(6, min(box.width, box.height) / 2) : 12
        let all = [(12, half), (12, -half), (-12, half), (-12, -half)].map { CGVector(dx: $0.0, dy: $0.1) }
            + (isText ? [0.8, -0.8, 1.6, -1.6].map { CGVector(dx: 12, dy: half * $0) } : [])
        let inside = all.filter { frame.contains(box.offsetBy(dx: $0.dx, dy: $0.dy)) }
        for offset in inside.isEmpty ? Array(all.prefix(1)) : inside {
            let shift = CGVector(dx: offset.dx * toPage.a + offset.dy * toPage.c, dy: offset.dx * toPage.b + offset.dy * toPage.d)
            let engine = switch element.kind {
            case .text: try await copyingText(element, page: page, offset: offset, shift: shift)
            case .image: try await copyingImage(element, page: page, offset: offset, shift: shift)
            case .annotation: try await copyingAnnotation(element, page: page, shift: shift)
            case .group: throw PDFError.edit("No se puede duplicar.")
            }
            let found = try await engine.elements(page: page), target = box.offsetBy(dx: offset.dx, dy: offset.dy)
            let copy = switch element.kind {
            // Si ha caído en la misma línea que otro texto, no se podría mover sola: se prueba en otro sitio.
            case .text: found.items.first { $0.kind == element.kind && $0.objects.allSatisfy { $0 >= found.textCount - element.objects.count } }
            case .image: found.lastImage
            case .annotation, .group: found.lastAnnotation
            }
            // Lo que se sale de la página se da recortado, y su centro no sirve para comparar.
            let isWhole = frame.insetBy(dx: 1, dy: 1).contains(box) && frame.contains(target)
            if let copy, copy.kind == element.kind, !isWhole || hypot(copy.bounds.midX - target.midX, copy.bounds.midY - target.midY) < 1.5 { return (engine, copy) }
        }
        throw PDFError.edit("No hay sitio para la copia.")
    }

    private nonisolated func copyingText(_ element: PageElement, page: Int, offset: CGVector, shift: CGVector) async throws -> PDFEngine {
        let before = try await scan(page: page), wanted = Set(element.objects)
        // En el orden en que se dibujan.
        let line = before.texts.filter { wanted.contains($0.index) }.sorted { $0.index < $1.index }
        guard line.count == wanted.count else { throw PDFError.edit("La línea ya no está en la página.") }
        let indexes = line.map { Int32($0.index) }
        let matrices = line.flatMap { Self.values($0.matrix.concatenating(CGAffineTransform(translationX: shift.dx, y: shift.dy))) }
        let result = try await changed { engine in
            try engine.output { bytes, size, password, out, outSize, error, capacity in
                cq_copy_text(bytes, size, password, Int32(page), indexes, matrices, indexes.count, Int32(before.texts.count), Int32(before.images.count),
                             out, outSize, error, capacity)
            }
        }
        let after = try await result.scan(page: page)
        guard after.images == before.images, after.texts.count == before.texts.count + line.count,
              zip(after.texts, before.texts).allSatisfy({ $0.bounds == $1.bounds && $0.color == $1.color }),
              zip(after.texts.suffix(line.count), line).allSatisfy({ new, old in
                  Self.isClose(new.bounds, old.bounds.offsetBy(dx: offset.dx, dy: offset.dy), max(0.5, 0.05 * old.size)) && new.color == old.color && new.font.name == old.font.name
              })
        else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        return result
    }

    private nonisolated func copyingImage(_ element: PageElement, page: Int, offset: CGVector, shift: CGVector) async throws -> PDFEngine {
        let before = try await scan(page: page)
        guard let index = element.objects.first, before.images.indices.contains(index) else { throw PDFError.edit("La imagen ya no está en la página.") }
        let matrix = [1, 0, 0, 1, Double(shift.dx), Double(shift.dy)]
        let result = try await changed { engine in
            try engine.output { bytes, size, password, out, outSize, error, capacity in
                cq_copy_image(bytes, size, password, Int32(page), Int32(index), matrix, Int32(before.texts.count), Int32(before.images.count), out, outSize, error, capacity)
            }
        }
        let after = try await result.scan(page: page)
        guard after.texts.map(\.bounds) == before.texts.map(\.bounds), Array(after.images.dropLast()) == before.images, let new = after.images.last,
              Self.isClose(new, before.images[index].offsetBy(dx: offset.dx, dy: offset.dy), 1)
        else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        return result
    }

    private nonisolated func copyingAnnotation(_ element: PageElement, page: Int, shift: CGVector) async throws -> PDFEngine {
        guard case .annotation(let annotation) = element.kind, annotation.isMovable else { throw PDFError.edit("Esta anotación no se puede duplicar.") }
        let index = try await position(of: element, page: page), offset = [Double(shift.dx), Double(shift.dy)]
        return try await annotating(page: page, adding: 1) { engine, count in
            try engine.output { bytes, size, password, out, outSize, error, capacity in
                cq_copy_annotation(bytes, size, password, Int32(page), index, count, offset, out, outSize, error, capacity)
            }
        }
    }

    private nonisolated func changed(_ change: @escaping @Sendable (PDFEngine) throws -> Data) async throws -> PDFEngine {
        let data = try await Task.detached(priority: .userInitiated) { [self] in try change(self) }.value
        let result = try await PDFEngine(data: data, password: password)
        guard result.pageSizes == pageSizes else { throw PDFError.edit("El resultado no ha superado la comprobación.") }
        return result
    }

    private static nonisolated func isClose(_ a: CGRect, _ b: CGRect, _ margin: CGFloat) -> Bool {
        abs(a.minX - b.minX) < margin && abs(a.minY - b.minY) < margin && abs(a.maxX - b.maxX) < margin && abs(a.maxY - b.maxY) < margin
    }
}
