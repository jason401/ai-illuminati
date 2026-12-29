import Foundation
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime

// The old team modes (before modernModes; regression checks turn them on): mode 1 answers, reviews each other and one AI
// writes the final answer and the chat's summary; mode 2 lets the AIs speak in turn and the moderator sets the next order.

// Old mode 1.
struct LegacyRun: ChatRun {
    let team: [Account], summary: String, usage: [String: AIUsage], id: UUID, index: Int

    // `turn.answer` is the chat's `answer` the worker took (tests set it); every worker's turn has one (forWorker).
    static func request(_ turn: TurnContext, _ account: Account, prompt: String, timeout: TimeInterval = 240, room: UUID, host: RunHost) -> Result<String, ModelFailure> {
        guard host.permits(account, room: room) else { return .failure(Enterprise.blocked(account)) }
        guard let answer = turn.answer else { return .failure(.failed("No answer function for this turn")) }
        let images = turn.pictures.images
        if images.isEmpty { return answer(account, turn.documentText + "\n" + prompt, timeout) }
        return ModelHub.ask(account, ModelRequest(prompt: turn.documentText + "\n" + turn.pictures.context + "\n" + prompt, images: images, timeout: timeout,
                                                  run: .app(account).tagged("attachment")), cancel: nil, progress: nil)
    }

    // Asks everyone at once and waits for all answers.
    private func askAll(_ turn: TurnContext, _ team: [Account], round: Int, prompt: (Account) -> String, host: RunHost) -> [(Account, String)] {
        let lock = NSLock()
        var answers: [(Account, String)] = []
        let group = DispatchGroup()
        for account in team {
            let text = prompt(account)
            group.enter()
            DispatchQueue.global().async {
                let result = LegacyRun.request(turn, account, prompt: text, room: id, host: host)
                let entry: ChatTurn.Entry
                switch result {
                case .success(let answer):
                    entry = .reply(round: round, speaker: host.label(account), text: answer)
                    lock.lock(); answers.append((account, entry.text)); lock.unlock()
                case .failure(let failure):
                    entry = .init(round: round, speaker: host.label(account), text: Discussion.describe(failure), failed: true)
                }
                host.changeTurn(id, index) { $0.entries.append(entry) }
                group.leave()
            }
        }
        group.wait()
        // Keep the team's order (not the order they finished in).
        return team.compactMap { account in answers.first { $0.0.id == account.id } }
    }

