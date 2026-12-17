// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = [
    .library(name: "HuiCore", targets: ["HuiCore"]),
    .library(name: "HuiServer", targets: ["HuiServer"]),
]
// scripts/build-ghostty-vt.sh の生成物。作業ツリーを Mac と Linux で共有できるよう、.a は <os>-<arch> ごとに分かれている
#if os(macOS)
let vtOS = "Darwin"
#else
let vtOS = "Linux"
#endif
#if arch(arm64)
let vtArch = vtOS == "Darwin" ? "arm64" : "aarch64"
#else
let vtArch = "x86_64"
#endif
let vt = Context.packageDirectory + "/vendor/ghostty-vt/" + vtOS + "-" + vtArch

var targets: [Target] = [
    .target(name: "HuiCore", dependencies: [.product(name: "TOMLDecoder", package: "TOMLDecoder")]),
    .testTarget(name: "HuiCoreTests", dependencies: ["HuiCore"]),
    // ヘッダは C ターゲットの公開ヘッダにする。依存先の -I は伝わらず、explicit module build(macOS の既定)では
    // CGhosttyVT を import する側ごとにヘッダを探し直すため。ヘッダは OS に依らないので build-ghostty-vt.sh が include/ に置く
    .target(
        name: "CGhosttyVT",
        path: "Sources/CGhosttyVT",
        publicHeadersPath: "include",
        linkerSettings: [.unsafeFlags(["-L", vt + "/lib"]), .linkedLibrary("ghostty-vt"), .linkedLibrary("m")]
    ),
    .target(name: "HuiServer", dependencies: ["HuiCore"]),
    // vt は GhosttyKit と同じ依存(hwy・simdutf・wuffs など)を持つので、GhosttyKit をリンクする hui アプリには入れない
    .target(
        name: "HuiDaemon",
        dependencies: ["HuiServer", "HuiCore", "CGhosttyVT"]
    ),
    .executableTarget(name: "huid", dependencies: ["HuiDaemon", "HuiServer", "HuiCore"]),
    .executableTarget(name: "hui-attach", dependencies: ["HuiServer", "HuiCore"]),
    .executableTarget(name: "huictl", dependencies: ["HuiServer", "HuiCore"]),
    // huid は DaemonLauncher のテストが、huictl は e2e テストが子プロセスとして起動するので、テストの前にビルドさせる
    .testTarget(name: "HuiServerTests", dependencies: ["HuiDaemon", "HuiServer", "HuiCore", "huid", "huictl"]),
]

// AppKit と GhosttyKit に依存する実行ターゲットは macOS でしかビルドできないため、Linux では Core とテストだけを対象にする
#if os(macOS)
products.append(.executable(name: "hui", targets: ["hui"]))
targets.append(
    .executableTarget(
        name: "hui",
        dependencies: ["HuiCore", "HuiServer", "GhosttyKit"],
        // アプリアイコンは SwiftPM のリソースにせず、scripts/bundle.sh が actool で Assets.car に焼く
        exclude: ["AppIcon.icon"],
        linkerSettings: [
            .linkedFramework("Carbon"),
            .linkedFramework("Metal"),
            .linkedFramework("MetalKit"),
            .linkedFramework("CoreText"),
            .linkedFramework("QuartzCore"),
            .linkedFramework("UniformTypeIdentifiers"),
            .linkedFramework("UserNotifications"),
            .linkedLibrary("c++"),
        ]
    )
)
targets.append(
    .binaryTarget(name: "GhosttyKit", path: "vendor/GhosttyKit.xcframework")
)
// AppKit 層の結合テストと、ビルド済みの hui を子プロセスで起動する e2e。macOS でだけ回る。
// huid / hui-attach は依存に入れない。実行ファイルを依存にするとテストに -testable.o としてリンクされ、huid が持ち込む
// libghostty-vt が GhosttyKit とシンボルでぶつかる。子プロセスとして使う実行ファイルは swift build(--build-tests)が組む
targets.append(.testTarget(name: "HuiAppTests", dependencies: ["hui", "HuiCore", "HuiServer", "GhosttyKit"]))
#endif

let package = Package(
    name: "hui",
    platforms: [.macOS("27.0")],
    products: products,
    dependencies: [
        .package(url: "https://github.com/dduan/TOMLDecoder", from: "0.4.5")
    ],
    targets: targets
)
