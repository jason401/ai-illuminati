import Cocoa
import SwiftUI
import AILocalization

private struct SidebarRowsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// Pinned/Working/Unread rows: only as tall as their rows, up to maxHeight, then they scroll inside it.
// (ViewThatFits with a max frame took the whole max height even for one row. The measured height in an
// ObservableObject: this Mac's Command Line Tools cannot build SwiftUI's @State macro.)
private final class SidebarRowsHeight: ObservableObject { @Published var measured: CGFloat? }
struct CappedSidebarRows<Rows: View>: View {
    let rowHeight: CGFloat
    let maxHeight: CGFloat
    let rows: Rows
    @StateObject private var size = SidebarRowsHeight()

    init(rowHeight: CGFloat, maxHeight: CGFloat, @ViewBuilder rows: () -> Rows) {
        self.rowHeight = rowHeight; self.maxHeight = maxHeight; self.rows = rows()
    }

    var body: some View {
        let height = size.measured ?? rowHeight
        return ScrollView {
            VStack(alignment: .leading, spacing: 1) { rows }
                .background(GeometryReader { Color.clear.preference(key: SidebarRowsHeightKey.self, value: $0.size.height) })
        }
        .scrollDisabled(height <= maxHeight)
        .frame(height: min(height, maxHeight))
        .onPreferenceChange(SidebarRowsHeightKey.self) { if $0 > 0, $0 != size.measured { size.measured = $0 } }
    }
}

// One action row at the top of the sidebar (New chat, Search).
struct SidebarRow: View {
    @ObservedObject var discussion: Discussion
    let title: String
    let symbol: String
    let action: () -> Void
    private var hovered: Bool { discussion.hoverKey == "row." + symbol }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
                Spacer()
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10).frame(height: 30)
            .background(hovered ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHit)
        .onHover { discussion.hover("row." + symbol, $0) }
    }
}

final class SidebarMenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

// What hangs under a chat in the sidebar, for its fold chip: "하위방 2 · 회의 1 · 에이전트 14 (1개 작업 중)".
struct ChatChildren {
    var subs = 0, meetings = 0, agents = 0, working = 0
    var total: Int { subs + meetings + agents }
    var summary: String {
        let kinds = [(subs, L("하위방", "Sub-rooms")), (meetings, L("회의", "Meetings")), (agents, L("에이전트", "Agents"))]
            .filter { $0.0 > 0 }.map { "\($0.1) \($0.0)" }.joined(separator: " · ")
        return kinds + (working > 0 ? L(" (\(working)개 작업 중)", " (\(working) working)") : "")
    }
}

// One line under a chat (a sub-room, meeting or subagent record): its kind's mark, its title, a short state on the right
// (the whole one in the tooltip), and a thin guide line on the left tying it to the chat above.
struct ChildRoomRow<Mark: View, Trailing: View>: View {
    let room: Conversation
    let title: String
    let help: String
    let key: String
    @ObservedObject var discussion: Discussion
    var depth = 0
    @ViewBuilder var mark: () -> Mark
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        let selected = room.id == discussion.currentID && discussion.viewingRemote == nil && !discussion.viewingBoard && !discussion.viewingAssistant && discussion.viewingSpace == nil
        HStack(spacing: 5) {
            mark().frame(width: 18)
            Text(title).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            trailing().font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1).fixedSize()
        }
        .font(.system(size: 12))
        .padding(.leading, 24 + CGFloat(depth) * 12).padding(.trailing, 10).frame(height: 26)
        .background(selected ? Color.primary.opacity(0.10) : discussion.hoverKey == key ? Color.primary.opacity(0.05) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        // Under the chat row's leading mark; 1 pt longer each way so it runs on across the list's 1 pt gaps.
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1).padding(.vertical, -1).padding(.leading, 17 + CGFloat(depth) * 12)
        }
        .contentShape(Rectangle())
        .onTapGesture { discussion.open(room.id) }
        .onHover { inside in discussion.hover(key, inside) }
        .help(help)
        .disabled(discussion.importingMaterials)
    }
}
