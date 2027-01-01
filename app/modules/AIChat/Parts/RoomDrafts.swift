import Foundation
import AIChatRecords

struct RoomDraft: Codable, Equatable {
    var text = ""
    var mentions: [String] = []
    var images: [ChatImage] = []
    var replyTo: AnswerReply?
    var blank: Bool?   // its chat had nothing saved yet (a new chat): it comes back after a restart
    var isEmpty: Bool { text.isEmpty && images.isEmpty && replyTo == nil }
}

struct RoomDraftsDeps {
    let file: () -> URL?
    let openBox: () -> (UUID, RoomDraft)?
    let chat: (UUID) -> Conversation?
}

// Only names of waiting pictures go into the local file. The pictures stay in the chat's assets.
final class RoomDrafts {
    private let deps: RoomDraftsDeps
    var roomDrafts: [UUID: RoomDraft] = [:] { didSet { draftsChanged() } }
    private var draftsSave: DispatchWorkItem?

    init(_ deps: RoomDraftsDeps) { self.deps = deps }

    func draftsChanged() {
        guard deps.file() != nil else { return }
        draftsSave?.cancel()
        let save = DispatchWorkItem { [weak self] in self?.writeDrafts() }
        draftsSave = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: save)
    }

    // Half a second after a change: the character being composed is left alone (the user is still typing it).
    func writeDrafts() {
        draftsSave?.cancel(); draftsSave = nil
        guard let file = deps.file(), let (room, box) = deps.openBox() else { return }
        var all = roomDrafts
        all[room] = box
        var out: [String: RoomDraft] = [:]
        for (room, box) in all where !box.isEmpty {
            let chat = deps.chat(room)
            guard chat?.meetingOf == nil else { continue }
            var box = box
            box.blank = chat?.hasContent == false ? true : nil
            out[room.uuidString] = box
        }
        do {
            if out.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                return
            }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(out).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {}
    }

    // The boxes saved last time: pictures whose file is gone are left out; the box of a chat deleted since (not a blank
    // new chat) goes with its pictures.
    static func loadDrafts(file: URL?, known: Set<UUID>) -> [UUID: RoomDraft] {
        guard let file, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([String: RoomDraft].self, from: data) else { return [:] }
        var out: [UUID: RoomDraft] = [:]
        for (key, box) in saved {
            guard let room = UUID(uuidString: key) else { continue }
            guard known.contains(room) || box.blank == true else {
                for item in box.images { try? ImageStore.remove(item) }
                continue
            }
            var box = box
            box.images = box.images.filter { FileManager.default.fileExists(atPath: $0.url.path) }
            box.blank = nil
            if !box.isEmpty { out[room] = box }
        }
        return out
    }
}
