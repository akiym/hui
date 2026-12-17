import SwiftUI

/// 出た瞬間にフォーカスを持つ 1 行の名前欄。Enter / フォーカス喪失で onCommit(前後の空白を除いた文字列)、Escape で onCancel。
/// Enter / Escape で閉じたときだけ、その後で onKeyExit。フォーカス喪失では移った先をそのままにするため呼ばない
struct InlineNameField: View {
    let initial: String
    let placeholder: String
    let onCommit: (String) -> Void
    let onCancel: () -> Void
    let onKeyExit: () -> Void

    @State private var text: String
    @FocusState private var focused: Bool
    // Enter / Escape のあとにフォーカスが外れても、もう一度 commit しないようにする
    @State private var done = false

    init(
        initial: String, placeholder: String = "",
        onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void, onKeyExit: @escaping () -> Void = {}
    ) {
        self.initial = initial
        self.placeholder = placeholder
        self.onCommit = onCommit
        self.onCancel = onCancel
        self.onKeyExit = onKeyExit
        _text = State(initialValue: initial)
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .fontWeight(.bold)
            .lineLimit(1)
            .focused($focused)
            .onAppear {
                focused = true
                // 右クリックのメニューが閉じきる前だと最初のフォーカスが効かないことがあるので、次の runloop でもう一度立てる
                DispatchQueue.main.async { focused = true }
            }
            .onSubmit {
                commit()
                exitByKey()
            }
            .onExitCommand {
                cancel()
                exitByKey()
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
    }

    private func commit() {
        guard !done else { return }
        done = true
        onCommit(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func cancel() {
        guard !done else { return }
        done = true
        onCancel()
    }

    // Enter / Escape の処理の最中に first responder を移すと、名前欄の編集の終了処理と入れ子になるので抜けてから呼ぶ
    private func exitByKey() {
        DispatchQueue.main.async { onKeyExit() }
    }
}
