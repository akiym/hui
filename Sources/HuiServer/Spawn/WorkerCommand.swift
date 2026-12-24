import Foundation

/// ワーカーのペインで動かすコマンド
public enum WorkerCommand {
    /// GUI アプリの PATH には sbxwrap も sbx も無いので、利用者のログインシェルに PATH を組ませてから動かす。
    /// シェルは exec で sbxwrap に置き換える。残すと、sbxwrap が終わった後のペインが sandbox の外のシェルになり、
    /// ワーカーに宛てた入力がホストで実行されてしまう
    public static func argv(for request: SpawnRequest, shell: String) -> [String] {
        // 既に sandbox のある場所でだけ動く。確認を出している間に消えていたら、作り直さずに失敗させる
        var arguments = [request.agent, "--existing"]
        if let worktree = request.worktree { arguments += ["--worktree", worktree] }
        // -- より後ろはそのまま agent に渡る。`-` で始まるプロンプトも sbxwrap や agent のオプションとして読まれない
        arguments += ["--", request.prompt]

        switch (shell as NSString).lastPathComponent {
        case "fish":
            return [shell, "-l", "-i", "-c", "exec sbxwrap $argv"] + arguments
        case "zsh", "bash":
            return [shell, "-l", "-i", "-c", #"exec sbxwrap "$@""#, "sbxwrap"] + arguments
        default:
            // 引数の渡し方を知らないシェルに、プロンプトをコマンドとして読ませない
            return ["/bin/zsh", "-l", "-i", "-c", #"exec sbxwrap "$@""#, "sbxwrap"] + arguments
        }
    }
}
