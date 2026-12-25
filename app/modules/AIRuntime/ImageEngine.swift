import Foundation
import CoreGraphics
import ImageIO
import AIAccounts
import AILocalization
import AIModels

// Pictures drawn on this Mac by the app's own MLX picture engine (app resources `mlx_image`, run by mlx_cluster.py
// `serve --engine image`). Its server is a local server entry like an MLX model (LocalServer.swift): it takes the local
// model's turn (`LocalModel.gate`), every other local model leaves memory first, and it stops after the keep time.
// Converted models live in `<model folder>/huggingface-hub/mlx-images/<owner>--<name>` with manifest.json written last,
// so moving the model folder to another disk takes them along. Nothing falls back to a cloud AI: a picture that cannot
// be drawn here says why.
public enum ImageEngine {
    static var port = 8090                     // tests move it
    static var address: String { "http://127.0.0.1:\(port)" }
    static var folder: String { MLXCluster.hub + "/mlx-images" }
    static let format = 1                      // mlx_image/weights.py FORMAT
    static let families = ["z-image", "qwen-image-2.1"]   // mlx_image/__init__.py FAMILIES
    static var drawTimeout: TimeInterval = 20 * 60   // a first start loads 6 GB; 1024x1024 takes about 2.5 minutes here

    // The "images" list of local_models.json: picture models this app can convert and run.
    public struct Entry: Codable, Equatable {
        public let title: String
        public let repo: String
        public let sizeGB: Double              // converted (4-bit), what stays on disk
        public let downloadGB: Double          // the original, removed after conversion
        let note: String?
        let noteKo: String?
        public var summary: String { L(noteKo ?? note ?? "", note ?? "") }
    }
    private struct CatalogFile: Codable { let images: [Entry]? }
    static func decodeCatalog(_ data: Data) -> [Entry]? {
        guard let list = (try? JSONDecoder().decode(CatalogFile.self, from: data))?.images, !list.isEmpty else { return nil }
        return list
    }
    public static var catalog: [Entry] {
        for url in [LocalModel.cachedCatalog, LocalModel.bundledCatalog].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url), let list = decodeCatalog(data) { return list }
        }
        return []
    }

    // A converted model on this Mac. `supported` false: a newer app converted it (format or family unknown here).
    public struct Model: Equatable {
        public let repo: String
        public let title: String
        public let gb: Double
        public let steps: Int?
        public let size: String?
        public let shift: Double?
        public let supported: Bool
        public var img2img = false             // has the VAE encoder (converted with it, or added by Get again)
        public var can: [String] = ["draw", "img2img"]   // the manifest's "can": draw, img2img, edit, alpha
        public var multiple = 16               // width and height are multiples of this (Qwen-Image 2.1: 32)
        public var strength: Double?           // its img2img strength when none is written
        // What a picture gets when nothing is set (PictureSettings).
        public var defaults: PictureSettings.Defaults {
            .init(edge: size.flatMap { Int($0.split(separator: "x").first ?? "") } ?? 768, steps: steps ?? 8, shift: shift ?? 3, multiple: multiple,
                  strength: strength ?? PictureSettings.defaultStrength)
        }
        // The short name for --model and "model:" lines: "z-image-turbo", "qwen-image-2.1-turbo".
        public var alias: String { (repo.split(separator: "/").last.map(String.init) ?? repo).lowercased() }
        public var edits: Bool { can.contains("edit") }
    }
    // Read straight from the manifests (no helper run), so the chat's menu may ask on every redraw.
    public static func installed() -> [Model] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        return names.sorted().compactMap { name in
            guard !name.hasPrefix("."), let data = FileManager.default.contents(atPath: folder + "/" + name + "/manifest.json"),
                  let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let repo = (m["source"] as? [String: Any])?["repo"] as? String ?? name.replacingOccurrences(of: "--", with: "/")
            let defaults = m["defaults"] as? [String: Any] ?? [:]
            let supported = families.contains(m["family"] as? String ?? "") && ((m["format"] as? NSNumber)?.intValue ?? 99) <= format
            let shift = (((m["config"] as? [String: Any])?["scheduler"] as? [String: Any])?["shift"] as? NSNumber)?.doubleValue
            return Model(repo: repo, title: title(repo), gb: ((m["bytes"] as? NSNumber)?.doubleValue ?? 0) / 1e9,
                         steps: (defaults["steps"] as? NSNumber)?.intValue, size: defaults["size"] as? String, shift: shift, supported: supported,
                         img2img: (m["parts"] as? [String: Any])?["vae_encoder"] != nil,
                         can: m["can"] as? [String] ?? ["draw", "img2img"], multiple: (defaults["multiple"] as? NSNumber)?.intValue ?? 16,
                         strength: (defaults["strength"] as? NSNumber)?.doubleValue)
        }
    }
    // The default picture model (● in the models window): the `image.draw` role, else the first one this app can run.
    // Before roles it was the `pictureModel` setting: moved into the role once and left as it is for an older app.
    // A picture names another with --model / "model:"; an edit goes to the `image.edit` role's model, else one that edits
    // (model(for:)).
    public static var preferred: String? {
        get { repo(of: .imageDraw, oldKey: "pictureModel") }
        set { ModelStore.set(.imageDraw, to: newValue.map { ModelRecord.id(.image, $0) }) }
    }
    public static var preferredEdit: String? {
        get { repo(of: .imageEdit, oldKey: nil) }
        set { ModelStore.set(.imageEdit, to: newValue.map { ModelRecord.id(.image, $0) }) }
    }
    static func repo(of role: ModelRole, oldKey: String?) -> String? {
        if let oldKey { ModelStore.migrate(role, oldKey: oldKey, oldValue: UserDefaults.app.string(forKey: oldKey), engine: .image) }
        let prefix = ModelRecord.Engine.image.rawValue + ":"
        return ModelStore.model(for: role).flatMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil }
    }
    // Settings by AI → Illuminati's picture maker: where this Mac's picture model stands when an AI's reply asks for a
    // picture (Discussion.pictureDrawers). Last (the default): after the cloud picture makers with enough usage left;
    // first: before them; off: only "/draw" and a picture model picked as the chat's model draw here.
    public enum Order: String, CaseIterable { case off, last, first }
    public static var order: Order {
        get { UserDefaults.app.string(forKey: "localPictureOrder").flatMap(Order.init(rawValue:)) ?? .last }
        set { UserDefaults.app.set(newValue.rawValue, forKey: "localPictureOrder") }
    }
    public static var chosen: Model? {
        let list = installed().filter(\.supported)
        if let picked = list.first(where: { $0.repo == preferred }) { return picked }
        // Nothing picked: the catalog's order (Z-Image, the quick one, before Qwen), then any other.
        let order = catalog.map(\.repo)
        return list.min { (order.firstIndex(of: $0.repo) ?? order.count) < (order.firstIndex(of: $1.repo) ?? order.count) }
    }
    // A model by what a user or an AI wrote: its repo, title or alias, or a part of it that only one model has ("qwen").
    public static func model(named name: String) -> Model? {
        let list = installed().filter(\.supported)
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let k = key(name)
        guard !k.isEmpty else { return nil }
        if let exact = list.first(where: { key($0.repo) == k || key($0.alias) == k || key($0.title) == k }) { return exact }
        let some = list.filter { key($0.repo).contains(k) || key($0.title).contains(k) }
        return some.count == 1 ? some[0] : nil
    }
    // Which model draws a picture with these settings: the one it names, else the default. `unknown`: a name no
    // model here has (the default draws, the name is reported).
    // An edit goes to a model that edits: the named one if it does, else the default if it does, else the first one that
    // does (nil: none here).
    public static func model(for settings: PictureSettings) -> (model: Model?, unknown: String?) {
        let named = settings.model.flatMap { model(named: $0) }
        let unknown = settings.model != nil && named == nil ? settings.model : nil
        guard settings.edit == true else { return (named ?? chosen, unknown) }
        if let named, named.edits { return (named, unknown) }
        if let picked = installed().first(where: { $0.supported && $0.edits && $0.repo == preferredEdit }) { return (picked, unknown) }
        if let standard = chosen, standard.edits { return (standard, unknown) }
        return (installed().first { $0.supported && $0.edits }, unknown)
    }
    static func title(_ repo: String) -> String {
        catalog.first { $0.repo == repo }?.title ?? String(repo.split(separator: "/").last ?? Substring(repo))
    }

    static func command(repo: String) -> String {
        let quoted = "'" + repo.replacingOccurrences(of: "'", with: "") + "'"
        return "exec \"$AI_ILLUMINATI_PYTHON\" \"$AI_ILLUMINATI_MLX\" serve --engine image --model \(quoted) --port \(port)"
    }
    static func account(_ model: Model) -> Account {
        var account = LocalServer.account(title: model.title, address: address, model: model.repo, command: command(repo: model.repo))
        account.id = "mlx-image-" + model.repo.replacingOccurrences(of: "/", with: "--")   // also the log file's name
        return account
    }

    // A ```picture request for this Mac: an English paragraph and lines of their own such as "ratio: 4:3", "steps: 4",
    // "seed: 42", "size: 1024", "from: image 2", "strength: 0.5" (PictureSettings.request writes the same for "/draw … --steps 4"). A line whose value does
    // not fit is left out and named in `ignored`, so a mistake of the AI still draws, with the model's own value.
    // A line that only looks like one ("Size: large") stays in the prompt.
    static let ratios = PictureSettings.ratios
    struct Parsed: Equatable {
        var prompt: String
        var settings: PictureSettings
        var ignored: [String]
        var ratio: String? { settings.ratio }
    }
    static func parse(_ request: String) -> Parsed {
        var settings = PictureSettings(), ignored: [String] = [], lines: [String] = []
        let patterns = [("ar", #"^(?i)(aspect\s*)?ratio\s*:\s*(\d+\s*:\s*\d+)\s*$"#), ("size", #"^(?i)size\s*:\s*(\d+(\s*[x×*]\s*\d+)?)\s*$"#),
                        ("steps", #"^(?i)steps\s*:\s*(\d+)\s*$"#), ("seed", #"^(?i)seed\s*:\s*(\d+)\s*$"#),
                        ("shift", #"^(?i)shift\s*:\s*(\d+(\.\d+)?)\s*$"#), ("strength", #"^(?i)strength\s*:\s*(\d*(\.\d+)?)\s*$"#),
                        ("from", #"^(?i)from\s*:\s*(\S+(\s*#?\d+)?)\s*$"#), ("edit", #"^(?i)edit\s*:\s*(\S+(\s*#?\d+)?)\s*$"#),
                        ("model", #"^(?i)model\s*:\s*(\S+)\s*$"#)]
        for line in request.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if let (name, _) = patterns.first(where: { text.range(of: $0.1, options: .regularExpression) != nil }) {
                let value = text[text.index(after: text.firstIndex(of: ":")!)...].replacingOccurrences(of: " ", with: "")
                var tried = settings
                if tried.set(name, value) == nil { settings = tried } else { ignored.append((name == "ar" ? "ratio" : name) + " " + value) }
                continue
            }
            if !text.isEmpty { lines.append(text) }
        }
        // Lenient where the user's own "/draw" is strict: the exact size wins over a ratio, a size too big is left out.
        if let ratio = settings.ratio, PictureSettings.exact(settings.size) != nil { ignored.append("ratio " + ratio); settings.ratio = nil }
        if let size = settings.size, settings.pixels() == nil { ignored.append("size " + size); settings.size = nil }
        return Parsed(prompt: lines.joined(separator: " "), settings: settings, ignored: ignored)
    }

    // The starting picture an AI's block names ("from: image 2" → "image 2"), for the chat to find before it draws.
    public static func startingPicture(_ request: String) -> String? { parse(request).settings.from }

    // A drawn picture and what it really used (the value ModelHub.draw gives, A10).
    public typealias Picture = ModelPicture

    // One picture: PNG data and its settings, or why not. `progress(step, of)` after each step; a cancel ends the
    // request, and the server stops at the next step.
    // `source`: the starting picture of img2img (an attached photo or one found in the chat for "from:"), cropped to the
    // picture's shape and scaled here. A request with "from:" but no source draws from its words, the line named in `ignored`.
    public static func draw(_ request: String, source: URL? = nil, cancellation: DebateCancellation?, progress: ((AnswerProgress) -> Void)?,
                            steps: ((Int, Int) -> Void)? = nil) -> Result<Picture, Answerer.Failure> {
        draw(request, repo: nil, source: source, cancellation: cancellation, progress: progress, steps: steps)
    }
    // `repo`: the model ModelHub.draw was given, in place of the one the request names or the default.
    static func draw(_ request: String, repo: String?, source: URL?, cancellation: DebateCancellation?, progress: ((AnswerProgress) -> Void)?,
                     steps: ((Int, Int) -> Void)?) -> Result<Picture, Answerer.Failure> {
        guard LocalModel.enabled else {
            return .failure(.failed(L("내 Mac 모델이 꺼져 있어요. 메뉴 막대나 설정에서 켤 수 있어요.", "Models on this Mac are turned off. Turn them on from the menu bar or Settings.")))
        }
        guard let standard = chosen else {
            return .failure(.failed(installed().isEmpty ? L("이 Mac에 그림 모델이 없어요. 모델 창의 MLX 그림 모델에서 받아 주세요.", "No picture model on this Mac. Get one in the models window (MLX picture models).")
                                    : L("이 그림 모델은 새 앱이 받은 형식이에요. 앱을 업데이트해 주세요.", "This picture model was converted by a newer app. Update the app.")))
        }
        var parsed = parse(request)
        let prompt = parsed.prompt
        guard !prompt.isEmpty else { return .failure(.failed(L("그림 설명이 비어 있어요.", "The picture request is empty."))) }
        if let repo { parsed.settings.model = repo }
        let (picked, unknown) = model(for: parsed.settings)
        if let unknown { parsed.ignored.append("model " + unknown) }
        let edit = parsed.settings.edit == true
        if edit, picked == nil {
            return .failure(.failed(L("말로 고칠 수 있는 그림 모델이 없어요. 모델 창의 MLX 그림 모델에서 Qwen-Image 2.1 Turbo를 받아 주세요.",
                                      "No picture model here edits by words. Get Qwen-Image 2.1 Turbo in the models window (MLX picture models).")))
        }
        if edit, source == nil {
            return .failure(.failed(L("고칠 그림을 찾지 못했어요. 채팅의 그림 번호(--edit 3)나 사진 1장을 주세요.",
                                      "The picture to edit is missing. Name a picture of the chat (--edit 3) or attach one photo.")))
        }
        parsed.settings.model = nil
        let model = picked ?? standard
        ModelStore.touch(ModelRecord.id(.image, model.repo))
        var start: (rgb: Data, width: Int, height: Int)?
        if let source {
            guard model.img2img else {
                return .failure(.failed(L("이 그림 모델에는 아직 사진 부품이 없어요. 모델 창의 MLX 그림 모델에서 [사진 부품 받기]를 눌러 주세요 (약 170MB).",
                                          "This picture model has no photo part yet. Press Get Photo Part in the models window (MLX picture models, about 170 MB).")))
            }
            guard let image = loadImage(source) else { return .failure(.failed(L("원본 사진을 읽지 못했어요.", "Could not read the starting picture."))) }
            guard let size = parsed.settings.pixels(model.defaults, source: (image.width, image.height)), let rgb = rgbBytes(image, width: size.width, height: size.height) else {
                return .failure(.failed(L("원본 사진을 그릴 크기로 바꾸지 못했어요.", "Could not fit the starting picture to the picture's size.")))
            }
            start = (rgb, size.width, size.height)
            if edit { parsed.settings.strength = nil }
            else if parsed.settings.strength == nil { parsed.settings.strength = model.defaults.strength }
        } else {
            if let from = parsed.settings.from { parsed.ignored.append("from " + from) }
            if let strength = parsed.settings.strength { parsed.ignored.append("strength " + PictureSettings.number(strength)) }
            parsed.settings.from = nil; parsed.settings.strength = nil
        }
        let deadline = Date().addingTimeInterval(drawTimeout)
        var waiting = false
        while LocalModel.gate.wait(timeout: .now() + 0.2) == .timedOut {
            if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
            if !waiting {
                waiting = true
                progress?(.activity(L("다른 대화의 로컬 모델이 끝나길 기다리는 중", "Waiting for the local model to finish another chat")))
            }
        }
        defer { LocalModel.gate.signal() }
        if let why = LocalServer.pairBlock(for: nil) { return .failure(.failed(why)) }   // a two-Mac model kept: no drawing here meanwhile
        LocalModel.answering(true)
        defer { LocalModel.answering(false) }
        LocalModel.unloadOllama()
        LocalServer.stopAll(except: address)
        LocalServer.holdOn(address)
        defer { LocalServer.keep(address) }
        let account = account(model)
        if let why = LocalServer.ensure(account, cancellation: cancellation, deadline: deadline, progress: progress) {
            return .failure(why == "Cancelled" ? .failed(why) : Date() >= deadline ? .timedOut : .failed(why))
        }
        // Something else may answer on the port (another local server): only the picture server gets the prompt.
        guard var info = pictureServer() else {
            LocalServer.stop(address)
            return .failure(.failed(L("\(port)번 포트에 그림 서버가 아닌 다른 서버가 있어요.", "Another server, not the picture server, answers on port \(port).")))
        }
        // Another picture model may still be up (started before the app did, or by the other choice): one model at a time,
        // so it leaves and this one loads.
        let folderName = { (m: Model) in m.repo.replacingOccurrences(of: "/", with: "--") }
        if let id = info["id"] as? String, id != folderName(model), installed().contains(where: { folderName($0) == id }) {
            LocalServer.stop(address)
            if let why = LocalServer.ensure(account, cancellation: cancellation, deadline: deadline, progress: progress) {
                return .failure(why == "Cancelled" ? .failed(why) : Date() >= deadline ? .timedOut : .failed(why))
            }
            guard let again = pictureServer() else { return .failure(.failed(L("그림 서버가 켜지지 않았어요.", "The picture server did not start."))) }
            info = again
        }
        // A server started before the photo part was added still runs the old manifest: started again, it reads the new one.
        if start != nil, info["img2img"] as? Bool == false {
            LocalServer.stop(address)
            if let why = LocalServer.ensure(account, cancellation: cancellation, deadline: deadline, progress: progress) {
                return .failure(why == "Cancelled" ? .failed(why) : Date() >= deadline ? .timedOut : .failed(why))
            }
        }
        var body = parsed.settings.body(model.defaults)
        body["prompt"] = prompt; body["stream"] = true
        if let start {
            body["size"] = "\(start.width)x\(start.height)"; body.removeValue(forKey: "ratio")
            body["image"] = start.rgb.base64EncodedString()
            if edit { body["edit"] = true } else { body["strength"] = parsed.settings.strength }
        }
        guard let url = URL(string: address + "/v1/images/generations"), let data = try? JSONSerialization.data(withJSONObject: body) else {
            return .failure(.failed("bad request"))
        }
        var request = URLRequest(url: url, timeoutInterval: max(1, deadline.timeIntervalSinceNow))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        let stream = ImageStream(steps: steps)
        let session = URLSession(configuration: .ephemeral, delegate: stream, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        task.resume()
        while stream.done.wait(timeout: .now() + 0.2) == .timedOut {
            if cancellation?.isCancelled == true { task.cancel(); return .failure(.failed("Cancelled")) }
            if Date() >= deadline { task.cancel(); return .failure(.timedOut) }
        }
        if let png = stream.png {
            // The server says what it used; an older or pretend one may not, and then the request does.
            let done = stream.info, asked = start.map { (width: $0.width, height: $0.height) } ?? parsed.settings.pixels(model.defaults)
            let size = (done["size"] as? String).flatMap(PictureSettings.exact) ?? asked.map { ($0.width, $0.height) } ?? (model.defaults.edge, model.defaults.edge)
            let ranSteps = (done["steps"] as? NSNumber)?.intValue ?? parsed.settings.steps ?? model.defaults.steps
            var made = PictureMade(prompt: prompt, width: size.0, height: size.1,
                                   steps: ranSteps,
                                   seed: (done["seed"] as? NSNumber)?.intValue ?? parsed.settings.seed ?? 0, shift: parsed.settings.shift,
                                   seconds: (done["seconds"] as? NSNumber)?.doubleValue, model: model.title,
                                   ignored: parsed.ignored.isEmpty ? nil : parsed.ignored)
            // A copied command names the model when there is a choice, so it draws with the same one.
            if picked?.repo != chosen?.repo || installed().filter(\.supported).count > 1 { made.repo = model.alias }
            if start != nil, edit { made.edit = true; made.from = parsed.settings.from.flatMap { Int($0) } }
            if start != nil, let strength = parsed.settings.strength {
                let real = PictureSettings.img2img(steps: ranSteps, strength: strength, shift: parsed.settings.shift ?? model.defaults.shift)
                made.strength = strength; made.ran = real.ran
                made.keep = (done["keep"] as? NSNumber)?.doubleValue ?? real.keep   // the server knows its model's schedule
                made.from = parsed.settings.from.flatMap { Int($0) }
            }
            return .success(Picture(png: png, made: made))
        }
        return .failure(.failed(stream.error ?? L("그림 서버가 그림 없이 끝났어요.", "The picture server ended without a picture.")))
    }

    // The starting picture upright (a phone photo's orientation applied), at full size.
    static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(w, h)]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
    // Width x height x 3 bytes (RGB, what the server takes): the middle of the picture in the asked shape, scaled, on
    // white where it was transparent.
    static func rgbBytes(_ image: CGImage, width: Int, height: Int) -> Data? {
        let iw = Double(image.width), ih = Double(image.height)
        let scale = max(Double(width) / iw, Double(height) / ih)
        let drawn = CGRect(x: (Double(width) - iw * scale) / 2, y: (Double(height) - ih * scale) / 2, width: iw * scale, height: ih * scale)
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let ok = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: drawn)
            return true
        }
        guard ok else { return nil }
        var rgb = Data(count: width * height * 3)
        rgb.withUnsafeMutableBytes { out in
            let o = out.bindMemory(to: UInt8.self)
            for i in 0..<(width * height) { o[i * 3] = rgba[i * 4]; o[i * 3 + 1] = rgba[i * 4 + 1]; o[i * 3 + 2] = rgba[i * 4 + 2] }
        }
        return rgb
    }

    // The picture server's model entry ({"kind": "image", "img2img": …}), nil when another server answers.
    static func pictureServer() -> [String: Any]? {
        guard let url = URL(string: address + "/v1/models"), let data = LocalModel.fetch(URLRequest(url: url), timeout: 3),
              let list = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]] else { return nil }
        return list.first { $0["kind"] as? String == "image" }
    }

    // Gets a picture model (download, conversion, original removed: one job in the helper). `progress` gets
    // "download" or "convert" and the fraction. nil when done, else why not.
    public static func pull(_ repo: String, cancellation: DebateCancellation, progress: @escaping (_ step: String, _ fraction: Double?) -> Void) -> String? {
        let result = MLXCluster.run(["pull", repo], timeout: 86400, cancellation: cancellation) { line in
            if line["step"] as? String == "convert", let done = (line["done"] as? NSNumber)?.doubleValue, let of = (line["of"] as? NSNumber)?.doubleValue, of > 0 {
                progress("convert", min(1, done / of))
            } else if let bytes = (line["bytes"] as? NSNumber)?.doubleValue, let total = (line["total"] as? NSNumber)?.doubleValue, total > 0 {
                progress("download", min(1, bytes / total))
            }
        }
        if cancellation.isCancelled { return "Cancelled" }
        if let why = result.last?["here_error"] as? String { return why }
        return result.last?["here"] as? String == "ok" ? nil : result.error ?? L("받지 못했어요.", "Could not download.")
    }

    public static func remove(_ repo: String) -> String? {
        if LocalServer.loaded()?.name == repo { LocalServer.stop(address) }
        return MLXCluster.remove(repo, pair: false)
    }
}

