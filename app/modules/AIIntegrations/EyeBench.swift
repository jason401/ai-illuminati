import Foundation
import AILocalization

/// Eye's bench of 2026-12 (25/40, moved from AIRuntime's cloud call): how each model did on Eye's own task, keyed by
/// words of the model's name, so no provider is named. The menu's tags and tooltips read it; 26/40 hands `score` to
/// the model hub as Eye's ModelAsk.score, so the hub never learns "Eye wants Sonnet".
public enum EyeBench {
    /// A model's tag in the menu, from the bench; nil for a model it did not measure.
    public enum Tag: String, Sendable {
        case fast, accurate, recommended, heavy, bestLocal, light
        public var title: String {
            switch self {
            case .fast: return L("빠름", "Fast")
            case .accurate: return L("정확", "Accurate")
            case .recommended: return L("추천", "Recommended")
            case .heavy: return L("사용량 많음", "Uses more")
            case .bestLocal: return L("로컬 중 최고", "Best local")
            case .light: return L("가벼움", "Light")
            }
        }
    }
    /// Bench of 2026-12 (20 still screens, the first action, Eye's prompt, 60 marks, effort low): name word → (right of 20,
    /// median seconds per step, tag). Local Qwen3.5 sizes are matched with "qwen3", "5" and the size.
    static let bench: [(words: [String], right: Int, seconds: Double, tag: Tag?)] = [
        (["haiku"], 17, 2.2, .fast), (["sonnet"], 20, 2.9, .recommended), (["opus"], 20, 3.4, .heavy),
        (["luna"], 18, 4.5, .fast), (["terra"], 20, 4.0, .accurate), (["sol"], 20, 4.4, .accurate), (["astra"], 20, 5.7, .heavy),
        (["qwen3", "5", "9b"], 13, 16.4, .bestLocal), (["qwen3", "5", "4b"], 9, 6.3, nil), (["qwen3", "5", "2b"], 4, 2.3, .light),
    ]
    /// Whole parts of a model id or repo, lowercased (the model hub's name words split the same way).
    static func parts(_ id: String) -> [String] { id.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
    static func measured(_ model: String) -> (words: [String], right: Int, seconds: Double, tag: Tag?)? {
        let have = Set(parts(model))
        return bench.first { Set($0.words).isSubset(of: have) }
    }
    /// The bench tag of a cloud model id or a local repo; nil when the bench has none.
    public static func tag(_ model: String) -> Tag? { measured(model)?.tag }
    /// The tooltip: the bench's numbers and what they are; nil when the bench has none.
    public static func benchNote(_ model: String, title: String) -> String? {
        measured(model).map { b in
            L("\(title) · \(b.right)/20 · 한 걸음 \(String(format: "%.1f", b.seconds))초 · 2026-12 정지 화면 첫 행동 20문제 · 여러 걸음 성공률은 아직 안 잼",
              "\(title) · \(b.right)/20 · \(String(format: "%.1f", b.seconds)) s a step · 2026-12, the first action on 20 still screens · whole tasks not measured yet")
        }
    }
    /// Eye's score of a model for the hub's pick (higher first); nil when the bench has none. Auto · fast wants the
    /// quickest step (Haiku before Luna, as its order is now); Auto · accurate the most right, then the quickest of
    /// those (Sonnet, Terra, Sol, all 20 of 20).
    public static func score(_ model: String, accurate: Bool) -> Double? {
        measured(model).map { accurate ? Double($0.right) - $0.seconds / 100 : -$0.seconds }
    }
}
