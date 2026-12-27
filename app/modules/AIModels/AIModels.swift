import Foundation
import AILocalization

// AIModels: the one list of models on this Mac, which model each role uses, and what uses a model (docs/MODULES.md
// "AIModels"). Data and rules only: AIRuntime's engines say what is on disk (ModelStore.register) and run the models;
// the App's models window shows and changes the list. Nothing here starts a process or opens the network.

/// One model as the list shows it: read from disk on every scan (installed, size, place), joined with what the user
/// decided (roles, pins, last use, added models, profile changes) from models.json.
public struct ModelRecord: Codable, Equatable, Identifiable {
    public enum Engine: String, Codable, CaseIterable {
        case ollama, mlx, eye, image, server, venv, system, audio
        public var title: String {
            switch self {
            case .ollama: return "Ollama"
            case .mlx: return "MLX"
            case .eye: return L("화면 모델", "Screen model")
            case .image: return L("그림", "Pictures")
            case .server: return L("로컬 서버", "Local server")
            case .venv: return L("엔진", "Engine")
            case .system: return "macOS"
            case .audio: return L("소리", "Audio")
            }
        }
    }
    /// What a model can do; a role asks for one of these.
    public enum Task: String, Codable, CaseIterable { case chat, vision, eyeAction, imageDraw, imageEdit, stt, tts, music, runtime }
    /// verified: the app's list or the user's check passed; experimental: added by the user and not measured yet.
    public enum Status: String, Codable { case verified, experimental, unsupported }

    public var id: String { ModelRecord.id(engine, name) }
    public var engine: Engine
    public var name: String                  // what the engine needs: Ollama name, Hugging Face repo, folder name
    public var title: String
    public var tasks: Set<Task>
    public var bytes: Int64?
    public var path: String?
    public var installed: Bool
    public var status: Status
    public var profile: [String: Double]     // per-model run values (Eye: budget, contextCrop, rekeyShare)
    public var lastUsed: Date?               // joined from models.json on a scan
    public var removable: Bool               // false: the OS or another program owns it (shown, never deleted here)

    public init(engine: Engine, name: String, title: String? = nil, tasks: Set<Task>, bytes: Int64? = nil, path: String? = nil,
                installed: Bool, status: Status = .verified, profile: [String: Double] = [:], removable: Bool = true) {
        self.engine = engine; self.name = name; self.title = title ?? ModelRecord.shortTitle(name); self.tasks = tasks
        self.bytes = bytes; self.path = path; self.installed = installed; self.status = status; self.profile = profile
        self.removable = removable
    }

    public static func id(_ engine: Engine, _ name: String) -> String { engine.rawValue + ":" + name }
    /// "mlx-community/Qwen3.5-2B-4bit" → "Qwen3.5-2B-4bit"; an Ollama name stays.
    public static func shortTitle(_ name: String) -> String { name.split(separator: "/").last.map(String.init) ?? name }

    private enum CodingKeys: String, CodingKey { case engine, name, title, tasks, bytes, path, installed, status, profile, lastUsed, removable }
}

/// A place in the app that needs a model ("eye.pointer"): features ask for a role, the user picks its model in one window.
public struct ModelRole: Hashable, Identifiable {
    public let id: String
    public let task: ModelRecord.Task
    public let engines: Set<ModelRecord.Engine>   // engines whose models can fill it
    public let kinds: Set<ModelKind>              // cloud and/or local models that can fill it
    public let defaultChoice: ModelChoice         // fallback when unset, unknown, or disallowed for this role
    public var title: String {
        switch id {
        case ModelRole.eyePointer.id: return L("화면 모델", "Screen model")
        case ModelRole.imageDraw.id: return L("그림 그리기", "Drawing pictures")
        case ModelRole.imageEdit.id: return L("그림 고치기", "Editing pictures")
        case ModelRole.musicGen.id: return L("음원 만들기", "Making music")
        case ModelRole.chatJudge.id: return L("채팅 판정", "Chat routing")
        case ModelRole.eyeStep.id: return L("화면 판단", "Screen reasoning")
        default: return id
        }
    }
    public init(id: String, task: ModelRecord.Task, engines: Set<ModelRecord.Engine>,
                kinds: Set<ModelKind> = [.local], defaultChoice: ModelChoice = .localOnly) {
        self.id = id; self.task = task; self.engines = engines; self.kinds = kinds; self.defaultChoice = defaultChoice
    }

    public static let eyePointer = ModelRole(id: "eye.pointer", task: .eyeAction, engines: [.eye], kinds: [.local])
    public static let imageDraw = ModelRole(id: "image.draw", task: .imageDraw, engines: [.image], kinds: [.local])
    public static let imageEdit = ModelRole(id: "image.edit", task: .imageEdit, engines: [.image], kinds: [.local])
    public static let musicGen = ModelRole(id: "music.gen", task: .music, engines: [.audio], kinds: [.local])
    public static let chatJudge = ModelRole(id: "chat.judge", task: .chat, engines: [.ollama, .mlx, .server],
                                            kinds: [.cloud, .local], defaultChoice: .auto(.small))
    public static let eyeStep = ModelRole(id: "eye.step", task: .eyeAction, engines: [.eye],
                                          kinds: [.cloud, .local], defaultChoice: .localOnly)
    public static let all = [eyePointer, imageDraw, imageEdit, musicGen, chatJudge, eyeStep]

    /// A model fits when its engine is one of the role's and it can do the role's task.
    public func fits(_ record: ModelRecord) -> Bool { engines.contains(record.engine) && record.tasks.contains(task) }

    /// Whether a saved choice's kind and local engine are permitted for this role.
    func allows(_ choice: ModelChoice) -> Bool {
        switch choice {
        case .auto: return kinds.contains(.cloud)
        case .localOnly: return kinds.contains(.local)
        case .fixed(.local(let id)):
            guard kinds.contains(.local), let colon = id.firstIndex(of: ":"),
                  let engine = ModelRecord.Engine(rawValue: String(id[..<colon])) else { return false }
            return engines.contains(engine)
        case .fixed(.cloud): return kinds.contains(.cloud)
        }
    }
}
