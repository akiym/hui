import HuiCore
import SwiftUI

struct TabBarView: View {
    let session: Session

    private struct TabDrag {
        let id: TabID
        var insertion: Int
    }

    @State private var drag: TabDrag?
    // 挿入位置はカーソルの x と各タブの中心を比べて決めるので、タブの矩形を HStack の座標で持つ
    @State private var tabFrames: [TabID: CGRect] = [:]

    init(session: Session) {
        self.session = session
    }

    var body: some View {
        let state = session.state
        let ws = state.activeWorkspace
        HStack(spacing: 4) {
            ForEach(ws.tabs, id: \.id) { (tab: HuiCore.Tab) in
                HStack(spacing: 4) {
                    TabTag(name: state.displayName(of: tab, in: ws))
                    if let label = state.processLabel(of: tab) {
                        Text(label).font(.caption).lineLimit(1).fixedSize()
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(tabBackground(tab.id, activeTabID: ws.activeTabID))
                .contentShape(Rectangle())
                .onTapGesture {
                    session.selectTab(tab.id)
                }
                .opacity(drag?.id == tab.id ? 0.5 : 1)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("tabbar"))
                } action: {
                    tabFrames[tab.id] = $0
                }
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: {
                    session.tabDropFrames[.tab(tab.id)] = $0
                }
                .onDisappear { session.tabDropFrames[.tab(tab.id)] = nil }
                .gesture(
                    DragGesture(minimumDistance: 4, coordinateSpace: .named("tabbar"))
                        .onChanged { value in
                            drag = TabDrag(id: tab.id, insertion: insertionIndex(at: value.location.x, in: ws))
                        }
                        .onEnded { value in
                            defer { drag = nil }
                            guard let source = ws.tabs.firstIndex(where: { $0.id == tab.id }),
                                let to = DragReorder.destination(
                                    insertion: insertionIndex(at: value.location.x, in: ws), source: source)
                            else { return }
                            session.moveTab(tab.id, to: to)
                        }
                )
            }
            Button("+") {
                session.perform(.newTab)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(session.tabDropHover == .newTab ? Color.accentColor.opacity(0.6) : Color.clear)
            )
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: {
                session.tabDropFrames[.newTab] = $0
            }
            Spacer(minLength: 0)
        }
        .coordinateSpace(name: "tabbar")
        .overlay(alignment: .leading) { insertionLine(ws) }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor).windowDragArea())
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: {
            session.tabBarFrame = $0
        }
    }

    @ViewBuilder
    private func tabBackground(_ id: TabID, activeTabID: TabID?) -> some View {
        if session.tabDropHover == .tab(id) {
            RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.6))
        } else {
            SelectionHighlight(active: id == activeTabID)
        }
    }

    private func insertionIndex(at x: CGFloat, in ws: Workspace) -> Int {
        DragReorder.insertionIndex(
            centers: ws.tabs.compactMap { tabFrames[$0.id].map { Double($0.midX) } }, position: Double(x))
    }

    @ViewBuilder
    private func insertionLine(_ ws: Workspace) -> some View {
        if let drag,
            let source = ws.tabs.firstIndex(where: { $0.id == drag.id }),
            DragReorder.destination(insertion: drag.insertion, source: source) != nil,
            let x = insertionLineX(drag.insertion, in: ws)
        {
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: 2)
                .offset(x: x - 1)
        }
    }

    private func insertionLineX(_ insertion: Int, in ws: Workspace) -> CGFloat? {
        let tabs = ws.tabs
        guard !tabs.isEmpty else { return nil }
        if insertion == 0 { return tabFrames[tabs[0].id]?.minX }
        guard insertion - 1 < tabs.count else { return nil }
        return tabFrames[tabs[insertion - 1].id]?.maxX
    }
}
