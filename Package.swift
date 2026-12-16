// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Reposlet",
  platforms: [.macOS(.v14)],
  dependencies: [
    .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6")
  ],
  targets: [
    .executableTarget(
      name: "Reposlet",
      dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
      path: "Sources",
      swiftSettings: [.swiftLanguageMode(.v5)]
    )
  ]
)
