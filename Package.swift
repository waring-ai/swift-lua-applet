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
    platforms: [.macOS(.v15), .iOS(.v26)],
    products: [
        .executable(name: "AppletGallery", targets: ["AppletGallery"]),
        .library(name: "LuaMetal", targets: ["LuaMetal"]),
        .library(name: "Applets", targets: ["Applets"]),
        .library(name: "LuaSandbox", targets: ["LuaSandbox"]),
    ],
    targets: [
        .target(
            name: "CLua",
            sources: [
                "kando_lua.c",
                "lua/lapi.c",
                "lua/lauxlib.c",
                "lua/lbaselib.c",
                "lua/lcode.c",
                "lua/lctype.c",
                "lua/ldebug.c",
                "lua/ldo.c",
                "lua/ldump.c",
                "lua/lfunc.c",
                "lua/lgc.c",
                "lua/llex.c",
                "lua/lmathlib.c",
                "lua/lmem.c",
                "lua/lobject.c",
                "lua/lopcodes.c",
                "lua/lparser.c",
                "lua/lstate.c",
                "lua/lstring.c",
                "lua/lstrlib.c",
                "lua/ltable.c",
                "lua/ltablib.c",
                "lua/ltm.c",
                "lua/lundump.c",
                "lua/lutf8lib.c",
                "lua/lvm.c",
                "lua/lzio.c",
            ],
            cSettings: [
                .headerSearchPath("lua"),
                // Only switches error unwinding to _setjmp/_longjmp, which skip the signal mask.
                .define("LUA_USE_POSIX"),
            ]
        ),
        // Remote consumers can resolve this package without a filesystem dependency.
        .target(
            name: "LuaMetal",
            path: "Packages/lua-metal/Sources/LuaMetal",
            cSettings: [.headerSearchPath("LuaHeaders")],
            linkerSettings: [.linkedFramework("Metal"), .linkedFramework("Foundation")]
        ),
        .target(name: "LuaSandbox", dependencies: ["CLua"]),
        .target(name: "Applets", dependencies: ["LuaSandbox", "LuaMetal"], swiftSettings: appSettings),
        .executableTarget(
            name: "AppletGallery",
            dependencies: ["Applets"],
            path: "Packages/lua-metal",
            exclude: ["Sources", "Tests", "Package.swift", "README.md", "Makefile", "LICENSE-Lua.txt"],
            sources: ["Gallery/Sources"],
            resources: [.copy("Examples"), .copy("Gallery/Applets"), .copy("Gallery/Metal")],
            swiftSettings: appSettings
        ),
        .testTarget(name: "AppletGalleryTests", dependencies: ["AppletGallery"], swiftSettings: appSettings),
        .testTarget(name: "LuaSandboxTests", dependencies: ["LuaSandbox"]),
        .testTarget(name: "AppletsTests", dependencies: ["Applets"], swiftSettings: appSettings),
    ]
)
