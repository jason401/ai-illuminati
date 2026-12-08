import Foundation
import AppKit
import AuthenticationServices
import CryptoKit
import AILocalization

// Google's official MCP servers only (docs/GOOGLE_MCP_PLAN.md): Drive and Gmail, each one outside MCP server like any
// other (its tools, rules, approval cards and per-AI switches are ExternalMCP's), with its own sign-in. Google's MCP
// servers take only clients marked "AI-powered agent" and offer no automatic registration, and a Desktop client needs a
// secret a public repository cannot hold, so the app carries the project's iOS-type client (no secret) and signs in
// through the Mac's sign-in sheet. Each server keeps its own login (Keychain key per server name), so Drive and Gmail
// connect and disconnect apart. Nothing here calls a Google REST address (testGoogleDrive scans the sources).
public final class GoogleMCP: ObservableObject {
    public static let drive = GoogleMCP(server: "gdrive", title: "Google Drive", url: "https://drivemcp.googleapis.com/mcp/v1",
                                        scopes: ["https://www.googleapis.com/auth/drive"], blockedAtFirst: ["create_file", "copy_file", "upload_file_revision"])
    // v1self: Google's endpoint with the fewest questions (sending, replying, forwarding and the sensitive labels are not
    // offered there); a question it still asks is answered by RemoteMCPSession.confirm once the app's own gate passed. Every other tool is offered: the read tools
    // always run, the rest ask each time (ExternalMCP's default for a URL server; ⋯ → Tools… changes it).
    public static let gmail = GoogleMCP(server: "gmail", title: "Gmail", url: "https://gmailmcp.googleapis.com/mcp/v1self",
                                        scopes: ["https://www.googleapis.com/auth/gmail.readonly", "https://www.googleapis.com/auth/gmail.compose",
                                                 "https://www.googleapis.com/auth/gmail.modify", "https://www.googleapis.com/auth/gmail.settings.basic"],
                                        allowedAtFirst: ["search_threads", "get_thread", "get_message", "get_draft", "list_drafts", "list_labels", "list_filters"])
    public static let all = [drive, gmail]
    static let clientID = "961717606753-4c5cmpcmegejgqdb39plii50ch7rq88m.apps.googleusercontent.com"
    static let issuer = "https://accounts.google.com"
    static let authorizeURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeURL = URL(string: "https://oauth2.googleapis.com/revoke")!

    public let server: String
    public let title: String
    let url: String
    let scopes: [String]   // plus openid/email: the account shown in the sidebar and settings
    /// Drive: the tools that change it, blocked (not offered) on a new connection and switched by the pencil. Read tools
    /// are marked read-only by Google and always run. Gmail: none, so its write tools keep the default (ask each time).
    let writeTools: [String]
    /// Read tools set to always run on a new connection, even if Google stops marking them read-only.
    let readTools: [String]

    @Published public private(set) var signingIn = false
    @Published public private(set) var error: String?
    @Published public private(set) var connectedAt: Date?   // the last sign-in that worked, for the sidebar's "Connected"

    private init(server: String, title: String, url: String, scopes: [String], blockedAtFirst: [String] = [], allowedAtFirst: [String] = []) {
        self.server = server; self.title = title; self.url = url; self.scopes = scopes + ["openid", "email"]
        writeTools = blockedAtFirst; readTools = allowedAtFirst
    }

    var entry: MCPServerEntry { MCPServerEntry(name: server, url: url, oauthClientID: Self.clientID) }
    /// The Google server an entry is for, by its address (also one typed in Add Server…).
    static func of(_ entry: MCPServerEntry) -> GoogleMCP? { all.first { $0.url == entry.url } }
    static func isGoogle(_ entry: MCPServerEntry) -> Bool { of(entry) != nil }
    /// The app's own Google server an added entry is (its name and address), shown under Built in, not Added by you.
    public static func builtIn(_ entry: MCPServerEntry) -> GoogleMCP? { all.first { $0.server == entry.name && $0.url == entry.url } }

    /// The Google account the token belongs to (from the sign-in's ID token), nil before a sign-in.
    public var account: String? { MCPOAuth.saved(entry)?.account }

