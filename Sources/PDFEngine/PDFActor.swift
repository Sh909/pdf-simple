import CPDFium

/// PDFium no es seguro entre hilos: todas sus llamadas pasan por este actor.
@globalActor public actor PDFActor {
    public static let shared = PDFActor()
}

@PDFActor public enum PDFLibrary {
    private static var started = false

    /// Prepara PDFium. Se puede llamar varias veces.
    public static func start() {
        guard !started else { return }
        FPDF_InitLibrary()
        started = true
    }
}
