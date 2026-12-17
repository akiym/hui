import Foundation

public enum FinishedCommand {
    /// 通知が届いたペインに出す Done の行。出さないなら nil。
    /// agent の行(Claude など)や blocked の行は、包んだコマンドの通知で上書きしない。
    /// 見ているペインでも作る。macOS の通知と同じく、次にそのペインを見たときに消える
    public static func doneRow(
        replacing current: AgentInfo?, title: String, failed: Bool, at: Date
    ) -> AgentInfo? {
        if let current {
            // 未読の Done の上に 2 回目の通知が来たら、成否と題名を新しい方にする。
            // agent の Done は summary が無いので巻き込まない
            let watched = current.kind == .other && current.state == .working
            let unreadFinished = current.kind == .other && current.state == .done && current.summary != nil
            if !watched && !unreadFinished { return nil }
        }
        return AgentInfo(kind: .other, state: .done, app: current?.app, since: at, summary: title, failed: failed)
    }
}
