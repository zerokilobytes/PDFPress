// swift-tools-version:5.9
// Open this folder in Xcode to edit and run, or use ./build.sh to make the .app.
import PackageDescription

let package = Package(
    name: "PDFPress",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "PDFPress", path: "Sources/PDFPress"),
    ]
)
