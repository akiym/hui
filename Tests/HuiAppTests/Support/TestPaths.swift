import Foundation

/// e2e の作業ディレクトリと結合テストの一時ファイル。短い名前にして見失わないようにする
func shortTemporaryDirectory() throws -> URL {
    let url = URL(fileURLWithPath: "/tmp/hui-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct TestSetupError: Error, CustomStringConvertible {
    let description: String
}

private final class TestBundleAnchor {}

/// swift build で出来た実行ファイル(hui、huid、hui-attach)を探す。テストはビルドしないので、無ければ何をすべきかを書いて落とす
func builtExecutable(named name: String) throws -> URL {
    // swiftpm-testing-helper は .xctest を dlopen で読むので allBundles に載らないことがある。
    // Bundle(for:) はクラスの属するイメージから引くので、その場合でも .xctest に辿り着ける
    let bundles = [Bundle(for: TestBundleAnchor.self)] + Bundle.allBundles
    for bundle in bundles where bundle.bundleURL.pathExtension == "xctest" {
        let candidate = bundle.bundleURL.deletingLastPathComponent().appending(path: name)
        if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
    }
    let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let fallback = packageRoot.appending(path: ".build/debug/\(name)")
    guard FileManager.default.isExecutableFile(atPath: fallback.path) else {
        throw TestSetupError(description: "\(name) executable not found; run `swift build` before `swift test`")
    }
    return fallback
}
