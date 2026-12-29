import Foundation

// Chat parts frame (AIChat round 3, P1; docs/AICHAT_INTERNAL_PLAN.md).
// State moves out of Discussion (the facade) into parts organized in four layers:
//   1. Foundation: storage, drafts, unread, pictures
//   2. Execution: turns, meetings, runs
//   3. Collaboration: delegation, goals, ask_ai
//   4. UI: views and screen state (stays in AIChat when layers 1-3 split into AIChatCore)
//
// Rules for parts under app/modules/AIChat/Parts/:
//   (a) Call downward only: a part calls lower layers directly, never higher layers.
//   (b) Narrow deps: when a part needs a higher layer or Discussion, receive narrow closures in its
//       `XxxDeps` struct — never pass a Discussion instance.
//   (c) Mutual dependencies (cycles): use late binding — `make()` constructs all parts in layer order,
//       then wires cross-part closures at the end.
//   (d) No SwiftUI: parts in layers 1-3 must not import SwiftUI, so they can later move to AIChatCore.
//
// Each host owns its parts. A worker has its own in-memory boxes and unread list so
// changing its local state can never schedule a host save or clear a host badge.
struct ChatParts {
    let drafts: RoomDrafts
    let unread: UnreadRooms

    static func make(drafts: RoomDraftsDeps, unread: UnreadRoomsDeps) -> ChatParts {
        ChatParts(drafts: RoomDrafts(drafts), unread: UnreadRooms(unread))
    }
}
