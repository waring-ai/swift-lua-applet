// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "lua-metal",
    platforms: [.macOS(.v15)],
    products: [.library(name: "LuaMetal", targets: ["LuaMetal"])],
    targets: [.target(name: "LuaMetal", cSettings: [.headerSearchPath("LuaHeaders")],
                      linkerSettings: [.linkedFramework("Metal"), .linkedFramework("Foundation")])]
)
