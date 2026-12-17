import Foundation

/// swift test の前にビルドされた `.build/<config>/<name>` を探す
func builtExecutable(_ name: String, filePath: String = #filePath) -> URL {
    var dir = URL(fileURLWithPath: filePath).deletingLastPathComponent()
    while dir.path != "/" {
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) { break }
        dir = dir.deletingLastPathComponent()
    }
    for config in ["debug", "release"] {
        let url = dir.appendingPathComponent(".build/\(config)/\(name)")
        if FileManager.default.isExecutableFile(atPath: url.path) { return url }
    }
    fatalError("built executable \(name) not found under \(dir.path)/.build")
}
