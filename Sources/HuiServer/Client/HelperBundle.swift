import Foundation

/// huid を包む入れ子の app。huid はペインのプログラムの責任プロセスになるので、許可ダイアログなどに
/// 素の実行ファイルではなく名前とアイコンのある app として出るようにする
public enum HelperBundle {
    public static let name = "hui Helper.app"

    /// hui の実行ファイルから huid の場所を決める。hui.app の中では helper の主実行ファイル、
    /// swift build の出力(テストや e2e)では hui の隣
    public static func huid(
        forAppExecutable executable: URL,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL {
        let directory = executable.deletingLastPathComponent()
        let bundled =
            directory.deletingLastPathComponent()
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
            .appendingPathComponent("Contents/MacOS/huid", isDirectory: false)
        if fileExists(bundled.path) { return bundled }
        return directory.appendingPathComponent("huid", isDirectory: false)
    }
}
