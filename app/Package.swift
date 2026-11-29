// swift-tools-version:5.9
// Proofreader: a Mac app for checking a book's text against its page scans.
// Build the app with ./build.sh (this package only builds the executable).
import PackageDescription

let package = Package(
    name: "Proofreader",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Proofreader", path: "Sources/Proofreader"),
    ]
)
