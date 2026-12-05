// swift-tools-version: 6.0
// Pins the OpenAPI generator used by scripts/generate-api-clients.sh.
import PackageDescription

let package = Package(
    name: "OpenAPIGen",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-generator", exact: "1.14.3"),
    ]
)
