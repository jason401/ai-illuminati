import AppKit
import ScreenCaptureKit
import AILocalization

// V6 · Kamil K15. Only positive marks are assigned to actual controls. Zero carries
// the unresolved label across the synchronous plan → asynchronous perform boundary.
enum MacOCRClick {
    static let unresolved = 0
    static let fresh: TimeInterval = 1.5
    static var noMatch: String { L("일치하는 글자가 없어요.", "No matching text found.") }
    enum Match: Equatable { case none, one(CGPoint), several(Int) }

    static func choose(_ label: String, lines: [(text: String, box: CGRect)], pixels: CGSize, window: CGRect) -> Match {
        func key(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let wanted = key(label)
        guard !wanted.isEmpty, pixels.width > 0, pixels.height > 0, !window.isEmpty else { return .none }
        let hits = lines.filter { key($0.text) == wanted }
        if hits.count > 1 { return .several(hits.count) }
        guard let box = hits.first?.box, !box.isEmpty, CGRect(origin: .zero, size: pixels).contains(box) else { return .none }
        return .one(CGPoint(x: window.minX + box.midX * window.width / pixels.width,
                            y: window.minY + box.midY * window.height / pixels.height))
    }

    struct Request {
        let number: Int
        let label: String
        let window: AXUIElement
        let ref: MacControl.WindowRef
        let seen: EyeHands.Observation
        let original: CGRect?

        @MainActor func current() -> Bool {
            guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == ref.pid,
                  let now = MacControl.window(app), CFEqual(now, window), let bounds = MacControl.frame(now) else { return false }
            return ref.fits(bounds)
        }
    }

    @MainActor static func pin(number: Int, label: String, seen: EyeHands.Observation, original: CGRect?) -> Request? {
        guard !label.isEmpty, let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == seen.front,
              EyeHands.allowedApp(front.bundleIdentifier), let window = MacControl.window(front), let frame = MacControl.frame(window),
              let ref = MacControl.matchingWindow(MacControl.visibleWindows(), pid: front.processIdentifier, frame: frame,
                                                  id: MacControl.ax(window, "AXWindowNumber") as? CGWindowID),
              seen.display.intersects(frame) else { return nil }
        return Request(number: number, label: label, window: window, ref: ref, seen: seen, original: original)
    }

    @available(macOS 14.0, *)
    static func capture(_ request: Request) async throws -> Match {
        guard CGPreflightScreenCaptureAccess() else { return .none }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard let window = content.windows.first(where: { $0.windowID == request.ref.id }),
              window.owningApplication?.processID == request.ref.pid, request.ref.fits(window.frame) else { return .none }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        let lines = try await MacControl.recognizeText(image)
        return choose(request.label, lines: lines, pixels: CGSize(width: image.width, height: image.height), window: window.frame)
    }

    @MainActor static func perform(_ request: Request, right: Bool, double: Bool, scope: UUID) async -> (done: Bool, message: String) {
        let stale = (false, EyeRecovery.targetChanged)
        guard #available(macOS 14.0, *), let session = MacControl.session(scope),
              let recheck = session.recheck, let card = session.eyeCard, request.current(),
              let front = NSWorkspace.shared.frontmostApplication, recheck() == nil, !Task.isCancelled else { return stale }
        let label = request.label.lowercased()
        var match: Match = .none
        // A page may have grown since the original marks. Never resolve an ambiguous
        // or disabled AX control by clicking a screenshot instead.
        if let snapshot = MacControl.readWindow(front, eyeCache: true) {
            let hits = zip(snapshot.items, snapshot.elements).filter { item, _ in
                item.label.lowercased() == label && EyeMarks.interactiveRoles.contains(item.role)
            }
            if hits.count > 1 { match = .several(hits.count) }
            else if let (item, element) = hits.first {
                guard snapshot.complete, !item.state.contains("disabled"), MacControl.stillNamed(element, label),
                      let box = MacControl.frame(element) else { return stale }
                let center = CGPoint(x: box.midX, y: box.midY)
                guard MacControl.hits(element, at: center) else { return stale }
                match = .one(center)
            }
        }
        let needsOCR = match == .none
        if needsOCR {
            do { match = try await capture(request) }
            catch { return (false, L("작업 창의 글자를 읽지 못했어요.", "Could not read text in the working window.")) }
        }
        guard !Task.isCancelled, !session.stopped, request.current(), recheck() == nil else { return stale }
        switch match {
        case .none: return (false, noMatch)
        case .several(let count):
            return (false, L("일치하는 항목이 \(count)개예요. 다시 시도하지 말고 어느 항목인지 확인해 주세요.", "Found \(count) matches. Do not retry. Which one should I click?"))
        case .one(let point):
            guard request.seen.display.contains(point),
                  request.original?.insetBy(dx: -8, dy: -8).contains(point) ?? true,
                  (try? MacControl.requireUncovered(point, in: session, expected: request.window)) != nil else { return stale }
            let action: EyeHands.Action = needsOCR ? .unverifiedClick(point, right: right, double: double)
                                                    : .click(point, right: right, double: double)
            // Text read off pixels has no element to pin: the screen checks see only a large change, so a point read
            // more than `fresh` seconds before the click (an approval card waited) is stale and is read again.
            let read = Date()
            let check = needsOCR ? { recheck() ?? (Date().timeIntervalSince(read) > fresh ? EyeRecovery.targetChanged : nil) } : recheck
            // Keep the original window check and pin the newly resolved AX hit through the approval card.
            if let reason = EyeHands.guardAction(action, scope: scope, seen: request.seen, check: check, card: card) {
                return (false, reason)
            }
            return await EyeHands.perform(action, scope: scope)
        }
    }
}
