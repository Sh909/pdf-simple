import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Firma guardada en este dispositivo, solo legible por el usuario.
struct SignatureStore: Sendable {
    let folder: URL
    private var file: URL { folder.appendingPathComponent("firma.png") }

    static let standard = SignatureStore(folder: URL.applicationSupportDirectory.appendingPathComponent("PDF Simple", isDirectory: true))

    var exists: Bool { FileManager.default.fileExists(atPath: file.path) }
    func load() -> Data? { try? Data(contentsOf: file) }
    func save(_ png: Data) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try png.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func delete() { try? FileManager.default.removeItem(at: file) }
}

/// Convierte trazos o una foto en una firma sobre fondo transparente, recortada a la tinta.
enum SignatureImage {
    static let lineWidth: CGFloat = 3

    /// Trazo suave que pasa por los puntos medios.
    static func path(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: first)
        if points.count < 3 { path.addLine(to: CGPoint(x: last.x + 0.01, y: last.y)); return path }
        for (a, b) in zip(points.dropFirst(), points.dropFirst(2)) { path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a) }
        path.addLine(to: last)
        return path
    }

    static func png(strokes: [[CGPoint]], color: CGColor) -> Data? {
        let paths = strokes.filter { !$0.isEmpty }.map(path)
        guard let first = paths.first else { return nil }
        let box = paths.dropFirst().reduce(first.boundingBoxOfPath) { $0.union($1.boundingBoxOfPath) }.insetBy(dx: -lineWidth, dy: -lineWidth)
        let scale = min(4, 2000 / max(box.width, box.height))
        guard let context = context(Int((box.width * scale).rounded(.up)), Int((box.height * scale).rounded(.up))) else { return nil }
        // Los puntos vienen con el origen arriba.
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.setStrokeColor(color)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for path in paths { context.addPath(path); context.strokePath() }
        return context.makeImage().flatMap(encode)
    }

    /// Foto o escaneado de una firma en papel: el papel pasa a ser transparente y la tinta, del color elegido.
    static func png(photo file: Data, color: CGColor) -> Data? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1200] as CFDictionary
        guard let source = CGImageSourceCreateWithData(file as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let context = context(image.width, image.height) else { return nil }
        let width = image.width, height = image.height
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = context.bytesPerRow
        func light(_ x: Int, _ y: Int) -> Double {
            let p = pixels + y * row + x * 4
            return (0.3 * Double(p[0]) + 0.59 * Double(p[1]) + 0.11 * Double(p[2])) / 255
        }
        // La luz no es igual en toda la foto: cada zona se compara con el papel que tiene alrededor.
        let side = max(16, max(width, height) / 24), columns = (width + side - 1) / side, rows = (height + side - 1) / side
        var paper = [Double](repeating: 1, count: columns * rows)
        for r in 0..<rows { for c in 0..<columns {
            var values: [Double] = []
            for y in stride(from: r * side, to: min(height, (r + 1) * side), by: 2) { for x in stride(from: c * side, to: min(width, (c + 1) * side), by: 2) { values.append(light(x, y)) } }
            values.sort()
            paper[r * columns + c] = max(0.2, values[min(values.count - 1, values.count * 9 / 10)])
        } }
        func paperAt(_ x: Int, _ y: Int) -> Double {
            let fx = min(max((Double(x) / Double(side)) - 0.5, 0), Double(columns - 1)), fy = min(max((Double(y) / Double(side)) - 0.5, 0), Double(rows - 1))
            let c = Int(fx), r = Int(fy), c2 = min(c + 1, columns - 1), r2 = min(r + 1, rows - 1), u = fx - Double(c), v = fy - Double(r)
            return (paper[r * columns + c] * (1 - u) + paper[r * columns + c2] * u) * (1 - v) + (paper[r2 * columns + c] * (1 - u) + paper[r2 * columns + c2] * u) * v
        }
        var ink = [Double](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { ink[y * width + x] = max(0, 1 - light(x, y) / paperAt(x, y)) } }
        let strongest = ink.max() ?? 0
        guard strongest > 0.2 else { return nil }
        // Por debajo de `low` es papel, sombra o ruido; a partir de `high`, tinta del todo.
        let low = 0.3 * strongest, high = 0.65 * strongest
        let parts = CGColorSpace(name: CGColorSpace.sRGB).flatMap { color.converted(to: $0, intent: .defaultIntent, options: nil)?.components } ?? [0, 0, 0, 1]
        var (left, right, top, bottom) = (width, -1, height, -1)
        for y in 0..<height { for x in 0..<width {
            let alpha = min(1, max(0, (ink[y * width + x] - low) / (high - low))), p = pixels + y * row + x * 4
            for k in 0..<3 { p[k] = UInt8((Double(parts[k]) * alpha * 255).rounded()) }
            p[3] = UInt8((alpha * 255).rounded())
            if alpha > 0.5 { left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y) }
        } }
        guard right > left, bottom > top else { return nil }
        let box = CGRect(x: left - 4, y: top - 4, width: right - left + 9, height: bottom - top + 9).intersection(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()?.cropping(to: box).flatMap(encode)
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            CGContext(data: nil, width: max(1, width), height: max(1, height), bitsPerComponent: 8, bytesPerRow: 0, space: $0, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
    }

    static func decode(_ png: Data) -> CGImage? {
        CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    private static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// Hoja para dibujar la firma o sacarla de una foto.
struct SignatureSheet: View {
    enum Ink: CaseIterable {
        case black, blue
        var name: String { self == .black ? L("Negro") : L("Azul") }
        var color: CGColor { self == .black ? CGColor(srgbRed: 0.05, green: 0.05, blue: 0.08, alpha: 1) : CGColor(srgbRed: 0.07, green: 0.2, blue: 0.6, alpha: 1) }
    }
    let model: EditorModel
    @ViewState private var strokes: [[CGPoint]] = []
    @ViewState private var isDrawing = false
    @ViewState private var photo: Data?
    @ViewState private var ink = Ink.black
    @ViewState private var saves = true
    @ViewState private var problem: String?
    @ViewState private var padSize = CGSize(width: 460, height: 170)
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Tu firma")).font(.headline)
            pad
            HStack {
                Picker(L("Tinta"), selection: $ink) { ForEach(Ink.allCases, id: \.self) { Text($0.name).tag($0) } }.pickerStyle(.segmented).fixedSize()
                Spacer()
                Button(L("Usar una foto…")) { Task { await choosePhoto() } }
                Button(L("Borrar")) { strokes = []; photo = nil; problem = nil }.disabled(isEmpty)
            }
            Toggle(Platform.keepSignature, isOn: $saves)
            Text(problem ?? L("Es la imagen de tu firma, no una firma digital con certificado.")).font(.callout).foregroundStyle(problem == nil ? .secondary : Color.red)
            HStack {
                Spacer()
                Button(L("Cancelar"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Añadir firma")) { [saves] in
                    guard let png else { return }
                    dismiss()
                    Task { await model.addSignature(png, saving: saves) }
                }
                .keyboardShortcut(.defaultAction).disabled(isEmpty)
            }
        }
        .sheetBody(width: 500)
    }

    private var isEmpty: Bool { strokes.isEmpty && photo == nil }
    private var png: Data? { photo.map { SignatureImage.png(photo: $0, color: ink.color) } ?? SignatureImage.png(strokes: strokes, color: ink.color) }

    private var pad: some View {
        ZStack {
            // Siempre blanco, como el papel.
            RoundedRectangle(cornerRadius: 8).fill(.white)
            Rectangle().fill(Color.gray.opacity(0.4)).frame(height: 1).padding(.horizontal, 30).offset(y: 45)
            if photo != nil {
                if let image = png.flatMap(SignatureImage.decode) { Image(decorative: image, scale: 1).resizable().scaledToFit().padding(12) }
            } else {
                Canvas { context, _ in
                    for stroke in strokes {
                        context.stroke(Path(SignatureImage.path(stroke)), with: .color(Color(cgColor: ink.color)),
                                       style: StrokeStyle(lineWidth: SignatureImage.lineWidth, lineCap: .round, lineJoin: .round))
                    }
                }
                if strokes.isEmpty { Text(Platform.drawingHint).foregroundStyle(.gray) }
            }
        }
        .frame(height: 170)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { padSize = $0 }
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { value in
            guard photo == nil else { return }
            let point = CGPoint(x: min(max(value.location.x, 2), padSize.width - 2), y: min(max(value.location.y, 2), padSize.height - 2))
            if isDrawing { strokes[strokes.count - 1].append(point) } else { strokes.append([point]); isDrawing = true }
        }.onEnded { _ in isDrawing = false })
        .accessibilityElement()
        .accessibilityLabel(L("Zona para dibujar la firma"))
    }

    private func choosePhoto() async {
        guard let data = await Platform.chooseSignaturePhoto() else { return }
        guard SignatureImage.png(photo: data, color: ink.color) != nil else {
            problem = L("No se distingue ninguna firma en esa imagen.")
            return
        }
        problem = nil
        strokes = []
        photo = data
    }
}