    func run(_ turn: TurnContext, question: String, history: [ChatTurn], rules: String, host: RunHost) {
        let names = team.map { host.label($0) }.joined(separator: ", ")
        let head = (rules.isEmpty ? "" : "[규칙 — 반드시 지킬 것]\n\(rules)\n\n")
            + (summary.isEmpty ? "" : "[지금까지의 대화 요약]\n\(summary)\n\n")

        host.changeTurn(id, index) { $0.status = L("1/3 각자 답하는 중… (\(names))", "1/3 Getting initial answers… (\(names))") }
        let first = askAll(turn, team, round: 1, prompt: { account in
            """
            \(head)당신은 \(host.label(account))입니다. 여러 AI(\(names))가 함께 사용자의 질문에 답하는 토론의 1단계입니다.
            다른 AI를 신경 쓰지 말고 당신의 가장 좋은 답을 사용자의 이번 질문 언어로 쓰세요. 사용자가 특정 언어를 요청하면 그 요청을 따르세요. 파일을 만들거나 명령을 실행하지 마세요.
            \(Discussion.headlineRule)

            [질문]
            \(question)
            """
        }, host: host)
        guard !first.isEmpty else { return host.finish(turn, id, index, error: L("모든 AI가 답하지 못했어요.", "None of the AIs could respond.")) }

        var current = first
        if first.count > 1 {
            host.changeTurn(id, index) { $0.status = L("2/3 서로 답을 검토하는 중…", "2/3 Reviewing each other's answers…") }
            let answersText = first.map { "### \(host.label($0.0))\n\($0.1)" }.joined(separator: "\n\n")
            let second = askAll(turn, first.map(\.0), round: 2, prompt: { account in
                """
                \(head)당신은 \(host.label(account))입니다. 토론의 2단계입니다. 아래는 같은 질문에 대한 1단계 답들입니다(당신의 답 포함).
                다른 답과 비교해 틀린 점, 빠진 점만 짧게 짚고, 그걸 반영해 고친 당신의 답을 사용자의 이번 질문 언어로 쓰세요. 사용자가 특정 언어를 요청하면 그 요청을 따르세요.
                형식: "검토:" 다음에 검토, "고친 답:" 다음에 답. 고친 답은 당신의 1단계 답보다 길게 쓰지 마세요.
                \(Discussion.headlineRule)

                [질문]
                \(question)

                [1단계 답들]
                \(answersText)
                """
            }, host: host)
            if !second.isEmpty { current = second }
        }

        // The one with the most usage left writes the final answer and the summary.
        let writer = current.map(\.0).max { (usage[$0.id]?.leftNow ?? 50) < (usage[$1.id]?.leftNow ?? 50) }!
        var final: String
        var finalBy = host.label(writer)
        if current.count == 1 {
            final = current[0].1
        } else {
            host.changeTurn(id, index) { $0.status = L("3/3 \(host.label(writer))이(가) 최종 답을 정리하는 중…", "3/3 \(host.label(writer)) is writing the final answer…") }
            let finalPrompt = """
            \(head)당신은 \(host.label(writer))이고, 여러 AI의 토론을 정리하는 역할입니다. 아래는 각 AI가 서로 검토한 뒤 고친 답입니다.
            이를 종합해 사용자에게 줄 하나의 최종 답을 사용자의 이번 질문 언어로 쓰세요. 사용자가 특정 언어를 요청하면 그 요청을 따르세요. 정확한 내용을 우선하고, 의견이 갈린 부분이 있으면 한 줄로 밝히세요.
            토론 과정이나 "AI들이 말하길" 같은 설명 없이 답만 쓰세요.

            [질문]
            \(question)

            [고친 답들]
            \(current.map { "### \(host.label($0.0))\n\($0.1)" }.joined(separator: "\n\n"))
            """
            switch LegacyRun.request(turn, writer, prompt: finalPrompt, room: id, host: host) {
            case .success(let text):
                final = text
            case .failure:
                final = current.first { $0.0.id == writer.id }!.1
                finalBy += L(" (정리 실패, 고친 답 그대로)", " (synthesis failed; showing revised answer)")
            }
        }
        host.changeTurn(id, index, save: true) { t in
            t.final = final
            t.finalBy = finalBy
            t.status = L("대화 요약 중…", "Updating conversation summary…")
        }

        // Short summary of the whole chat so far, for the next question.
        let summaryPrompt = """
        아래 [이전 요약]에 이번 [질문]과 [최종 답]을 합쳐, 이 대화의 요약을 새로 쓰세요.
        다음 질문 때 다른 AI들이 맥락으로 읽을 거예요. 300자 이내로, 결론과 사용자의 관심·선호만 남기세요. 사용자의 이번 질문 언어로 요약만 쓰세요.

        [이전 요약]
        \(summary.isEmpty ? "(없음)" : summary)

        [질문]
        \(question)

        [최종 답]
        \(final)
        """
        let newSummary: String
        switch LegacyRun.request(turn, writer, prompt: summaryPrompt, timeout: 120, room: id, host: host) {
        case .success(let text): newSummary = text
        case .failure: newSummary = (summary.isEmpty ? "" : summary + "\n") + "- 질문: \(question.prefix(80)) → 답: \(final.prefix(160))"
        }
        host.change(id, save: true) { c in
            c.summary = newSummary
            if c.turns.indices.contains(index) { c.turns[index].status = "" }
        }
        host.finish(turn, id, index)
    }
}

// Old mode 2 · in turn.
struct SequentialRun: ChatRun {
    let team: [Account], leader: Account.Provider, id: UUID, index: Int

    static func proposedOrder(_ text: String, team: [Account]) -> [Account.Provider]? {
        let tokens = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let order = tokens.compactMap(Account.Provider.init(rawValue:))
        let expected = team.map(\.provider)
        guard order.count == expected.count, Set(order) == Set(expected) else { return nil }
        return order
    }

