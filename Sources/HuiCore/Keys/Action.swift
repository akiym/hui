// アクションの設定名は herdr の src/config/keybinds.rs から移植(Apache-2.0、NOTICE 参照)
public enum Action: Hashable, Sendable {
    case newTab, closeTab, nextTab, previousTab
    case switchTab(Int)
    case renameTab
    case splitVertical, splitHorizontal, closePane
    case focusPaneLeft, focusPaneDown, focusPaneUp, focusPaneRight
    case swapPanePrevious, swapPaneNext
    case zoom
    case newWorkspace, renameWorkspace, closeWorkspace, nextWorkspace, previousWorkspace
    case nextAgent, previousAgent
    case sendPrefix
    case copyMode
    case commandPalette, agentPalette
    case notifyWhenDone
    case command(Int)
}

private let nameTable: [(String, Action)] = [
    ("new_tab", .newTab), ("close_tab", .closeTab), ("next_tab", .nextTab), ("previous_tab", .previousTab),
    ("switch_tab", .switchTab(0)), ("rename_tab", .renameTab),
    ("split_vertical", .splitVertical), ("split_horizontal", .splitHorizontal), ("close_pane", .closePane),
    ("focus_pane_left", .focusPaneLeft), ("focus_pane_down", .focusPaneDown),
    ("focus_pane_up", .focusPaneUp), ("focus_pane_right", .focusPaneRight),
    ("swap_pane_previous", .swapPanePrevious), ("swap_pane_next", .swapPaneNext),
    ("zoom", .zoom),
    ("new_workspace", .newWorkspace), ("rename_workspace", .renameWorkspace),
    ("close_workspace", .closeWorkspace), ("next_workspace", .nextWorkspace),
    ("previous_workspace", .previousWorkspace),
    ("next_agent", .nextAgent), ("previous_agent", .previousAgent),
    ("send_prefix", .sendPrefix),
    ("copy_mode", .copyMode),
    ("command_palette", .commandPalette), ("agent_palette", .agentPalette),
    ("notify_when_done", .notifyWhenDone),
]

extension Action {
    public static func parse(name: String) -> Action? {
        nameTable.first { $0.0 == name }?.1
    }
}
