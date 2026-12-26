import Foundation
import AIModels

/// B2: Eye's caller for one picked cloud model. `warm` may start the next call's process ahead (B3: Claude keeps one
/// spare `claude` waiting for its message; others do nothing); `send` is one stateless screen decision as `screenCall`
/// (the last image is the current screen, `event` gets launch/first/result/exit); `cancel` ends a spare and a running
/// call. A caller is for one model and one set of run conditions: Eye asks for a new one when either changes and
/// cancels the old one. The caller still selects no account and decides no permission.
public protocol ScreenCloudCall: AnyObject, Sendable {
    var ref: ModelRef { get }
    func warm()
    func send(prompt: String, images: [Data], timeout: TimeInterval, cancel: RunCancellation,
              event: @escaping (String) -> Void, onText: ((String) -> Void)?) throws -> Result<String, ModelFailure>
    func cancel()
}

extension ModelHub {
    /// One stateless screen decision. The caller still selects the account and obtains consent.
    /// The CLI sees only temporary 0600 files. The last image is always the current screen.
    public static func screenCall(_ ref: ModelRef, prompt: String, images: [Data], run: RunConditions,
                                  timeout: TimeInterval, cancel: RunCancellation,
                                  event: @escaping (String) -> Void, onText: ((String) -> Void)?) throws -> Result<String, ModelFailure> {
        precondition((1...3).contains(images.count))
        var conditions = run.tagged("eye")
        conditions.screenEvent = event
        func send(_ urls: [URL]) throws -> Result<String, ModelFailure> {
            if urls.count < images.count {
                return try withTemporaryImage(images[urls.count]) { try send(urls + [$0]) }
            }
            let request = ModelRequest(prompt: prompt, images: urls, timeout: timeout, run: conditions, ephemeral: true)
            guard let onText else { return ask(ref, request, cancel: cancel) }
            return stream(ref, request, cancel: cancel) { text in
                if !text.isEmpty { event("first") }
                onText(text)
            }
        }
        return try send([])
    }

    /// B2: the caller for `ref` under `run` (Eye's cloud run conditions).
    public static func screenCaller(_ ref: ModelRef, run: RunConditions) -> any ScreenCloudCall {
        PlainScreenCall(ref: ref, run: run)
    }
}

/// Every model's caller until its own exists: each `send` is `screenCall`, `warm` and `cancel` do nothing
/// (a running call ends through its RunCancellation).
final class PlainScreenCall: ScreenCloudCall, @unchecked Sendable {
    let ref: ModelRef
    let run: RunConditions
    init(ref: ModelRef, run: RunConditions) { self.ref = ref; self.run = run }
    func warm() {}
    func send(prompt: String, images: [Data], timeout: TimeInterval, cancel: RunCancellation,
              event: @escaping (String) -> Void, onText: ((String) -> Void)?) throws -> Result<String, ModelFailure> {
        try ModelHub.screenCall(ref, prompt: prompt, images: images, run: run, timeout: timeout, cancel: cancel,
                                event: event, onText: onText)
    }
    func cancel() {}
}
