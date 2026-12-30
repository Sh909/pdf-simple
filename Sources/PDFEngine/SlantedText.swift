import CoreGraphics
import CPDFium

/// Un tramo de texto inclinado, en coordenadas del PDF. Un rectángulo derecho cubriría también las líneas de al lado y dejaría fuera sus extremos.
struct SlantedRun {
    /// De una letra a la siguiente y de la base hacia arriba, con la longitud del tamaño de la letra.
    let along: CGVector, up: CGVector
    var start: CGPoint, end: CGFloat
    /// La parte del tramo entre dos alturas: abajo izquierda, abajo derecha, arriba derecha y arriba izquierda, según se lee.
    func corners(from low: CGFloat, to high: CGFloat, margin: CGFloat = 0) -> [CGPoint] {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: start.x + x * along.dx + y * up.dx, y: start.y + x * along.dy + y * up.dy) }
        return [at(-margin, low), at(end + margin, low), at(end + margin, high), at(-margin, high)]
    }
    /// Dónde cae un punto: a lo largo de la línea y hacia arriba, en tamaños de letra.
    static func place(of p: CGPoint, from o: CGPoint, _ u: CGVector, _ v: CGVector) -> CGPoint? {
        let d = u.dx * v.dy - u.dy * v.dx, x = p.x - o.x, y = p.y - o.y
        guard abs(d) > 1e-9 else { return nil }
        return CGPoint(x: (x * v.dy - y * v.dx) / d, y: (u.dx * y - u.dy * x) / d)
    }
    static let bottom: CGFloat = -0.25, top: CGFloat = 0.95
}

extension PageLetters {
    /// Separa de unas letras las inclinadas. `rest` es lo demás, en trozos seguidos.
    func slanted(_ range: Range<Int>, in page: FPDF_TEXTPAGE) -> (runs: [SlantedRun], rest: [Range<Int>]) {
        var runs: [SlantedRun] = [], rest: [Range<Int>] = [], open: SlantedRun?
        func close() { if let open { runs.append(open) }; open = nil }
        for place in range {
            let i = source(place)
            // Los espacios que añade PDFium van con lo que tengan delante.
            if open != nil, i < 0 || FPDFText_IsGenerated(page, i) == 1 { continue }
            guard i >= 0, let letter = slantedLetter(i, in: page) else {
                close()
                if let last = rest.last, last.upperBound == place { rest[rest.count - 1] = last.lowerBound..<place + 1 } else { rest.append(place..<place + 1) }
                continue
            }
            if var run = open, abs(run.along.dx - letter.along.dx) + abs(run.along.dy - letter.along.dy) < 0.01 * hypot(run.along.dx, run.along.dy),
               let from = SlantedRun.place(of: letter.start, from: run.start, run.along, run.up), abs(from.y) < 0.1, from.x > -3, from.x < run.end + 3 {
                run.end = max(run.end, from.x + letter.end)
                if from.x < 0 {
                    run.end -= from.x
                    run.start = CGPoint(x: run.start.x + from.x * run.along.dx, y: run.start.y + from.x * run.along.dy)
                }
                open = run
            } else { close(); open = letter }
        }
        close()
        return (runs, rest)
    }

    func slantedLetter(_ i: Int32, in page: FPDF_TEXTPAGE) -> SlantedRun? {
        if !replaced.isEmpty, cells[i] == nil, let object = FPDFText_GetTextObject(page, i), let p = replaced[object], let all = objects[object]?.letters, let first = all.first {
            // Las letras se reparten a lo largo del texto: es una aproximación.
            let line = CGVector(dx: p[1].x - p[0].x, dy: p[1].y - p[0].y), up = CGVector(dx: p[3].x - p[0].x, dy: p[3].y - p[0].y)
            let length = hypot(line.dx, line.dy), height = hypot(up.dx, up.dy), k = CGFloat(i - first.index) / CGFloat(all.count)
            guard length > 0, height > 0, min(abs(line.dx), abs(line.dy)) > 0.0035 * length else { return nil }
            return SlantedRun(along: CGVector(dx: line.dx / length * height, dy: line.dy / length * height), up: up,
                              start: CGPoint(x: p[0].x + k * line.dx + 0.2 * up.dx, y: p[0].y + k * line.dy + 0.2 * up.dy), end: length / CGFloat(all.count) / height)
        }
        var m = FS_MATRIX(), x = 0.0, y = 0.0
        guard cells[i] == nil, FPDFText_IsGenerated(page, i) != 1, FPDFText_GetMatrix(page, i, &m) != 0, FPDFText_GetCharOrigin(page, i, &x, &y) != 0 else { return nil }
        // Menos de un quinto de grado no se nota.
        let length = hypot(m.a, m.b), size = CGFloat(abs(FPDFText_GetFontSize(page, i)))
        guard length > 0, min(abs(m.a), abs(m.b)) > 0.0035 * length, size > 0 else { return nil }
        let along = CGVector(dx: CGFloat(m.a) * size, dy: CGFloat(m.b) * size), up = CGVector(dx: CGFloat(m.c) * size, dy: CGFloat(m.d) * size)
        var (l, r, b, t) = (0.0, 0.0, 0.0, 0.0)
        // La letra acaba tan lejos de su centro como empieza.
        guard FPDFText_GetCharBox(page, i, &l, &r, &b, &t) != 0,
              let middle = SlantedRun.place(of: CGPoint(x: (l + r) / 2, y: (b + t) / 2), from: CGPoint(x: x, y: y), along, up) else { return nil }
        return SlantedRun(along: along, up: up, start: CGPoint(x: x, y: y), end: min(max(2 * middle.x, 0.05), 3))
    }
}