    /// Sign in, then add the server. A new Drive starts read only, like a new shared folder; a new Gmail offers every
    /// tool, reads always run. Signing in again keeps the rules as they were.
    public func connect() {
        guard !signingIn else { return }
        // A server the user added under this name keeps its own login: no sign-in that would replace it.
        if ExternalMCP.read().servers.contains(where: { $0.name == server && $0.url != url }) {
            error = L("‘\(server)’ 이름의 서버가 이미 있어요. 설정 → MCP에서 그 서버를 지우거나 이름을 바꿔 주세요.",
                      "A server named “\(server)” already exists. Delete or rename it in Settings → MCP.")
            return
        }
        signingIn = true; error = nil
        MCPOAuth.signIn(entry) { result in
            DispatchQueue.main.async {
                self.signingIn = false
                do {
                    try result.get()
                    let added = ExternalMCP.read().servers.contains { $0.name == self.server && $0.url == self.url }
                    if !added {
                        for tool in self.writeTools { MCPPermissions.set(self.server, tool, .block) }
                        for tool in self.readTools { MCPPermissions.set(self.server, tool, .allow) }
                    }
                    try ExternalMCP.shared.save(self.entry, replacing: added ? self.server : nil)
                    self.connectedAt = Date()
                } catch is Cancelled {   // closed or refused by the user: nothing to say
                } catch {
                    self.error = (error as? MCPSession.Failure)?.message ?? error.localizedDescription
                }
            }
        }
    }

    /// Removes the server and its login here, and revokes the login at Google (best effort, off the main thread).
    /// Google drops the whole grant of the app on a revoke, so while another Google server of the same account is still
    /// signed in, the login is only deleted here (the last one to go revokes).
    public func disconnect() {
        let saved = MCPOAuth.saved(entry)
        do { try ExternalMCP.shared.remove(server) } catch {
            self.error = (error as? MCPSession.Failure)?.message ?? error.localizedDescription; return
        }
        error = nil; connectedAt = nil
        let shared = Self.all.contains { other in
            guard other !== self, let login = MCPOAuth.saved(other.entry), login.refresh ?? login.access != nil else { return false }
            return login.account == nil || saved?.account == nil || login.account == saved?.account
        }
        if !shared, let token = saved?.refresh ?? saved?.access { DispatchQueue.global(qos: .utility).async { Self.revoke(token) } }
    }

    /// Drive's pencil: its write tools run (on) or are not offered at all (off). Read tools are untouched.
    public func setWritable(_ on: Bool) {
        let connected = ExternalMCP.shared.status[server]
        let tools = Set(writeTools).union((connected?.tools ?? []).filter { !(connected?.readOnly.contains($0) ?? false) })
        for tool in tools.sorted() { ExternalMCP.shared.setRule(server, tool, on ? .allow : .block) }
    }
    /// Writable when every write tool may run without asking.
    public func isWritable(_ status: ExternalMCP.Status?) -> Bool {
        let connected = (status?.tools ?? []).filter { !(status?.readOnly.contains($0) ?? false) }
        return Set(writeTools).union(connected).allSatisfy { status?.rules[$0] ?? MCPPermissions.saved(server, $0) == .allow }
    }

    // MARK: Sign-in (the Mac's sign-in sheet, PKCE S256, no secret)

    struct Cancelled: Error {}

    /// Opens the sign-in sheet (on the main thread) and answers with the address Google sent back. Tests replace it.
    static var present: (URL, String, @escaping (Result<URL, Error>) -> Void) -> Void = { link, scheme, done in
        DispatchQueue.main.async { SignInSheet.start(link, scheme: scheme, done: done) }
    }
    /// The token request (form fields in, status and JSON out). Tests replace it.
    static var post: (URL, [String: String]) throws -> (Int, [String: Any]) = { url, fields in
        let reply = try MCPHTTP.send(url, headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
                                     body: FormEncoding.form(fields), timeout: 30)
        return (reply.status, reply.json ?? [:])
    }
    /// Google's revoke endpoint (OAuth, not Drive or Gmail). Tests replace it.
    static var revoke: (String) -> Void = { token in
        _ = try? MCPHTTP.send(revokeURL, headers: ["Content-Type": "application/x-www-form-urlencoded"], body: FormEncoding.form(["token": token]), timeout: 10)
    }

