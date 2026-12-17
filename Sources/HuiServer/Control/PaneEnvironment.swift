import Foundation

public enum PaneEnvironment {
    /// huid がペインのシェルに入れる環境変数。huictl が自分のペインを知るのに読む
    public static let paneKey = "HUI_PANE"

    public static func pane(in environment: [String: String]) -> UUID? {
        environment[paneKey].flatMap { UUID(uuidString: $0) }
    }
}
