import Foundation
import PDFEngine
import os

/// Cambios sin guardar de un documento, en la carpeta privada de la app.
struct RecoveryStore: Sendable {
    /// De dónde viene el documento, para seguir como antes al recuperarlo.
    struct Origin: Codable, Equatable {
        /// Carpeta del original; nil si ya no importa.
        var folder: String?
        /// Creado en la app: no tiene original.
        var isNew: Bool
    }

    let folder: URL

    /// En el Mac, `Application Support` es de todas las apps: va dentro de la carpeta de esta.
    static let standard: RecoveryStore = {
        #if os(macOS)
        let own = URL.applicationSupportDirectory.appendingPathComponent("PDF Simple", isDirectory: true)
        #else
        let own = URL.applicationSupportDirectory
        #endif
        return RecoveryStore(folder: own.appendingPathComponent("Recuperación", isDirectory: true))
    }()

    private static let originName = ".origen.json"
    private var new: URL { folder.appendingPathExtension("nueva") }

    /// Sustituye lo que hubiera. El archivo conserva el nombre del original.
    func save(_ data: Data, name: String, origin: Origin = Origin(folder: nil, isNew: false)) throws {
        let files = FileManager.default
        try? files.removeItem(at: new)
        // Solo para este usuario: es el contenido de sus documentos.
        try files.createDirectory(at: new, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: new.appendingPathComponent(name))
        // Se escribe lo último: si está, lo demás está completo.
        try JSONEncoder().encode(origin).write(to: new.appendingPathComponent(Self.originName))
        try? files.removeItem(at: folder)
        try files.moveItem(at: new, to: folder)
    }

    func load() -> (data: Data, url: URL, isNew: Bool)? {
        // La app pudo cerrarse justo entre quitar la anterior y poner la nueva.
        for place in [folder, new] {
            let origin = (try? Data(contentsOf: place.appendingPathComponent(Self.originName))).flatMap { try? JSONDecoder().decode(Origin.self, from: $0) }
            guard place == folder || origin != nil,
                  let url = try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil, options: []).first(where: { $0.lastPathComponent != Self.originName && $0.lastPathComponent != ".DS_Store" }),
                  let data = try? Data(contentsOf: url) else { continue }
            let original = origin?.folder.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(url.lastPathComponent) }
            return (data, original ?? url, origin?.isNew ?? false)
        }
        return nil
    }

    func clear() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: new)
    }
}

/// Guarda los cambios mientras se trabaja, por si la app se cierra de golpe. Lo usa el Mac, donde nadie avisa antes.
final class RecoveryKeeper: Sendable {
    /// Después de tantos cierres al recuperar lo mismo, no se vuelve a intentar.
    static let maxAttempts = 2
    let store: RecoveryStore
    /// Cambia al borrar: una copia que aún se estaba preparando ya no vale.
    private let turn = OSAllocatedUnfairLock(initialState: 0)
    private let guardFile: Int32
    private var attempts: URL { store.folder.appendingPathExtension("intentos") }

    /// nil si otra ventana de la app, en otro proceso, ya usa la carpeta: sus cambios no están perdidos.
    init?(store: RecoveryStore) {
        let parent = store.folder.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = open(store.folder.appendingPathExtension("bloqueo").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard file >= 0 else { return nil }
        // El sistema lo suelta solo, también si la app se cierra de golpe.
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else { close(file); return nil }
        self.store = store
        guardFile = file
    }
    deinit { close(guardFile) }

    var ticket: Int { turn.withLock { $0 } }

    /// Devuelve si se ha guardado.
    func save(_ data: Data, name: String, origin: RecoveryStore.Origin, ticket: Int) -> Bool {
        turn.withLock { now in now == ticket && (try? store.save(data, name: name, origin: origin)) != nil }
    }

    func clear() {
        turn.withLock { now in
            now += 1
            store.clear()
            try? FileManager.default.removeItem(at: attempts)
        }
    }

    enum Found { case none, changes(data: Data, url: URL, isNew: Bool), setAside(URL) }

    /// Lo que quedó sin guardar. Si ya ha cerrado la app varias veces, se aparta para que se pueda volver a usar.
    func find() -> Found {
        guard let (data, url, isNew) = store.load() else { return .none }
        let tries = (try? String(contentsOf: attempts, encoding: .utf8)).flatMap { Int($0) } ?? 0
        if tries >= Self.maxAttempts { return setAside().map(Found.setAside) ?? .none }
        try? String(tries + 1).write(to: attempts, atomically: true, encoding: .utf8)
        return .changes(data: data, url: url, isNew: isNew)
    }

    /// Se ha podido abrir y usar.
    func confirm() { try? FileManager.default.removeItem(at: attempts) }

    /// Deja el archivo en una carpeta que ya no se toca. Devuelve dónde.
    func setAside() -> URL? {
        guard let (data, url, _) = store.load(),
              let place = try? CopyWriter.makeFolder(named: L("Cambios sin abrir"), in: store.folder.deletingLastPathComponent()) else { return nil }
        let file = place.appendingPathComponent(url.lastPathComponent)
        guard (try? data.write(to: file)) != nil else { return nil }
        clear()
        return file
    }
}
