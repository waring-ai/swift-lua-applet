// swift-tools-version: 6.2
import PackageDescription

let appSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "swift-lua-applet",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Applets", targets: ["Applets"]),
        .library(name: "LuaSandbox", targets: ["LuaSandbox"]),
    ],
    targets: [
        .target(
            name: "CLua",
            cSettings: [
                .headerSearchPath("lua"),
                // Only switches error unwinding to _setjmp/_longjmp, which skip the signal mask.
                .define("LUA_USE_POSIX"),
            ]
        ),
        .target(name: "LuaSandbox", dependencies: ["CLua"]),
        .target(name: "Applets", dependencies: ["LuaSandbox"], swiftSettings: appSettings),
        .testTarget(name: "LuaSandboxTests", dependencies: ["LuaSandbox"]),
        .testTarget(name: "AppletsTests", dependencies: ["Applets"], swiftSettings: appSettings),
    ]
)
