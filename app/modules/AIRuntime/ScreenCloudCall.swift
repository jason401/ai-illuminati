import Foundation
import AIModels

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
}