    func run(_ turn: TurnContext, question: String, history: [ChatTurn], rules: String, host: RunHost) {
        var transcript = Discussion.transcript(history)
        transcript += "\n\n[사용자]\n" + question
        var successful: [Account] = []
        for (position, account) in team.enumerated() {
            host.changeTurn(id, index) { $0.status = L("\(position + 1)/\(team.count) \(host.label(account)) 발언 중…", "\(position + 1)/\(team.count) \(host.label(account)) is speaking…") }
            let prompt = """
            [공통 규칙]
            \(rules)
            [모드2 발언 규칙 — 답 길이는 이 규칙 우선]
            당신은 \(host.label(account))입니다. 아래는 이 방의 전체 대화 원문입니다.
            마지막 사용자 질문과 앞선 AI의 발언을 읽고 자연스럽게 이어 말하세요.
            사용자의 이번 질문 언어로 1~2문장, 200자 이내로 말하세요. 사용자가 특정 언어를 요청하면 그 요청을 따르세요. 인사나 단순 동의, 앞말 반복 없이 새 관점, 반론, 보충 중 하나를 말하세요.
            별도 최종 정리나 요약은 하지 마세요. 파일을 만들거나 명령을 실행하지 마세요.
            \(Discussion.headlineRule)

            [전체 대화 원문]
            \(transcript)
            """
            let entry: ChatTurn.Entry
            switch LegacyRun.request(turn, account, prompt: prompt, room: id, host: host) {
            case .success(let text):
                entry = .reply(round: 1, speaker: host.label(account), text: text)
                successful.append(account)
                transcript += "\n\n[\(host.label(account))]\n\(entry.text)"
            case .failure(let failure):
                entry = .init(round: 1, speaker: host.label(account), text: Discussion.describe(failure), failed: true)
            }
            host.changeTurn(id, index, save: true) { $0.entries.append(entry) }
        }
        guard !successful.isEmpty else { return host.finish(turn, id, index, error: L("모든 AI가 답하지 못했어요.", "None of the AIs could respond.")) }
        // Only the selected representative schedules. If unavailable, retain the user's order.
        if let moderator = successful.first(where: { $0.provider == leader }), team.count > 1 {
            host.changeTurn(id, index) { $0.status = L("대표 \(host.label(moderator))이(가) 다음 순서를 정하는 중…", "Moderator \(host.label(moderator)) is setting the next order…") }
            let schedulePrompt = """
            당신은 대화 진행자입니다. 전체 대화를 읽고 다음 사용자 질문에 답할 AI들의 발언 순서를 정하세요.
            참여 AI: \(team.map { $0.provider.rawValue }.joined(separator: ","))
            새 관점을 먼저 제시할 AI, 반론이나 보충할 AI 순서로 판단하세요.
            참여 AI를 각각 정확히 한 번 포함해 쉼표로 구분한 ID만 출력하세요. 설명 금지.
            파일을 만들거나 명령을 실행하지 마세요.

            [전체 대화 원문]
            \(transcript)
            """
            if case .success(let text) = LegacyRun.request(turn, moderator, prompt: schedulePrompt, timeout: 120, room: id, host: host),
               let order = Self.proposedOrder(text, team: team) {
                host.change(id, save: true) { c in
                    var config = c.configuration ?? ChatConfiguration()
                    config.order = order + config.order.filter { !order.contains($0) }
                    c.configuration = config
                    c.turns[index].orderNote = L("다음 순서: ", "Next order: ") + order.map(\.title).joined(separator: " → ")
                }
            } else {
                host.changeTurn(id, index, save: true) { $0.orderNote = L("대표의 순서 지정에 실패해 기존 순서를 유지합니다.", "Scheduling failed. Keeping the current order.") }
            }
        } else if team.count > 1 {
            host.changeTurn(id, index, save: true) { $0.orderNote = L("대표가 발언하지 못해 기존 순서를 유지합니다.", "The moderator was unavailable. Keeping the current order.") }
        }
        host.changeTurn(id, index, save: true) { $0.status = "" }
        host.finish(turn, id, index)
    }
}
