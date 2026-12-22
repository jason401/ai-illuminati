import Foundation
import CoreGraphics
import AIAccounts
import AILocalization
import AIModels

// The models window's check of an Eye model (M6b): a model the user added starts unmeasured with default run values;
// this runs it on a fixed drawn screen (app resources `mlx_eye/check.json`, drawn by the App at points) and asks it to
// point at five controls from the same keyframe. 4 of 5 hits marks it verified in AIModels. It uses the Eye server as
// the panel does, so it needs the eye venv and the model's files, and Eye must be off.
public enum EyeCheck {
    public struct Box: Codable, Equatable { public let label: String; public let rect: [Double]; public let kind: String
        public var frame: CGRect { rect.count == 4 ? CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]) : .zero } }
    public struct Goal: Codable, Equatable { public let goal: String; public let target: String }
    public struct Fixture: Codable, Equatable { public let screen: [Double]; public let boxes: [Box]; public let goals: [Goal]
        public var size: CGSize { screen.count == 2 ? CGSize(width: screen[0], height: screen[1]) : .zero } }
    public struct Result: Equatable {
        public let hits: Int, total: Int
        public let misses: [String]
        public var passed: Bool { total > 0 && hits * 5 >= total * 4 }
    }
    static let margin: CGFloat = 12

    public static var fixture: Fixture? {
        let base = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_RESOURCES"].map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL
        guard let url = base?.appendingPathComponent("mlx_eye/check.json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Fixture.self, from: data)
    }

    /// Where an answer points on the screen: its point, else its 0…1000 position; nil for an answer that does not point.
    static func point(_ answer: EyeEngine.Answer, screen: CGSize) -> CGPoint? {
        if let p = answer.point { return p }
        guard let x = answer.x, let y = answer.y else { return nil }
        return CGPoint(x: x / 1000 * screen.width, y: y / 1000 * screen.height)
    }
    static func hit(_ answer: EyeEngine.Answer, _ box: Box, screen: CGSize) -> Bool {
        guard ["click", "double_click", "right_click"].contains(answer.action), let p = point(answer, screen: screen) else { return false }
        return box.frame.insetBy(dx: -margin, dy: -margin).contains(p)
    }

    /// Runs the check (a few minutes the first time: the server loads the model) and saves a pass. `png`: the fixture
    /// drawn at points. Returns the result, or why it could not run.
    public static func run(repo: String, png: Data, fixture: Fixture, cancellation: DebateCancellation?,
                           progress: @escaping (String) -> Void) -> Swift.Result<Result, EyeEngine.Failure> {
        guard !EyeEngine.isOn else { return .failure(.init(message: L("Eye가 켜져 있어요. 끄고 확인해 주세요.", "Eye is on. Turn it off to check."))) }
        if let why = EyeEngine.start(repo: repo, cancellation: cancellation, progress: progress) { return .failure(.init(message: why)) }
        defer { EyeEngine.stop() }
        let profile = EyeEngine.profile(repo)
        progress(L("화면 보여 주는 중", "Showing the screen"))
        if case .failure(let f) = EyeEngine.keyframe(png: png, screen: fixture.size, budget: profile.budget) { return .failure(f) }
        if case .failure(let f) = EyeEngine.checkpoint("check") { return .failure(f) }
        var hits = 0, misses: [String] = []
        for (i, goal) in fixture.goals.enumerated() {
            if cancellation?.isCancelled == true { return .failure(.init(message: "Cancelled")) }
            progress(L("확인 \(i + 1)/\(fixture.goals.count)", "Check \(i + 1)/\(fixture.goals.count)"))
            guard let box = fixture.boxes.first(where: { $0.label == goal.target }) else { continue }
            switch EyeEngine.decide(goal: goal.goal, fromCheckpoint: "check", restoreAfter: true) {
            case .success(let answer) where hit(answer, box, screen: fixture.size): hits += 1
            case .success: misses.append(goal.target)
            case .failure(let f): return .failure(f)
            }
        }
        let result = Result(hits: hits, total: fixture.goals.count, misses: misses)
        ModelStore.markVerified(ModelRecord.id(.eye, repo), result.passed)
        return .success(result)
    }
}
