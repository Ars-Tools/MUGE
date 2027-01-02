// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "MUGE",
    platforms: [
        .macOS(.v26),
        .macCatalyst(.v26),
        .iOS(.v26),
        .tvOS(.v26),
    ],
    products: [
        .library(name: "MUGE.Viewport", targets: ["Viewport"]),
        .library(
            name: "MUGE.Artwork",
            targets: ["Artwork"]
        ),
        .library(
            name: "MUGE.CIArtwork",
            targets: ["CIArtwork", "AVArtwork", "CGArtwork"]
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
        .package(url: "https://github.com/ars-tools/muce", branch: "release"),
        .package(url: "https://github.com/Ars-Tools/fcikernel", from: .init(0, 0, 1)),
    ],
    targets: [
        .target(
            name: "Viewport",
            dependencies: [
                .product(name: "MUCE.Chrono", package: "muce"),
            ],
            path: "Viewport/Sources"
        ),
        .testTarget(name: "ViewportTests", dependencies: ["Viewport"], path: "Viewport/Tests"),
        .executableTarget(
            name: "Artwork-Preview",
            dependencies: [
                "Artwork", "AVArtwork", "CIArtwork", "CGArtwork", "Procedural", "Design", "Figure",
                .product(name: "MUCE.Signal", package: "muce"),
            ],
            path: "Artwork/Preview"
        ),
        .target(
            name: "Artwork",
            dependencies: [
                "Viewport",
                .product(name: "MUCE.Signal", package: "muce"),
            ],
            path: "Artwork/Sources",
            resources: [.process("Blit.metal")]
        ),
        .target(
            name: "AVArtwork",
            dependencies: [
                "Artwork", "CIArtwork",
                .product(name: "MUCE.Signal", package: "muce"),
            ],
            path: "AVArtwork/Sources"
        ),
        .target(
            name: "CIArtwork",
            dependencies: [
                "Artwork",
                .product(name: "MUCE.Signal", package: "muce"),
            ],
            path: "CIArtwork/Sources",
            plugins: [.plugin(name: "ci.metal", package: "fcikernel")]
        ),
        .target(
            name: "CGArtwork",
            dependencies: [
                "Artwork", "CIArtwork",
                .product(name: "MUCE.Signal", package: "muce"),
            ],
            path: "CGArtwork/Sources"
        ),
        .target(
            name: "Figure",
            dependencies: [
                "Artwork",
                .product(name: "MUCE.Signal", package: "muce"),
            ],
            path: "Figure/Sources"
        ),
        .testTarget(
            name: "FigureTest",
            dependencies: ["Figure"],
            path: "Figure/Tests"
        ),
        .target(
            name: "Design",
            dependencies: [
                "Artwork",
                .product(name: "MUCE.Signal", package: "muce"),
            ],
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
            dependencies: [
                "Artwork",
                "Viewport",
                .product(name: "MUCE.Signal", package: "muce"),
            ],
            path: "Procedural/Sources"
        ),
        .testTarget(
            name: "ProceduralTests",
            dependencies: [
                "Procedural",
                "Artwork",
                "Viewport",
                .product(name: "MUCE.Signal", package: "muce"),
            ],
            path: "Procedural/Tests"
        ),
        .target(
            name: "Visualisation",
            dependencies: [
                "Artwork",
                .product(name: "MUCE.Signal", package: "muce"),
            ],
            path: "Visualisation/Sources"
        )
    ]
)
