import Foundation
import AILocalization

// Stage 8 of docs/LOCAL_AGENT_PLAN.md: the web for a local model's loop, which has no CLI to search with. `web_fetch`
// reads one page as text; `web_search` asks a SearXNG server on this Mac (free, no key). The app decides whether an
// answer gets them (Settings by AI → web, like the CLIs' own search) and falls back to a cloud AI's search when SearXNG
// is not ready; Runtime decides no permission.
public enum LocalWeb {
    /// web_fetch. Arguments: `url` (http or https only), `max_chars` (default 40 000). An HTML page becomes readable text
    /// (title first, scripts and styles dropped, links kept as "text (url)"); plain text and JSON come back as they are.
    /// Failed, with the reason, for another scheme, an HTTP error status, a binary type or a timeout.
    public static func fetch(_ arguments: [String: Any], cancellation: DebateCancellation? = nil) -> LocalAgent.Output {
        LocalAgent.Output("web_fetch is not built yet", failed: true)
    }

    /// web_search over SearXNG (SearXNG.address, its JSON API). Arguments: `query`, `limit` (default 8, at most 20),
    /// `page` (default 1). One block per result: "N. title\n   url\n   snippet". Failed when SearXNG is not ready
    /// (the reason says why), so the caller can try another way.
    public static func search(_ arguments: [String: Any], cancellation: DebateCancellation? = nil) -> LocalAgent.Output {
        LocalAgent.Output("web_search is not built yet", failed: true)
    }

    /// Tests: stands in for the network (the request → its body and HTTP status; nil: no connection).
    public static var loadForTests: ((URLRequest) -> (Data, Int)?)?
}

// SearXNG on this Mac (127.0.0.1 only), installed in its own folder under the app's home by `searxng_helper.py`
// (app resources) the first time it is needed, started when a search needs it and stopped after it has been idle.
public enum SearXNG {
    public static var address: String { "http://127.0.0.1:8888" }

    /// nil: installed and answering. Otherwise why not; when it is not installed yet the install starts in the
    /// background (it takes minutes) and this returns at once, so the caller can use another way meanwhile.
    public static func ensure(cancellation: DebateCancellation? = nil) -> String? {
        L("SearXNG는 아직 준비되지 않았어요.", "SearXNG is not ready yet.")
    }

    /// Stops the server the app started (the app's quit, and tests).
    public static func stop() {}
}
