import Foundation
import AIAccounts
import AIChatRecords

// One chat as another Mac sees it. Unknown newer versions are listed as unreadable, never guessed at.
public struct SyncSnapshot: Codable, Equatable {
    public static let version = 1
    public var schemaVersion = SyncSnapshot.version
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var school: Bool
    public var mode: Int
    public var summary: String
    public var state: String?        // the chat state (.illuminati/state.md), the context a new session starts from
    public var stateTurn: UUID?      // the newest turn that state covers; later turns go word for word
    public var turns: [ChatTurn]
    public var pictures: Int         // pictures left out of the copy
    public var origin: SyncOrigin?   // set when this chat was itself continued from another Mac
    public var enterpriseLock: EnterpriseLock?   // an Enterprise chat (`school` is true then too, for older apps)
    public init(schemaVersion: Int = SyncSnapshot.version, id: UUID, title: String, createdAt: Date, updatedAt: Date, school: Bool, mode: Int, summary: String, state: String? = nil, stateTurn: UUID? = nil, turns: [ChatTurn], pictures: Int, origin: SyncOrigin? = nil, enterpriseLock: EnterpriseLock? = nil) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.school = school
        self.mode = mode
        self.summary = summary
        self.state = state
        self.stateTurn = stateTurn
        self.turns = turns
        self.pictures = pictures
        self.origin = origin
        self.enterpriseLock = enterpriseLock
    }

    // Use the same rules when exporting and when continuing a copy from an older Mac.
    static func portable(_ turn: ChatTurn, pictures: inout Int) -> ChatTurn {
        var t = turn
        t.coordinatorRunID = nil
        func withoutImages(_ entry: ChatTurn.Entry) -> ChatTurn.Entry {
            var e = entry
            pictures += e.images?.count ?? 0
            e.images = nil
            return e
        }
        pictures += (t.images?.count ?? 0) + (t.finalImages?.count ?? 0)
        t.images = nil; t.finalImages = nil
        t.entries = t.entries.map(withoutImages)
        t.moreAnswers = t.moreAnswers?.map(withoutImages)
        t.peerNotes = t.peerNotes?.map(withoutImages)
        t.backupPath = nil; t.workspaceChanges = nil; t.projectLog = nil; t.macLog = nil; t.artifact = nil
        t.tasks = t.tasks?.map { var task = $0; task.output = nil; task.expectedFiles = nil; return task }
        t.partial = nil; t.partialBy = nil; t.partials = nil; t.activity = nil; t.status = ""
        return t
    }

    func localChat(device: String, deviceName: String, modes: [Int]) -> Conversation {
        var chat = Conversation()
        chat.title = title
        var ignored = 0
        chat.turns = turns.map { Self.portable($0, pictures: &ignored) }
        chat.summary = summary
        chat.configuration = ChatConfiguration(mode: modes.contains(mode) ? mode : (modes.first ?? 0), modeVersion: 2)
        chat.enterpriseLock = enterpriseLock
        chat.origin = SyncOrigin(device: device, deviceName: deviceName, chat: id, lastTurn: turns.last?.id,
                                 contentAt: updatedAt, importedAt: Date())
        return chat
    }
}
