// swift-tools-version:6.0
import Foundation
import PackageDescription

// When building with the Command Line Tools (no full Xcode), SwiftPM passes
// the swift-testing frameworks directory as a header search path instead of a
// framework search path; add the correct flags ourselves. On full Xcode
// installs the directory doesn't exist and these settings are omitted.
let cltTestingFrameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let cltTestingExists = FileManager.default.fileExists(
    atPath: cltTestingFrameworks + "/Testing.framework"
)
let testSwiftSettings: [SwiftSetting] = cltTestingExists
    ? [.swiftLanguageMode(.v5), .unsafeFlags(["-F", cltTestingFrameworks])]
    : [.swiftLanguageMode(.v5)]
let cltTestingLibs = "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
let testLinkerSettings: [LinkerSetting] = cltTestingExists
    ? [.unsafeFlags([
        "-F", cltTestingFrameworks,
        "-Xlinker", "-rpath", "-Xlinker", cltTestingFrameworks,
        "-Xlinker", "-rpath", "-Xlinker", cltTestingLibs,
    ])]
    : []

let package = Package(
    name: "TableClone",
    platforms: [
        .macOS(.v15)
    ],
    dependencies: [
        .package(url: "https://github.com/vapor/mysql-nio.git", from: "1.7.0"),
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.21.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.65.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.25.0"),
    ],
    targets: [
        .executableTarget(
            name: "TableClone",
            dependencies: [
                .product(name: "MySQLNIO", package: "mysql-nio"),
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ],
            path: "Sources/TableClone",
            swiftSettings: [
                // The NIO-based drivers predate strict concurrency; the app's
                // own isolation is enforced by actors and @MainActor types.
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "TableCloneTests",
            dependencies: ["TableClone"],
            path: "Tests/TableCloneTests",
            swiftSettings: testSwiftSettings,
            linkerSettings: testLinkerSettings
        ),
    ]
)