// The server's events: {"step": i, "of": n} …, then {"done": true, "b64_png": …} or {"error": {"message": …}}.
final class ImageStream: NSObject, URLSessionDataDelegate {
    let done = DispatchSemaphore(value: 0)
    private let steps: ((Int, Int) -> Void)?
    private var pending = Data()
    private(set) var png: Data?
    private(set) var error: String?
    private(set) var info: [String: Any] = [:]     // the last event's seed, size, steps, seconds
    private var status = 200
    private var finished = false
    init(steps: ((Int, Int) -> Void)?) { self.steps = steps }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode ?? 200
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
            pending.removeSubrange(pending.startIndex...newline)
            handle(line)
        }
    }
    func handle(_ line: String) {
        let text = line.hasPrefix("data: ") ? String(line.dropFirst(6)) : line
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        if let step = (json["step"] as? NSNumber)?.intValue, let of = (json["of"] as? NSNumber)?.intValue { steps?(step, of) }
        if let message = (json["error"] as? [String: Any])?["message"] as? String { error = message }
        if json["done"] as? Bool == true, let b64 = json["b64_png"] as? String { png = Data(base64Encoded: b64); info = json.filter { $0.key != "b64_png" } }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if !pending.isEmpty { handle(String(decoding: pending, as: UTF8.self)); pending.removeAll() }
        if png == nil, self.error == nil {
            self.error = error?.localizedDescription ?? (status == 200 ? nil : "HTTP \(status)")
        }
        guard !finished else { return }
        finished = true
        done.signal()
    }
}
