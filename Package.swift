// swift-tools-version: 6.0
import PackageDescription

let pdfium = "\(Context.packageDirectory)/Vendor/PDFium"
let qpdf = "\(Context.packageDirectory)/Vendor/QPDF"

let package = Package(
    name: "PDFSimple",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CPDFium",
            linkerSettings: [
                // make-app.sh sustituye esta ruta por Contents/Frameworks.
                .unsafeFlags(["-L\(pdfium)", "-Xlinker", "-rpath", "-Xlinker", pdfium]),
                .linkedLibrary("pdfium"),
            ]),
        .target(
            name: "CQPDF",
            cxxSettings: [.unsafeFlags(["-I\(qpdf)/include"])],
            linkerSettings: [
                .unsafeFlags(["-L\(qpdf)/lib"]),
                .linkedLibrary("qpdf"), .linkedLibrary("jpeg"), .linkedLibrary("z"), .linkedLibrary("c++"),
            ]),
        .target(name: "PDFEngine", dependencies: ["CPDFium", "CQPDF"]),
        .executableTarget(name: "PDFSimple", dependencies: ["PDFEngine"]),
        .testTarget(name: "PDFSimpleTests", dependencies: ["PDFSimple", "PDFEngine"]),
        // Prueba técnica de la fase 0. Su código pasará a PDFEngine en las fases 2 a 6.
        .target(name: "Phase0", dependencies: ["CPDFium", "CQPDF"]),
        .testTarget(name: "Phase0Tests", dependencies: ["Phase0"]),
    ],
    cxxLanguageStandard: .cxx20
)