    /// The whole sign-in, never on the main thread (it waits for the sheet). MCPOAuth.signIn sends Google's servers here.
    static func run(_ entry: MCPServerEntry) throws {
        guard let service = of(entry) else { throw MCPSession.Failure(message: L("Google 서버 주소가 아니에요.", "Not a Google server address.")) }
        let scheme = "com.googleusercontent.apps." + clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        let redirect = scheme + ":/oauth2redirect"
        let verifier = random(), state = random()
        var address = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        address.queryItems = ["client_id": clientID, "redirect_uri": redirect, "response_type": "code", "scope": service.scopes.joined(separator: " "),
                              "code_challenge": base64url(Data(SHA256.hash(data: Data(verifier.utf8)))), "code_challenge_method": "S256",
                              "state": state, "access_type": "offline", "prompt": "consent"]
            .sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let done = DispatchSemaphore(value: 0)
        var answer: Result<URL, Error> = .failure(Cancelled())
        present(address.url!, scheme) { answer = $0; done.signal() }
        done.wait()
        let back: URL
        do { back = try answer.get() } catch {
            if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin || error is Cancelled { throw Cancelled() }
            throw MCPSession.Failure(message: L("Google 로그인 창을 열지 못했어요: ", "Could not open Google's sign-in: ") + error.localizedDescription)
        }
        let items = Dictionary((URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }
        guard items["state"] == state else { throw MCPSession.Failure(message: L("로그인 응답이 이 요청과 맞지 않아요. 다시 시도해 주세요.", "The sign-in answer does not match. Try again.")) }
        if let refused = items["error"] {
            if refused == "access_denied" { throw Cancelled() }
            throw MCPSession.Failure(message: L("Google이 로그인을 거절했어요: ", "Google refused the sign-in: ") + refused)
        }
        guard let code = items["code"], !code.isEmpty else { throw MCPSession.Failure(message: L("로그인 응답에 코드가 없어요.", "The sign-in answer has no code.")) }
        let (status, json) = try post(tokenURL, ["client_id": clientID, "code": code, "code_verifier": verifier,
                                                 "grant_type": "authorization_code", "redirect_uri": redirect])
        guard status == 200, let access = json["access_token"] as? String, !access.isEmpty else {
            throw MCPSession.Failure(message: L("Google에서 로그인을 받지 못했어요", "Google gave no sign-in") + " (HTTP \(status)" + ((json["error"] as? String).map { ", " + $0 } ?? "") + ")")
        }
        // No `resource` and no `scope` on refresh: Google's token endpoint takes neither for this client.
        var saved = MCPOAuth.Saved(serverURL: service.url, issuer: issuer, tokenEndpoint: tokenURL.absoluteString, resource: "", clientID: clientID,
                                   authMethod: "none", redirect: redirect, registered: false, scope: nil)
        saved.access = access
        saved.refresh = json["refresh_token"] as? String
        saved.expires = (json["expires_in"] as? NSNumber).map { Date().timeIntervalSince1970 + $0.doubleValue }
        saved.account = (json["id_token"] as? String).flatMap(email)
        try MCPOAuth.keep(saved, entry.name)
    }

    /// The e-mail in an ID token's payload, only to show it (the token came straight from Google over TLS).
    static func email(_ idToken: String) -> String? {
        let parts = idToken.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var text = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text), let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return json["email"] as? String
    }

    private static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64url(Data(bytes))
    }
    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

// The Mac's own sign-in sheet over the app's window (it closes itself when Google answers). One at a time.
final class SignInSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private static var current: SignInSheet?
    private var session: ASWebAuthenticationSession?

    static func start(_ link: URL, scheme: String, done: @escaping (Result<URL, Error>) -> Void) {
        current?.session?.cancel()
        let sheet = SignInSheet()
        let session = ASWebAuthenticationSession(url: link, callbackURLScheme: scheme) { url, error in
            current = nil
            if let url { done(.success(url)) } else { done(.failure(error ?? GoogleMCP.Cancelled())) }
        }
        session.presentationContextProvider = sheet
        sheet.session = session
        current = sheet
        NSApp.activate(ignoringOtherApps: true)
        if !session.start() { current = nil; done(.failure(GoogleMCP.Cancelled())) }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeKey } ?? NSWindow()
    }
}
