import Foundation
import CoreGraphics
import AIAccounts
import AILocalization
import AIModels

// ModelHub API v1 operation handlers for ModelHubServer.
// Enforces fail-closed auth, scope checks, server-only RunConditions (no tools, no folders, no web),
// school/Enterprise exclusion for screen operations, and automatic cleanup on disconnect.
extension ModelHubServer {
    func dispatch(_ req: ModelHubRequest, on conn: Connection, cancel: RunCancellation) {
        if req.op == "hello" {
            handleHello(req, on: conn, cancel: cancel)
            return
        }
        guard let client = conn.client else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.unauthorized, message: "Authenticate with hello first"))
            return
        }
        if authorizer.isRevoked(clientID: client.id) {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.unauthorized, message: "Client access has been revoked"))
            conn.closeNow()
            return
        }
        // A previous id is only a hint for models.pick. Inference always runs the explicit, authorized ref.
        if req.op == "models.pick" || req.op == "infer.run",
           let previous = req.params?["previous"], previous != .null, previous.stringValue == nil {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "previous must be an account id"))
            return
        }
        switch req.op {
        case "status": handleStatus(req, on: conn)
        case "models.list": handleModelsList(req, on: conn)
        case "models.refresh": handleModelsRefresh(req, on: conn)
        case "models.pick": handleModelsPick(req, on: conn)
        case "infer.warm": handleInferWarm(req, client: client, on: conn)
        case "infer.dropCaller": handleInferDropCaller(req, on: conn)
        case "infer.run": handleInferRun(req, client: client, on: conn, cancel: cancel)
        case "screen.session.start": handleScreenSessionStart(req, client: client, on: conn, cancel: cancel)
        case "screen.session.stop": handleScreenSessionStop(req, on: conn)
        case "screen.session.keyframe": handleScreenSessionKeyframe(req, client: client, on: conn, cancel: cancel)
        case "screen.session.delta": handleScreenSessionDelta(req, client: client, on: conn, cancel: cancel)
        case "screen.session.decide": handleScreenSessionDecide(req, client: client, on: conn, cancel: cancel)
        case "screen.session.checkpoint": handleScreenSessionCheckpoint(req, client: client, on: conn, restore: false, cancel: cancel)
        case "screen.session.restore": handleScreenSessionCheckpoint(req, client: client, on: conn, restore: true, cancel: cancel)
        case "screen.session.reset": handleScreenSessionReset(req, client: client, on: conn, cancel: cancel)
        case "screen.session.score": handleScreenSessionScore(req, client: client, on: conn, cancel: cancel)
        case "screen.engine.install": handleScreenEngineInstall(req, client: client, on: conn, cancel: cancel)
        case "screen.model.pull": handleScreenModelPull(req, client: client, on: conn, cancel: cancel)
        default:
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.notFound, message: "Unknown op: \(req.op)"))
        }
    }

    // MARK: - Handshake & Status

    private func handleHello(_ req: ModelHubRequest, on conn: Connection, cancel: RunCancellation) {
        let p = req.params ?? [:]
        guard let version = p["protocol"]?.intValue else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Missing protocol version"))
            return
        }
        guard version == ModelHubWire.protocolVersion else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.protocolMismatch,
                                 message: "Unsupported protocol version \(version); expected \(ModelHubWire.protocolVersion)"))
            return
        }
        let rawName = p["appName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let appName = rawName.isEmpty ? conn.peer.bundleID : String(rawName.prefix(80))
        let token = p["token"]?.stringValue
        switch authorizer.authenticate(peer: conn.peer, appName: appName, token: token, cancel: cancel) {
        case .denied(let code, let message):
            _ = conn.send(.error(id: req.id, code: code, message: message))
            conn.closeNow()
        case .approved(let client, let issuedToken):
            conn.setClient(client)
            var payload: [String: ModelHubJSON] = [
                "protocol": .int(ModelHubWire.protocolVersion),
                "serverVersion": .string(ModelHubWire.serverVersion),
                "clientId": .string(client.id),
                "scopes": .array(client.scopes.map { .string($0) })
            ]
            if let issuedToken { payload["issuedToken"] = .string(issuedToken) }
            _ = conn.send(.ok(id: req.id, data: .object(payload)))
        }
    }

    private func handleStatus(_ req: ModelHubRequest, on conn: Connection) {
        let load = LocalLoadDTO(ModelHub.localLoad)
        let defaultModel = ModelRefDTO(ModelHub.screenModel)
        var obj: [String: ModelHubJSON] = [
            "online": .bool(ModelHub.online),
            "screenEngineReady": .bool(ModelHub.screenEngineReady),
            "screenIsOn": .bool(ModelHub.screenIsOn)
        ]
        if let encoded = try? ModelHubJSON.from(defaultModel) { obj["defaultScreenModel"] = encoded }
        if let encoded = try? ModelHubJSON.from(load) { obj["localLoad"] = encoded }
        _ = conn.send(.ok(id: req.id, data: .object(obj)))
    }

    // MARK: - Models

    private func parseModelAsk(_ p: [String: ModelHubJSON], allowed: Set<String>? = nil,
                               scores: [String: Double]? = nil) -> (role: ModelRole, ask: ModelAsk, screenPurpose: Bool) {
        let purpose = p["purpose"]?.stringValue ?? "screen"
        let screenPurpose = purpose == "screen"
        let role: ModelRole = screenPurpose ? .eyeStep : .chatJudge
        let needRaw = p["need"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let need = Set(needRaw.compactMap(ModelInfoDTO.parseAbility))
        let skip = Set(p["skip"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        var ask = ModelAsk(need: need, allowed: { [authorizer] account in
            if account.isLocal { return true }
            if account.isSchool || allowed?.contains(account.id) == false { return false }
            return screenPurpose ? authorizer.allowedForScreen(account) : true
        }, skip: skip, previous: p["previous"]?.stringValue)
        if let scores {
            ask.score = { row in
                guard case .cloud(_, let model?, _) = row.ref else { return nil }
                return scores[model]
            }
        }
        return (role, ask, screenPurpose)
    }

    private func handleModelsList(_ req: ModelHubRequest, on conn: Connection) {
        let p = req.params ?? [:]
        let (role, ask, screenPurpose) = parseModelAsk(p)
        let snap = ModelHub.snapshot()
        // Never expose school/work accounts as usable external client candidates regardless of purpose.
        let allowedAccounts = snap.accounts.filter { !$0.isSchool }
        let candidates = ModelHub.candidates(role, ask, accounts: allowedAccounts, usage: snap.usage)
        let accountsDTO = snap.accounts.map(ModelAccountDTO.init)
        let modelsDTO = candidates.map(ModelInfoDTO.init)
        let excluded: [ModelHubJSON] = screenPurpose
            ? ScreenCloudPolicy.excluded(snap.accounts).map { pair in
                .object(["accountId": .string(pair.account.id), "name": .string(pair.account.name), "why": .string(pair.why)])
            }
            : snap.accounts.filter(\.isSchool).map { acc in
                .object(["accountId": .string(acc.id), "name": .string(acc.name),
                         "why": .string(L("학교·회사 계정은 외부 앱에서 쓸 수 없어요", "School and work accounts are excluded for external apps"))])
            }
        var obj: [String: ModelHubJSON] = ["excluded": .array(excluded)]
        if let a = try? ModelHubJSON.from(accountsDTO) { obj["accounts"] = a }
        if let m = try? ModelHubJSON.from(modelsDTO) { obj["models"] = m }
        _ = conn.send(.ok(id: req.id, data: .object(obj)))
    }

    private func handleModelsRefresh(_ req: ModelHubRequest, on conn: Connection) {
        let p = req.params ?? [:]
        let accountID = p["accountId"]?.stringValue
        let force = p["force"]?.boolValue ?? false
        let snap = ModelHub.snapshot()
        let targets: [Account]
        if let accountID, !accountID.isEmpty {
            guard let found = snap.accounts.first(where: { $0.id == accountID }) else {
                _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.notFound, message: "Account not found"))
                return
            }
            if found.isSchool {
                _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.forbidden,
                                     message: L("학교·회사 계정은 외부 앱에서 쓸 수 없어요", "School and work accounts are excluded for external apps")))
                return
            }
            targets = [found]
        } else {
            targets = snap.accounts.filter { $0.isCloud && !$0.isSchool && ModelHub.canRefreshModels($0) }
        }
        var count = 0
        for account in targets where ModelHub.canRefreshModels(account) {
            ModelHub.refreshModels(account, force: force)
            count += 1
        }
        _ = conn.send(.ok(id: req.id, data: .object(["refreshed": .int(count)])))
    }

    private func handleModelsPick(_ req: ModelHubRequest, on conn: Connection) {
        let p = req.params ?? [:]
        guard let choiceJSON = p["choice"],
              let choiceDTO = try? choiceJSON.decode(ModelHubChoiceDTO.self),
              let choice = choiceDTO.modelChoice else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Invalid or missing choice"))
            return
        }
        let allowed: Set<String>?, scores: [String: Double]?
        do {
            allowed = try p["allowed"]?.decode(Set<String>.self)
            scores = try p["scores"]?.decode([String: Double].self)
        } catch {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Invalid allowed or scores"))
            return
        }
        let (role, ask, _) = parseModelAsk(p, allowed: allowed, scores: scores)
        let probe = p["probe"]?.boolValue ?? false
        let snap = ModelHub.snapshot()
        if case .fixed(.cloud(let accountID, _, _)) = choice,
           let account = snap.accounts.first(where: { $0.id == accountID }), account.isSchool {
            _ = conn.send(.ok(id: req.id, data: .object([
                "status": .string("unavailable"),
                "unavailable": .string(L("학교·회사 계정은 외부 앱에서 쓸 수 없어요", "School and work accounts are excluded for external apps"))
            ])))
            return
        }
        let pick = ModelHub.pick(role, ask, accounts: snap.accounts.filter { !$0.isSchool }, usage: snap.usage, probe: probe, choice: choice)
        switch pick {
        case .picked(let info, let note):
            var obj: [String: ModelHubJSON] = ["status": .string("picked")]
            if let encoded = try? ModelHubJSON.from(ModelInfoDTO(info)) { obj["picked"] = encoded }
            if let note { obj["note"] = .string(note) }
            _ = conn.send(.ok(id: req.id, data: .object(obj)))
        case .unavailable(let reason):
            _ = conn.send(.ok(id: req.id, data: .object(["status": .string("unavailable"), "unavailable": .string(reason)])))
        case .none(let reason):
            _ = conn.send(.ok(id: req.id, data: .object(["status": .string("none"), "unavailable": .string(reason)])))
        }
    }

    // MARK: - Inference (Cloud & General)

    /// Builds strictly pure inference RunConditions on the server: no tools, no folders, no web, no permissions.
    private func serverRunConditions(for ref: ModelRef, client: ModelHubClientRecord) -> RunConditions {
        var run = RunConditions()
        if case .cloud(let id, _, _) = ref, let account = ModelHub.account(id) {
            run.prefix = authorizer.extraPrefix(for: account) + ModelHub.plainPrefix(account)
        }
        // Force-strip every privileged field unconditionally.
        run.folders = nil
        run.screenTools = nil
        run.permission = nil
        run.steering = nil
        run.hands = nil
        run.readSkill = nil
        run.editSkill = nil
        run.wrapper = nil
        run.processGroup = false
        run.usageKind = "external:" + client.id
        return run
    }

    private func validateInferencePolicy(ref: ModelRef, purpose: String, hasImages: Bool, client: ModelHubClientRecord) -> ModelHubWireError? {
        let needsScreen = purpose == "screen" || hasImages
        if needsScreen && !client.scopes.contains("screen") {
            return ModelHubWireError(ModelHubErrorCode.forbidden, "Client lacks screen scope")
        }
        if hasImages && !client.scopes.contains("vision") {
            return ModelHubWireError(ModelHubErrorCode.forbidden, "Client lacks vision scope")
        }
        if !needsScreen && !client.scopes.contains("text") {
            return ModelHubWireError(ModelHubErrorCode.forbidden, "Client lacks text scope")
        }
        if case .cloud(let accountID, _, _) = ref {
            guard let account = ModelHub.account(accountID) else {
                return ModelHubWireError(ModelHubErrorCode.notFound, L("계정이 없어요 (삭제됨)", "The account is gone"))
            }
            if account.isSchool {
                return ModelHubWireError(ModelHubErrorCode.forbidden, L("학교·회사 계정은 외부 앱에서 쓸 수 없어요", "School and work accounts are excluded for external apps"))
            }
            if needsScreen && !authorizer.allowedForScreen(account) {
                return ModelHubWireError(ModelHubErrorCode.forbidden, L("AI별 권한에서 '화면'이 꺼져 있어요", "Screen is off in AI Settings"))
            }
        }
        return nil
    }

    private func handleInferWarm(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection) {
        let p = req.params ?? [:]
        guard let callerId = p["callerId"]?.stringValue, !callerId.isEmpty, callerId.count <= 128,
              let refJSON = p["ref"], let refDTO = try? refJSON.decode(ModelRefDTO.self), let ref = refDTO.modelRef else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Invalid callerId or ref"))
            return
        }
        let purpose = p["purpose"]?.stringValue ?? "screen"
        if let err = validateInferencePolicy(ref: ref, purpose: purpose, hasImages: purpose == "screen", client: client) {
            _ = conn.send(.error(id: req.id, code: err.code, message: err.message))
            return
        }
        let run = serverRunConditions(for: ref, client: client)
        let caller = screenCallerFactory?(ref, run) ?? ModelHub.screenCaller(ref, run: run)
        conn.storeCaller(callerId, caller)
        caller.warm()
        _ = conn.send(.ok(id: req.id, data: .object(["callerId": .string(callerId)])))
    }

    private func handleInferDropCaller(_ req: ModelHubRequest, on conn: Connection) {
        let callerId = req.params?["callerId"]?.stringValue ?? ""
        guard !callerId.isEmpty else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Missing callerId"))
            return
        }
        let dropped = conn.dropCaller(callerId)
        _ = conn.send(.ok(id: req.id, data: .object(["dropped": .bool(dropped)])))
    }

    private func handleInferRun(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection, cancel: RunCancellation) {
        let p = req.params ?? [:]
        guard let refJSON = p["ref"], let refDTO = try? refJSON.decode(ModelRefDTO.self), let ref = refDTO.modelRef,
              let prompt = p["prompt"]?.stringValue, !prompt.isEmpty else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "infer.run requires ref and prompt"))
            return
        }
        let purpose = p["purpose"]?.stringValue ?? "screen"
        let ephemeral = p["ephemeral"]?.boolValue ?? true
        let wantStream = p["stream"]?.boolValue ?? true
        let callerId = p["callerId"]?.stringValue
        let timeoutSec = min(max(p["timeoutSec"]?.doubleValue ?? 120, 1), 600)

        var imageBytes: [Data] = []
        var totalImageBytes = 0
        if let rawImages = p["images"] {
            guard let inputs = try? rawImages.decode([ModelHubImageInput].self),
                  inputs.count <= ModelHubWire.maxImagesPerRequest else {
                _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest,
                                     message: "At most \(ModelHubWire.maxImagesPerRequest) valid images allowed"))
                return
            }
            for input in inputs {
                switch ModelHubWire.loadImage(input, peerUID: conn.peer.uid) {
                case .failure(let err):
                    _ = conn.send(.error(id: req.id, code: err.code, message: err.message))
                    return
                case .success(let bytes):
                    totalImageBytes += bytes.count
                    if totalImageBytes > ModelHubWire.maxImageBytes {
                        _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.frameTooLarge,
                                             message: "Total image size exceeds \(ModelHubWire.maxImageBytes) bytes"))
                        return
                    }
                    imageBytes.append(bytes)
                }
            }
        }
        if let err = validateInferencePolicy(ref: ref, purpose: purpose, hasImages: !imageBytes.isEmpty, client: client) {
            _ = conn.send(.error(id: req.id, code: err.code, message: err.message))
            return
        }

        let run = serverRunConditions(for: ref, client: client)
        let onEvent: (String) -> Void = { name in _ = conn.send(.event(id: req.id, name: name)) }
        let onText: ((String) -> Void)? = wantStream ? { text in _ = conn.send(.chunk(id: req.id, text: text)) } : nil

        let result: Result<String, ModelFailure>
        if purpose == "screen", ephemeral, !imageBytes.isEmpty {
            do {
                if let callerId, let existing = conn.caller(callerId), existing.ref == ref {
                    result = try existing.send(prompt: prompt, images: imageBytes, timeout: timeoutSec,
                                               cancel: cancel, event: onEvent, onText: onText)
                } else {
                    let caller = screenCallerFactory?(ref, run) ?? ModelHub.screenCaller(ref, run: run)
                    result = try caller.send(prompt: prompt, images: imageBytes, timeout: timeoutSec,
                                             cancel: cancel, event: onEvent, onText: onText)
                }
            } catch {
                _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.failed, message: error.localizedDescription))
                return
            }
        } else {
            do {
                result = try withTempImages(imageBytes) { urls in
                    let request = ModelRequest(prompt: prompt, images: urls, web: false, session: nil,
                                               timeout: timeoutSec, run: run, ephemeral: ephemeral)
                    if let onText {
                        return ModelHub.stream(ref, request, cancel: cancel, onText: onText)
                    }
                    return ModelHub.ask(ref, request, cancel: cancel)
                }
            } catch {
                _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.failed, message: error.localizedDescription))
                return
            }
        }

        switch result {
        case .success(let text):
            var data: [String: ModelHubJSON] = ["text": .string(text)]
            if case .cloud(_, let model, _) = ref, let model { data["model"] = .string(model) }
            else if case .local(let id) = ref { data["model"] = .string(id) }
            _ = conn.send(.ok(id: req.id, data: .object(data)))
        case .failure(let failure):
            if cancel.isCancelled {
                _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled"))
            } else {
                switch failure {
                case .timedOut:
                    _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.timeout, message: "Model request timed out"))
                case .missingTool:
                    _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.unavailable, message: "Missing CLI tool"))
                case .failed(let why):
                    _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.failed, message: why))
                }
            }
        }
    }

    private func withTempImages<T>(_ images: [Data], index: Int = 0, urls: [URL] = [], _ body: ([URL]) throws -> T) throws -> T {
        if index >= images.count { return try body(urls) }
        return try ModelHub.withTemporaryImage(images[index], prefix: "mh", name: "img-\(index).png") { url in
            try withTempImages(images, index: index + 1, urls: urls + [url], body)
        }
    }

    // MARK: - Local Screen Sessions (mlx_eye, 4-A)

    private func requireLocalScreenScope(_ client: ModelHubClientRecord, req: ModelHubRequest, on conn: Connection) -> Bool {
        guard client.scopes.contains("local_screen") else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.forbidden, message: "Client lacks local_screen scope"))
            return false
        }
        return true
    }

    private func handleScreenSessionStart(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection, cancel: RunCancellation) {
        guard requireLocalScreenScope(client, req: req, on: conn) else { return }
        let p = req.params ?? [:]
        guard let sessionId = p["sessionId"]?.stringValue, !sessionId.isEmpty, sessionId.count <= 128 else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Missing sessionId"))
            return
        }
        let ref: ModelRef
        if let refJSON = p["ref"] {
            guard let parsed = (try? refJSON.decode(ModelRefDTO.self))?.modelRef else {
                _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Invalid ref"))
                return
            }
            ref = parsed
        } else {
            ref = ModelHub.screenModel
        }
        guard let session = screenSessionFactory?(ref) ?? ModelHub.screenSession(ref) else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Not a local screen model"))
            return
        }
        if let why = session.start(cancel: cancel, progress: { text in
            _ = conn.send(.progress(id: req.id, text: text))
        }) {
            let code = cancel.isCancelled ? ModelHubErrorCode.cancelled : ModelHubErrorCode.failed
            _ = conn.send(.error(id: req.id, code: code, message: why))
            return
        }
        conn.storeSession(sessionId, session)
        var obj: [String: ModelHubJSON] = ["sessionId": .string(sessionId)]
        if let profile = try? ModelHubJSON.from(ScreenProfileDTO(session.profile)) { obj["profile"] = profile }
        _ = conn.send(.ok(id: req.id, data: .object(obj)))
    }

    private func handleScreenSessionStop(_ req: ModelHubRequest, on conn: Connection) {
        guard let sessionId = req.params?["sessionId"]?.stringValue, !sessionId.isEmpty else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Missing sessionId"))
            return
        }
        let stopped = conn.dropSession(sessionId)
        _ = conn.send(.ok(id: req.id, data: .object(["stopped": .bool(stopped)])))
    }

    private func lookupSession(_ req: ModelHubRequest, on conn: Connection) -> ScreenModelSession? {
        guard let sessionId = req.params?["sessionId"]?.stringValue, !sessionId.isEmpty else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Missing sessionId"))
            return nil
        }
        guard let session = conn.session(sessionId) else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.notFound, message: "Screen session not found"))
            return nil
        }
        return session
    }

    private func sendScreenResult<T: Encodable>(_ result: Result<T, ScreenFailure>, req: ModelHubRequest, on conn: Connection,
                                                cancel: RunCancellation) {
        if cancel.isCancelled {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled"))
            return
        }
        switch result {
        case .success(let value):
            guard let json = try? ModelHubJSON.from(value) else {
                _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.failed, message: "Encoding screen response failed"))
                return
            }
            _ = conn.send(.ok(id: req.id, data: json))
        case .failure(let failure):
            let code = failure.unsupported ? ModelHubErrorCode.unsupported : ModelHubErrorCode.failed
            _ = conn.send(.error(id: req.id, code: code, message: failure.message))
        }
    }

    private func handleScreenSessionKeyframe(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection, cancel: RunCancellation) {
        guard requireLocalScreenScope(client, req: req, on: conn), let session = lookupSession(req, on: conn) else { return }
        if cancel.isCancelled { _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled")); return }
        let p = req.params ?? [:]
        guard let imgJSON = p["image"], let imgInput = try? imgJSON.decode(ModelHubImageInput.self),
              let screenJSON = p["screen"], let screen = try? screenJSON.decode(ScreenSizeDTO.self),
              let budget = p["budget"]?.intValue, budget > 0 else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Invalid keyframe parameters"))
            return
        }
        let priority = (p["priority"]?.stringValue).flatMap(ScreenPriority.init(rawValue:)) ?? .normal
        let instructions = p["instructions"]?.stringValue ?? ""
        let saveCheckpoint = p["saveCheckpoint"]?.stringValue
        switch ModelHubWire.loadImage(imgInput, peerUID: conn.peer.uid) {
        case .failure(let err):
            _ = conn.send(.error(id: req.id, code: err.code, message: err.message))
        case .success(let png):
            let raw = (session as? CancellableScreenModelSession)?.keyframe(png: png, screen: screen.cgSize, budget: budget,
                                                                            priority: priority, instructions: instructions,
                                                                            saveCheckpoint: saveCheckpoint, cancel: cancel)
                ?? session.keyframe(png: png, screen: screen.cgSize, budget: budget, priority: priority,
                                    instructions: instructions, saveCheckpoint: saveCheckpoint)
            sendScreenResult(raw.map(ScreenFeedDTO.init), req: req, on: conn, cancel: cancel)
        }
    }

    private func handleScreenSessionDelta(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection, cancel: RunCancellation) {
        guard requireLocalScreenScope(client, req: req, on: conn), let session = lookupSession(req, on: conn) else { return }
        if cancel.isCancelled { _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled")); return }
        let p = req.params ?? [:]
        guard let cropsJSON = p["crops"], let inputs = try? cropsJSON.decode([ModelHubCropInput].self), !inputs.isEmpty,
              inputs.count <= ModelHubWire.maxImagesPerRequest, let budget = p["budget"]?.intValue, budget > 0 else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest,
                                 message: "Invalid delta parameters (1..\(ModelHubWire.maxImagesPerRequest) crops required)"))
            return
        }
        let priority = (p["priority"]?.stringValue).flatMap(ScreenPriority.init(rawValue:)) ?? .normal
        let allowMulti = p["allowMulti"]?.boolValue ?? true
        let saveCheckpoint = p["saveCheckpoint"]?.stringValue
        var crops: [(png: Data, rect: CGRect)] = []
        var totalBytes = 0
        for item in inputs {
            if cancel.isCancelled { _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled")); return }
            switch ModelHubWire.loadImage(item.image, peerUID: conn.peer.uid) {
            case .failure(let err):
                _ = conn.send(.error(id: req.id, code: err.code, message: err.message))
                return
            case .success(let png):
                totalBytes += png.count
                if totalBytes > ModelHubWire.maxImageBytes {
                    _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.frameTooLarge,
                                         message: "Total delta image size exceeds \(ModelHubWire.maxImageBytes) bytes"))
                    return
                }
                crops.append((png: png, rect: item.rect.cgRect))
            }
        }
        let raw = (session as? CancellableScreenModelSession)?.delta(crops, priority: priority, budget: budget,
                                                                     allowMulti: allowMulti, saveCheckpoint: saveCheckpoint, cancel: cancel)
            ?? session.delta(crops, priority: priority, budget: budget, allowMulti: allowMulti, saveCheckpoint: saveCheckpoint)
        sendScreenResult(raw.map(ScreenFeedDTO.init), req: req, on: conn, cancel: cancel)
    }

    private func handleScreenSessionDecide(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection, cancel: RunCancellation) {
        guard requireLocalScreenScope(client, req: req, on: conn), let session = lookupSession(req, on: conn) else { return }
        if cancel.isCancelled { _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled")); return }
        let p = req.params ?? [:]
        guard let goal = p["goal"]?.stringValue, !goal.isEmpty else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Missing goal"))
            return
        }
        let note = p["note"]?.stringValue ?? ""
        let maxTokens = min(max(p["maxTokens"]?.intValue ?? 96, 1), 2048)
        let fromCheckpoint = p["fromCheckpoint"]?.stringValue
        let restoreAfter = p["restoreAfter"]?.boolValue ?? false
        let raw = (session as? CancellableScreenModelSession)?.decide(goal: goal, note: note, maxTokens: maxTokens,
                                                                      fromCheckpoint: fromCheckpoint, restoreAfter: restoreAfter, cancel: cancel)
            ?? session.decide(goal: goal, note: note, maxTokens: maxTokens, fromCheckpoint: fromCheckpoint, restoreAfter: restoreAfter)
        sendScreenResult(raw.map(ScreenAnswerDTO.init), req: req, on: conn, cancel: cancel)
    }

    private func handleScreenSessionCheckpoint(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection,
                                               restore: Bool, cancel: RunCancellation) {
        guard requireLocalScreenScope(client, req: req, on: conn), let session = lookupSession(req, on: conn) else { return }
        if cancel.isCancelled { _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled")); return }
        guard let name = req.params?["name"]?.stringValue, !name.isEmpty else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Missing checkpoint name"))
            return
        }
        let res: Result<Int, ScreenFailure>
        if let cs = session as? CancellableScreenModelSession {
            res = restore ? cs.restore(name, cancel: cancel) : cs.checkpoint(name, cancel: cancel)
        } else {
            res = restore ? session.restore(name) : session.checkpoint(name)
        }
        if cancel.isCancelled { _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled")); return }
        switch res {
        case .success(let tokens):
            _ = conn.send(.ok(id: req.id, data: .object(["tokens": .int(tokens)])))
        case .failure(let failure):
            _ = conn.send(.error(id: req.id, code: failure.unsupported ? ModelHubErrorCode.unsupported : ModelHubErrorCode.failed, message: failure.message))
        }
    }

    private func handleScreenSessionReset(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection, cancel: RunCancellation) {
        guard requireLocalScreenScope(client, req: req, on: conn), let session = lookupSession(req, on: conn) else { return }
        if cancel.isCancelled { _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled")); return }
        session.reset()
        _ = conn.send(.ok(id: req.id))
    }

    private func handleScreenSessionScore(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection, cancel: RunCancellation) {
        guard requireLocalScreenScope(client, req: req, on: conn), let session = lookupSession(req, on: conn) else { return }
        if cancel.isCancelled { _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled")); return }
        let p = req.params ?? [:]
        guard let candidates = p["candidates"]?.arrayValue?.compactMap(\.stringValue), !candidates.isEmpty,
              let question = p["question"]?.stringValue, !question.isEmpty else {
            _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Missing candidates or question"))
            return
        }
        let fromCheckpoint = p["fromCheckpoint"]?.stringValue
        let raw = (session as? CancellableScreenModelSession)?.score(candidates, question: question, fromCheckpoint: fromCheckpoint, cancel: cancel)
            ?? session.score(candidates, question: question, fromCheckpoint: fromCheckpoint)
        sendScreenResult(raw.map(ScreenScoresDTO.init), req: req, on: conn, cancel: cancel)
    }

    private func handleScreenEngineInstall(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection, cancel: RunCancellation) {
        guard requireLocalScreenScope(client, req: req, on: conn) else { return }
        if cancel.isCancelled { _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.cancelled, message: "Cancelled")); return }
        if let why = ModelHub.installScreenEngine(progress: { text in
            _ = conn.send(.progress(id: req.id, text: text))
        }) {
            let code = cancel.isCancelled ? ModelHubErrorCode.cancelled : ModelHubErrorCode.failed
            _ = conn.send(.error(id: req.id, code: code, message: why))
        } else {
            _ = conn.send(.ok(id: req.id))
        }
    }

    private func handleScreenModelPull(_ req: ModelHubRequest, client: ModelHubClientRecord, on conn: Connection, cancel: RunCancellation) {
        guard requireLocalScreenScope(client, req: req, on: conn) else { return }
        let ref: ModelRef
        if let refJSON = req.params?["ref"] {
            guard let parsed = (try? refJSON.decode(ModelRefDTO.self))?.modelRef else {
                _ = conn.send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Invalid ref"))
                return
            }
            ref = parsed
        } else {
            ref = ModelHub.screenModel
        }
        if let why = ModelHub.pullScreenModel(ref, cancel: cancel, progress: { fraction in
            _ = conn.send(.progress(id: req.id, fraction: fraction))
        }) {
            let code = cancel.isCancelled ? ModelHubErrorCode.cancelled : ModelHubErrorCode.failed
            _ = conn.send(.error(id: req.id, code: code, message: why))
        } else {
            _ = conn.send(.ok(id: req.id))
        }
    }
}
