// Ghostty v1.4.0 macos/Sources/Ghostty/Surface View/SurfaceView.swift から移植(MIT)
import AppKit
import SwiftUI

/// SwiftUI から SurfaceView を呼ぶための closure 束。SurfaceView が自分のメソッドを詰めて渡す。
struct SearchBarActions {
    var next: () -> Void
    var previous: () -> Void
    var close: () -> Void
    /// 入力欄の Esc(onExitCommand)。
    var escape: () -> Void
    /// 入力欄が @FocusState でフォーカスを得た。
    var focused: () -> Void
}

struct SearchBarView: View {
    @ObservedObject var state: SearchState
    let actions: SearchBarActions
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField("Search", text: $state.needle)
                .textFieldStyle(.plain)
                .frame(width: 180)
                .padding(.leading, 8)
                .padding(.trailing, 50)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.1))
                .cornerRadius(6)
                .focused($isFocused)
                .overlay(alignment: .trailing) {
                    if let text = SearchState.countText(selected: state.selected, total: state.total) {
                        Text(text)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                            .padding(.trailing, 8)
                    }
                }
                .onSubmit { actions.next() }
                .onExitCommand { actions.escape() }
                .onKeyPress(.return, phases: .down) { press in
                    // onSubmit は修飾キー付きの Return も next に回すので、⇧ のときだけここで先に奪う。
                    if press.modifiers.contains(.shift) {
                        actions.previous()
                        return .handled
                    }
                    return .ignored
                }

            Button(action: actions.next) {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(SearchButtonStyle())
            .focusable(false)

            Button(action: actions.previous) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(SearchButtonStyle())
            .focusable(false)

            Button(action: actions.close) {
                Image(systemName: "xmark")
            }
            .buttonStyle(SearchButtonStyle())
            .focusable(false)
        }
        .padding(8)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(radius: 4)
        // 出た直後と端末へ戻った直後は SwiftUI 側の focus 状態が追いついておらず、同期で true にしても効かない
        .onAppear { DispatchQueue.main.async { isFocused = true } }
        .onChange(of: state.focusGeneration) {
            DispatchQueue.main.async { isFocused = true }
        }
        .onChange(of: isFocused) {
            if isFocused { actions.focused() }
        }
    }
}

private struct SearchButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isHovered || configuration.isPressed ? .primary : .secondary)
            .padding(.horizontal, 2)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(backgroundColor(isPressed: configuration.isPressed))
            )
            .onHover { isHovered = $0 }
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        if isPressed {
            return Color.primary.opacity(0.2)
        } else if isHovered {
            return Color.primary.opacity(0.1)
        } else {
            return Color.clear
        }
    }
}

@MainActor
final class SearchBarHostingView: NSHostingView<SearchBarView> {
    weak var owner: SurfaceView?

    init(state: SearchState, actions: SearchBarActions, owner: SurfaceView) {
        self.owner = owner
        super.init(rootView: SearchBarView(state: state, actions: actions))
    }

    required init(rootView: SearchBarView) {
        fatalError("init(rootView:) is not supported")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // 検索バーは SurfaceView の兄弟なので、レスポンダチェーンを辿っても Edit メニューの Find 系は SurfaceView に届かない。
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let owner, owner.responds(to: action) {
            return owner
        }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
}
