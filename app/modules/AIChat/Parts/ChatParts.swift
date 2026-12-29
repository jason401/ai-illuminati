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
// Ownership: each host Discussion (`host == nil`, `init(model:)`) owns its own ChatParts built once via
// `make()` so separate hosts (e.g. tests) stay isolated. Worker Discussions (`init(workerFor:room:)`,
// `host != nil`) use a separate init and currently copy `host.parts` (a value struct). Each part added
// in P2+ must decide whether it is shared across host and workers (then a `final class`, e.g. layer 1
// storage, with host-only persistence like drafts/unread guarded by `host == nil`) or made per worker
// (e.g. layer 2 per-turn execution state).
struct ChatParts {
    // Part instances live here as layers 1-3 are extracted (starting in P2).

    // The single place that builds parts in layer order and wires late dependencies.
    static func make() -> ChatParts {
        ChatParts()
    }
}
