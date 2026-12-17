import SwiftUI

/// 選んでいる行・タブの印。枠に薄い塗りを添えるだけにし、色は accent ではなく文字色(ダークなら白)の
/// 半透明にして、accent 色のドロップ先と見分けがつくようにする
struct SelectionHighlight: View {
    let active: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(active ? Color.primary.opacity(0.08) : Color.clear)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(active ? Color.primary.opacity(0.3) : Color.clear, lineWidth: 1))
    }
}
