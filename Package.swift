// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "iDraftReed",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "iDraftReed", targets: ["iDraftReed"])],
    targets: [.executableTarget(name: "iDraftReed")]
)
