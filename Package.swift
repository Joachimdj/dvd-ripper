// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DVDRipper",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "DVDRipper", targets: ["DVDRipper"]),
        .executable(name: "dvdtool", targets: ["dvdtool"]),
    ],
    targets: [
        .target(name: "DVDKit"),
        .executableTarget(name: "DVDRipper", dependencies: ["DVDKit"]),
        .executableTarget(name: "dvdtool", dependencies: ["DVDKit"]),
    ]
)
