// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ComicReader",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "ComicReaderCore", targets: ["ComicReaderCore"]),
        .executable(name: "comicreader", targets: ["ComicReaderApp"]),
        .executable(name: "comicserver", targets: ["ComicServerApp"]),
        .executable(name: "paneldump", targets: ["paneldump"]),
    ],
    targets: [
        .target(name: "ComicReaderCore", path: "Sources/ComicReaderCore"),
        .executableTarget(
            name: "ComicReaderApp",
            dependencies: ["ComicReaderCore"],
            path: "Sources/ComicReaderApp"
        ),
        .executableTarget(
            name: "ComicServerApp",
            dependencies: ["ComicReaderCore"],
            path: "Sources/ComicServerApp"
        ),
        .executableTarget(
            name: "paneldump",
            dependencies: ["ComicReaderCore"],
            path: "Sources/paneldump"
        ),
    ]
)
