// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LidAwake",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "LidAwakeCore", targets: ["LidAwakeCore"]),
        .library(name: "LidAwakeSystem", targets: ["LidAwakeSystem"]),
        .executable(name: "LidAwake", targets: ["LidAwake"]),
        .executable(name: "lidawake-helper", targets: ["LidAwakeHelper"]),
    ],
    targets: [
        // 纯逻辑：策略、状态机、协议、菜单文本。不依赖系统框架。
        .target(name: "LidAwakeCore"),
        // 系统访问：IOKit 电源读取、pmset 执行器、LaunchAgent、内外屏行为。
        .target(name: "LidAwakeSystem", dependencies: ["LidAwakeCore"]),
        // 特权助手的服务端逻辑（可被集成测试直接驱动）。
        .target(name: "LidAwakeHelperKit", dependencies: ["LidAwakeCore", "LidAwakeSystem"]),
        // 菜单栏应用。
        .executableTarget(name: "LidAwake", dependencies: ["LidAwakeCore", "LidAwakeSystem"]),
        // 特权助手可执行文件（launchd LaunchDaemon）。
        .executableTarget(name: "LidAwakeHelper", dependencies: ["LidAwakeHelperKit", "LidAwakeCore", "LidAwakeSystem"]),
        .testTarget(name: "LidAwakeCoreTests", dependencies: ["LidAwakeCore"]),
        .testTarget(name: "LidAwakeSystemTests", dependencies: ["LidAwakeCore", "LidAwakeSystem"]),
        .testTarget(name: "LidAwakeHelperKitTests", dependencies: ["LidAwakeHelperKit", "LidAwakeCore", "LidAwakeSystem"]),
    ]
)
