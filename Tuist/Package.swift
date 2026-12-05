// swift-tools-version: 6.0
import PackageDescription

#if TUIST
import ProjectDescription

let packageSettings = PackageSettings(
    productTypes: [
        "GRDB": .framework,
        "OpenAPIRuntime": .framework,
        "OpenAPIURLSession": .framework,
        "HTTPTypes": .framework,
    ]
)
#endif

let package = Package(
    name: "SongbirdDependencies",
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.0"),
        .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.13.3"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", from: "1.4.0"),
        .package(url: "https://github.com/apple/swift-http-types", from: "1.4.0"),
    ]
)
