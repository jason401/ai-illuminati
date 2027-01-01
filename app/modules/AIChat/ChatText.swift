import Foundation
import AIChatRecords
import AILocalization
import AIWorkspace

// The chat's text built from its turns: the transcript every AI reads, a cut-off reply kept, a turn the app quit in
// ended, one line of a title. Run code calls these without a Discussion.
enum ChatText {
    // A reply cut off before its end (the CLI killed, failed or timed out, no account left to take over): what was written
    // stays as the answer, marked unfinished, and the failure says Try again continues it.
    static func keepCutOff(_ t: inout ChatTurn, _ text: String?, by: String?, error: String) {
        if t.final == nil, let text, !text.isEmpty { t.final = text; t.finalBy = by; t.cutOff = true }
        t.error = error + Discussion.tryAgainNote(cut: t.cutOff == true)
    }

    // A chat that was answering when the app quit or crashed (its turn still says so on disk). Nothing answers at launch,
    // so the turn ends here: the reply so far stays (cut off), the files it changed are worked out from its backup so Undo
    // shows, and the chat says it stopped and can be tried again. Saved at once.
    static func recoverInterrupted(_ chat: Conversation) -> Conversation {
        var chat = chat, changed = false
        for i in chat.turns.indices {
            var t = chat.turns[i]
            guard !t.status.isEmpty || t.partial != nil || t.partials != nil || t.waitingApproval == true else { continue }
            if t.final == nil, let text = t.partial, !text.isEmpty { t.final = text; t.finalBy = t.partialBy; t.cutOff = true }
            if let partials = t.partials, let order = t.answerOrder {
                for (k, accountID) in order.enumerated() {
                    guard let text = partials[accountID], !text.isEmpty else { continue }
                    let name = t.answerNames?.indices.contains(k) == true ? t.answerNames![k] : accountID
                    if t.final == nil { t.final = text; t.finalBy = name; t.finalAccountID = accountID; t.cutOff = true }
                    else { var entry = ChatTurn.Entry(round: 1, speaker: name, text: text, failed: false); entry.accountID = accountID; t.moreAnswers = (t.moreAnswers ?? []) + [entry] }
                }
            }
            t.status = ""; t.activity = nil; t.partial = nil; t.partialBy = nil; t.partials = nil; t.waitingApproval = nil
            t.plan = t.plan?.map { var step = $0; if step.status == .doing { step.status = .blocked }; return step }
            if t.workspaceChanges == nil, let path = t.backupPath, let found = try? WorkspaceBackup.finishLeftOpen(path) {
                let files = found.filter { $0.kind != "directory" }
                t.workspaceChanges = files.isEmpty ? nil : files
            }
            if t.error == nil { t.error = L("앱이 종료되어 답이 중간에 멈췄어요.", "The app quit while it answered.") + Discussion.tryAgainNote(cut: t.cutOff == true) }
            chat.turns[i] = t; changed = true
        }
        if changed { ChatStore.save(chat) }
        return chat
    }

    // Full transcript, without summarizing or dropping earlier turns.
    static func transcript(_ turns: [ChatTurn]) -> String {
        turns.map { turn in
            let input = turn.replyTo?.prompt(turn.question) ?? turn.question
            // Plain chat: the message, then each reply under the name of the AI that wrote it.
            if turn.mode == 0 && turn.modeVersion == 2 {
                var parts = ["[User]\n" + input]
                parts += (turn.followUps ?? []).map { "[User, while it answered]\n" + $0 }
                if let images = turn.images, !images.isEmpty { parts.append("[Images: " + images.map { $0.id.uuidString }.joined(separator: ", ") + "]") }
                // Views summed up (Route.swift, OpinionDigest): the summary stands for every answer, which saves the next AIs' tokens.
                if let digest = turn.digest {
                    parts.append("[\(turn.digestBy ?? "AI") — summary of the views of \((turn.answerNames ?? []).joined(separator: ", "))]\n" + digest)
                    return parts.joined(separator: "\n\n")
                }
                if let final = turn.final {
                    let cut = turn.cutOff == true ? " — unfinished reply, cut off before its end: if the same message comes again, continue from it" : ""
                    parts.append("[\(turn.finalBy ?? "AI")\(cut)]\n" + final)
                }
                parts += (turn.moreAnswers ?? []).filter { !$0.failed }.map { "[\($0.speaker)]\n" + $0.text }
                return parts.joined(separator: "\n\n")
            }
            if let raw = turn.sessionTranscript {
                return raw + (turn.final.map { "\n\n[최종 답]\n" + $0 } ?? "")
            }
            var parts = ["[사용자]\n" + input]
            if let images = turn.images, !images.isEmpty { parts.append("[Images: " + images.map { $0.id.uuidString }.joined(separator: ", ") + "]") }
            parts += turn.entries.filter { !$0.failed }.map {
                ($0.focus.map { "[Moderator focus]\n" + $0 + "\n" } ?? "") + "[" + $0.speaker + "]\n" + $0.text
            }
            if let final = turn.final { parts.append("[최종 답]\n" + final) }
            return parts.joined(separator: "\n\n")
        }.joined(separator: "\n\n")
    }

    static func oneLine(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.count <= limit ? line : String(line.prefix(limit - 1)) + "…"
    }
}
