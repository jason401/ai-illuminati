import Cocoa
import SwiftUI
import AILocalization
import AIProjects

extension SidebarFold {
    // "Show more (n)" under a shortened list, and "Show less" once it was lengthened.
    @ViewBuilder func moreRow(_ key: String, total: Int, listed: Int, depth: Int = 0) -> some View {
        let hidden = total - listed, first = self.firstPage
        let expanded = self.limit(key) > first && total > first
        if hidden > 0 || expanded {
            VStack(alignment: .leading, spacing: 0) {
                if hidden > 0 {
                    Button(L("더 보기 (\(hidden))", "Show more (\(hidden))")) { self.showMore(key) }.frame(height: 22)
                }
                if expanded {
                    Button(L("접기", "Show less")) { self.showLess(key) }.frame(height: 22)
                }
            }
            .buttonStyle(.link).font(.system(size: 11)).padding(.leading, ChatViewSize.titleInset(depth: depth))
        }
    }
}

private struct SidebarRowsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// Working rows: only as tall as their rows, up to maxHeight, then they scroll inside it.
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

// OpenRooms.shownActivity as the sidebar last drew it (an ObservableObject: no @State macro with these tools, see above).
final class SidebarActivity: ObservableObject { @Published var shown = OpenRooms.Shown() }

// Sidebar row hover state, kept out of Discussion so moving the pointer does not redraw the chat window or sidebar body.
// Named SidebarRowHover because ChatToolbar.swift already owns the toolbar button's NSView wrapper SidebarHover.
final class SidebarRowHover: ObservableObject {
    @Published var key: String?
    func set(_ key: String, _ inside: Bool) {
        if inside {
            if self.key != key { self.key = key; SidebarCount.hovers += 1 }
        } else if self.key == key {
            self.key = nil; SidebarCount.hovers += 1
        }
    }
}

// Holds SidebarRowHover under @StateObject without subscribing ChatSidebar's body to hover changes.
final class SidebarRowHoverOwner: ObservableObject {
    let hover = SidebarRowHover()
    init() { if SidebarCount.on { SidebarCount.rowHover = hover } }
}

// Leaf view observing SidebarRowHover so pointer moves redraw only the row's background.
struct SidebarHoverBackground: View {
    @ObservedObject var hover: SidebarRowHover
    let key: String
    var selected = false
    var hoverOpacity: Double = 0.05

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(selected ? Color.primary.opacity(0.10) : hover.key == key ? Color.primary.opacity(hoverOpacity) : .clear)
    }
}

// Leaf view observing SidebarRowHover for hover-only trailing controls (ellipsis menu, new chat, saved copies).
struct SidebarHoverOnly<Content: View>: View {
    @ObservedObject var hover: SidebarRowHover
    let key: String
    var always = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        if always || hover.key == key { content() }
    }
}

// One action row at the top of the sidebar (New chat, Search).
struct SidebarRow: View {
    let hover: SidebarRowHover
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        let key = "row." + symbol
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
                Spacer()
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10).frame(height: 30)
            .background(SidebarHoverBackground(hover: hover, key: key, hoverOpacity: 0.06))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHit)
        .onHover { hover.set(key, $0) }
    }
}

final class SidebarMenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

// What hangs under a chat in the sidebar, for its fold chip: "하위방 2 · 회의 1 · 에이전트 14 (1개 작업 중)".
struct ChatChildren {
    var subs = 0, meetings = 0, agents = 0, working = 0, steps = 0, rooms = 0   // rooms: its blank rooms; steps: a coordinator's agent chats
    var total: Int { subs + meetings + agents + steps + rooms }
    var summary: String {
        let kinds = [(rooms, L("백지 방", "Rooms")), (steps, L("작업 대화", "Agent chats")), (subs, L("하위방", "Sub-rooms")), (meetings, L("회의", "Meetings")), (agents, L("에이전트", "Agents"))]
            .filter { $0.0 > 0 }.map { "\($0.1) \($0.0)" }.joined(separator: " · ")
        return kinds + (working > 0 ? L(" (\(working)개 작업 중)", " (\(working) working)") : "")
    }

    // No chip on a coordinator: its step chats only pile up, so the count says nothing. A double-click still folds them.
    static func chip(_ chat: Conversation, _ children: ChatChildren) -> Bool { children.total > 0 && chat.coordinatorOf == nil }
}

// "결과 도착" on a coordinator's row: orders that ended since it last read, each as it ends (the coordinator itself is woken
// once its whole batch has). Gone when it is woken with them or the user opens their room (OpenRooms.opened).
struct ArrivedBadge: View {
    let count: Int
    var body: some View {
        let text = L("결과 도착 \(count)", "\(count) result\(count == 1 ? "" : "s") in")
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundColor(.white)
            .padding(.horizontal, 5).frame(minHeight: 16).background(Color.green, in: Capsule())
            .help(L("지시 \(count)개가 끝났어요. 코디네이터는 같이 보낸 지시가 다 끝나면 읽어요. 방을 열면 지금 볼 수 있어요.",
                    "\(count) order\(count == 1 ? "" : "s") ended. The coordinator reads them once the orders sent with them end; open the room to see them now."))
            .accessibilityLabel(text)
    }
}

// A chat's name in the sidebar and the inbox. A coordinator is named by its project outside the project's folder
// (Pinned, Working, Unread, Inbox); inside it, the folder already says which project.
enum SidebarChatName {
    static func of(_ chat: Conversation, inFolder: Bool, todo: TodoData, names: [String: String]) -> String {
        guard chat.coordinatorOf != nil else { return chat.title }
        return chat.displayTitle(projectName: inFolder ? nil : WorkingChats.projectName(chat, todo: todo, names: names))
    }
}

// One line under a chat (a sub-room, meeting or subagent record): its kind's mark, its title, a short state on the right
// (the whole one in the tooltip), and a thin guide line on the left tying it to the chat above.
struct ChildRoomRow<Mark: View, Trailing: View>: View {
    let room: Conversation
    let title: String
    let help: String
    let key: String
    let discussion: Discussion   // opening the room; what it shows comes from feed
    @ObservedObject var feed: SidebarFeed
    let hover: SidebarRowHover
    var depth = 0
    @ViewBuilder var mark: () -> Mark
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        let selected = feed.state.selected(room.id)
        HStack(spacing: 5) {
            mark().frame(width: 18)
            Text(title).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            trailing().font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1).fixedSize()
        }
        .font(.system(size: 12))
        .padding(.leading, 24 + CGFloat(depth) * 12).padding(.trailing, 10).frame(height: 26)
        .background(SidebarHoverBackground(hover: hover, key: key, selected: selected))
        // Under the chat row's leading mark; 1 pt longer each way so it runs on across the list's 1 pt gaps.
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1).padding(.vertical, -1).padding(.leading, 17 + CGFloat(depth) * 12)
        }
        .contentShape(Rectangle())
        .onTapGesture { discussion.open(room.id) }
        .onHover { inside in hover.set(key, inside) }
        .help(help)
        .disabled(feed.state.importingMaterials)
    }
}

// The sidebar's redraws that no change publishes: each midnight (dates switch from time to day) and each expiry given.
struct SidebarClock: TimelineSchedule {
    let expiries: [Date]
    func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        let calendar = Calendar.current
        var last: Date?
        return AnyIterator {
            guard let after = last else { last = start; return start }
            let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: after)) ?? after.addingTimeInterval(86_400)
            let next = expiries.filter { $0 > after }.min().map { min($0, midnight) } ?? midnight
            last = next
            return next
        }
    }
}
