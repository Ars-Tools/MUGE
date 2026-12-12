// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "MUGE",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
        .tvOS(.v26),
    ],
    products: [
        .library(
            name: "MUGE.Artwork",
            targets: ["Artwork", "AVArtwork", "CIArtwork", "CGArtwork"]
        ),
        .library(
            name: "MUGE.Procedural",
            targets: ["Procedural"]
        ),
        .library(
            name: "MUGE.Design",
            targets: ["Design"]
        ),
        .library(
            name: "MUGE.Figure",
            targets: ["Figure"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/Ars-Tools/fcikernel", from: .init(0, 0, 1))
    ],
    targets: [
        .executableTarget(
            name: "Artwork-Preview",
            dependencies: ["Artwork", "AVArtwork", "CIArtwork", "CGArtwork", "Procedural", "Design", "Figure"],
            path: "Artwork/Preview"
        ),
        .target(
            name: "Artwork",
            path: "Artwork/Sources",
            resources: [.process("Blit.metal")]
        ),
        .target(
            name: "AVArtwork",
            dependencies: ["Artwork", "CIArtwork"],
            path: "AVArtwork/Sources"
        ),
        .target(
            name: "CIArtwork",
            dependencies: ["Artwork"],
            path: "CIArtwork/Sources",
            plugins: [.plugin(name: "ci.metal", package: "fcikernel")]
        ),
        .target(
            name: "CGArtwork",
            dependencies: ["Artwork", "CIArtwork"],
            path: "CGArtwork/Sources"
        ),
        .target(
            name: "Figure",
            dependencies: ["Artwork"],
            path: "Figure/Sources"
        ),
        .testTarget(
            name: "FigureTest",
            dependencies: ["Figure"],
            path: "Figure/Tests"
        ),
        .target(
            name: "Design",
            dependencies: ["Artwork"],
            path: "Design/Sources",
            cSettings: [
                .define("ACCELERATE_NEW_LAPACK"),
                .define("ACCELERATE_LAPACK_ILP64")
            ]
        ),
        .testTarget(
            name: "DesignTest",
            dependencies: ["Design"],
            path: "Design/Tests"
        ),
        .target(
            name: "Procedural",
            dependencies: ["Artwork"],
            path: "Procedural/Sources"
        ),
        .target(
            name: "Visualisation",
            dependencies: ["Artwork"],
            path: "Visualisation/Sources"
        )
    ]
)
