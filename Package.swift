// swift-tools-version: 6.0
import PackageDescription

// make-ios-app.sh compila para iPhone y iPad con PDFSIMPLE_SDK=iphoneos o iphonesimulator.
let vendor = "\(Context.packageDirectory)/Vendor", sdk = Context.environment["PDFSIMPLE_SDK"]
let pdfium = sdk.map { "\(vendor)/\($0)/PDFium" } ?? "\(vendor)/PDFium"
let qpdf = sdk.map { "\(vendor)/\($0)/QPDF" } ?? "\(vendor)/QPDF/lib"
let headers = "\(vendor)/QPDF/include"
// En el Mac, make-app.sh sustituye esta ruta por Contents/Frameworks.
let runPath = sdk == nil ? pdfium : "@executable_path/Frameworks"

let package = Package(
    name: "PDFSimple",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(
            name: "CPDFium",
            linkerSettings: [
                .unsafeFlags(["-L\(pdfium)", "-Xlinker", "-rpath", "-Xlinker", runPath]),
                .linkedLibrary("pdfium"),
            ]),
        .target(
            name: "CQPDF",
            cxxSettings: [.unsafeFlags(["-I\(headers)"])],
            linkerSettings: [
                .unsafeFlags(["-L\(qpdf)"]),
                .linkedLibrary("qpdf"), .linkedLibrary("jpeg"), .linkedLibrary("z"), .linkedLibrary("c++"),
            ]),
        .target(name: "PDFEngine", dependencies: ["CPDFium", "CQPDF"]),
        .executableTarget(name: "PDFSimple", dependencies: ["PDFEngine"]),
        .testTarget(name: "PDFSimpleTests", dependencies: ["PDFSimple", "PDFEngine"]),
    ] + (sdk == nil ? [
        // Prueba técnica de la fase 0. Su código pasará a PDFEngine en las fases 2 a 6. Solo en el Mac.
        .target(name: "Phase0", dependencies: ["CPDFium", "CQPDF"]),
        .testTarget(name: "Phase0Tests", dependencies: ["Phase0"]),
    ] : []),
    cxxLanguageStandard: .cxx20
)
