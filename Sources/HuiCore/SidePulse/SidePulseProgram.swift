import Foundation

public enum SidePulseProgram {
    /// brightness は 1...100 の百分率。100 なら brightness 行を付けない
    public static func text(for state: AgentState, brightness: Int) -> String {
        var text = ""
        if brightness != 100 {
            text += "brightness \(Int((Double(brightness) / 100 * 255).rounded()))\n"
        }
        // 色はサイドバーの StateIcon(.red / .teal)と同じに見えるよう LED の実機で合わせた値。画面上の RGB をそのまま書くと発色が違う
        switch state {
        case .blocked:
            text += "off\n#AA0000 1.6s pulse\nrepeat\n"
        case .done:
            text += "#30A0FF 320ms cosine\n"
        // 作業中も消灯。光り出したことで気付く使い方なので、常時光っていると邪魔になる
        case .working, .idle, .unknown:
            text += "off 320ms cosine\n"
        }
        return text
    }
}
