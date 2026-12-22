import SwiftUI
import AppKit
import AIAccounts
import AILocalization
import AIModels
import AIRuntime

// The models window's Eye and Engines tabs. Eye: its engine, the models of the eye list and the ones the user added
// (AIModels, experimental until EyeCheck passes), each with its run values; adding one needs no new app. Engines: the
// Python environments the MLX engines run in, which took disk without showing anywhere.
final class EyeModelsStore: ObservableObject {
    static let shared = EyeModelsStore()
    @Published var typed = ""
    @Published var found: [MLXCluster.Found] = []
    @Published var searching = false
    @Published var installing = false
    @Published var checking: String?
    @Published var line = ""
    private var token: DebateCancellation?
    private var searchID = 0

    // Vision models of mlx-community (the same search as the MLX tab, pictures only).
    func search() {
        let words = typed.trimmingCharacters(in: .whitespaces)
        searchID += 1
        let id = searchID
        guard words.count >= 2 else { found = []; searching = false; return }
        searching = true
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.4) {
            guard id == self.searchID else { return }
            let list = MLXCluster.search(words)?.filter(\.vision) ?? []
            DispatchQueue.main.async { if id == self.searchID { self.found = list; self.searching = false } }
        }
    }

    /// Adds a vision model for Eye: experimental, with the default run values until it is checked.
    func add(_ repo: String, gb: Double?) {
        guard MLXCluster.validRepo(repo), !EyeEngine.choices.contains(repo) else { return }
        ModelStore.add(ModelRecord(engine: .eye, name: repo, title: LocalServer.title(for: repo), tasks: [.vision, .eyeAction],
                                   bytes: gb.map { Int64($0 * 1e9) }, installed: false, status: .experimental))
        typed = ""; found = []
        ModelListStore.shared.refresh()
    }

    func install() {
        guard !installing else { return }
        installing = true; line = L("엔진 설치 중", "Installing the engine")
        DispatchQueue.global(qos: .userInitiated).async {
            let why = EyeEngine.install { text in DispatchQueue.main.async { self.line = text } }
            DispatchQueue.main.async { self.installing = false; self.line = why ?? L("엔진 설치 끝", "Engine installed"); ModelListStore.shared.refresh() }
        }
    }

    func check(_ repo: String) {
        guard checking == nil, let fixture = EyeCheck.fixture, let png = Self.picture(fixture) else {
            if EyeCheck.fixture == nil { line = L("확인용 화면 파일이 없어요.", "The check's screen file is missing.") }
            return
        }
        let t = DebateCancellation()
        token = t; checking = repo; line = L("확인 시작", "Starting the check")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = EyeCheck.run(repo: repo, png: png, fixture: fixture, cancellation: t) { text in DispatchQueue.main.async { self.line = text } }
            DispatchQueue.main.async {
                self.checking = nil; self.token = nil
                switch result {
                case .success(let r):
                    self.line = (r.passed ? L("통과", "Passed") : L("통과 못 함", "Not passed")) + " \(r.hits)/\(r.total)"
                        + (r.misses.isEmpty ? "" : L(" · 못 맞힌 것: ", " · missed: ") + r.misses.joined(separator: ", "))
                case .failure(let f): self.line = f.message
                }
                ModelListStore.shared.refresh()
            }
        }
    }
    func cancel() { token?.cancel() }

    // The check's screen: a plain window with the fixture's menus, fields and buttons, drawn at points (1x), as the
    // panel sends a screen.
    static func picture(_ f: EyeCheck.Fixture) -> Data? {
        let size = f.size
        guard size.width > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let flip = NSAffineTransform(); flip.translateX(by: 0, yBy: size.height); flip.scaleX(by: 1, yBy: -1); flip.concat()
        NSColor(white: 0.97, alpha: 1).setFill(); NSRect(origin: .zero, size: size).fill()
        NSColor(white: 0.9, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: size.width, height: 38).fill()
        NSColor(white: 0.85, alpha: 1).setFill(); NSRect(x: 0, y: 110, width: 220, height: size.height - 110).fill()
        let notes = ["Groceries", "Meeting notes", "Ideas", "Travel"]
        for (i, note) in notes.enumerated() { draw(note, in: NSRect(x: 20, y: 130 + i * 40, width: 180, height: 24), size: 14, color: .darkGray, center: false) }
        draw("Meeting notes", in: NSRect(x: 260, y: 140, width: 600, height: 40), size: 26, color: .black, center: false)
        draw("Agenda: budget review, launch date, open questions.", in: NSRect(x: 260, y: 200, width: 900, height: 24), size: 15, color: .darkGray, center: false)
        for box in f.boxes {
            let r = box.frame
            switch box.kind {
            case "menu": draw(box.label, in: r, size: 14, color: .black, center: true)
            case "field":
                NSColor.white.setFill(); NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
                NSColor(white: 0.7, alpha: 1).setStroke(); NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).stroke()
                draw("🔍 " + box.label, in: r.insetBy(dx: 10, dy: 0), size: 14, color: .gray, center: false)
            default:
                (box.label == "Save" ? NSColor.systemBlue : NSColor.white).setFill(); NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
                NSColor(white: 0.7, alpha: 1).setStroke(); NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).stroke()
                draw(box.label, in: r, size: 14, color: box.label == "Save" ? .white : .black, center: true)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
    private static func draw(_ text: String, in rect: NSRect, size: CGFloat, color: NSColor, center: Bool) {
        let style = NSMutableParagraphStyle(); style.alignment = center ? .center : .left
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: style]
        let h = (text as NSString).size(withAttributes: attrs).height
        (text as NSString).draw(in: NSRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h), withAttributes: attrs)
    }
}

struct ModelsEyeTab: View {
    @ObservedObject var list: ModelListStore
    @ObservedObject var eye: EyeModelsStore
    @ObservedObject var model: AppModel

    private var records: [ModelRecord] { list.records.filter { $0.engine == .eye } }
    private var added: Set<String> { Set(ModelStore.choices.added.filter { $0.engine == .eye }.map(\.name)) }

    var body: some View {
        HStack(spacing: 6) {
            Text(EyeEngine.engineReady ? L("Eye 엔진 설치됨", "Eye engine installed") : L("Eye 엔진 없음 (mlx-vlm, 약 1.5GB)", "No Eye engine (mlx-vlm, about 1.5 GB)"))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            if eye.installing || eye.checking != nil { ProgressView().controlSize(.small) }
            if !EyeEngine.engineReady { Button(L("엔진 설치", "Install Engine")) { eye.install() }.controlSize(.small).disabled(eye.installing) }
        }
        if !eye.line.isEmpty { Text(eye.line).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2) }
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LocalBox(title: L("Eye 모델", "Eye models"), detail: L("쓰는 모델은 용도 탭에서 골라요", "Pick the one in use in the Roles tab")) {
                    ForEach(records) { record in row(record) }
                }
                LocalBox(title: L("모델 추가", "Add a model"), detail: L("그림을 읽는 MLX 모델", "MLX models that read pictures")) {
                    HStack {
                        TextField(L("찾기 또는 Hugging Face 이름", "Search or a Hugging Face name"), text: $eye.typed)
                            .textFieldStyle(.roundedBorder).onChange(of: eye.typed) { _ in eye.search() }
                        if eye.searching { ProgressView().controlSize(.small) }
                        if MLXCluster.validRepo(eye.typed.trimmingCharacters(in: .whitespaces)) {
                            Button(L("추가", "Add")) { eye.add(eye.typed.trimmingCharacters(in: .whitespaces), gb: nil) }
                        }
                    }.controlSize(.small).padding(.horizontal, 10).padding(.vertical, 4)
                    ForEach(eye.found.filter { !EyeEngine.choices.contains($0.repo) }.prefix(8), id: \.repo) { found in
                        LocalRow(title: LocalServer.title(for: found.repo), tag: "Hugging Face",
                                 detail: (found.gb.map { String(format: L("약 %.1fGB · ", "about %.1f GB · "), $0) } ?? "") + L("받은 수 ", "downloads ") + "\(found.downloads)",
                                 vision: true) {
                            Button(L("추가", "Add")) { eye.add(found.repo, gb: found.gb) }
                        }
                    }
                    LocalNote(text: L("추가한 모델은 '측정 안 됨'으로 시작하고 기본 실행값(1280, 정확한 자르기)을 써요. [확인]이 그린 화면에서 5개 중 4개를 맞히면 측정됨이 돼요. 모델에 딸린 실행 코드는 받지 않아요.",
                                      "An added model starts as 'Not measured' with the default run values (1280, exact crops). Check passes when it hits 4 of 5 controls on a drawn screen. Code shipped with a model is never run."))
                }
            }
        }
    }

    @ViewBuilder private func row(_ record: ModelRecord) -> some View {
        let p = EyeEngine.profile(record.name)
        let values = L("예산 \(p.budget) · ", "budget \(p.budget) · ") + (p.contextCrop ? L("주변 포함 자르기", "crops with context") : L("정확한 자르기", "exact crops"))
            + String(format: " · rekey %.3g", p.rekeyShare)
        LocalRow(title: record.title, tag: p.measured ? nil : L("측정 안 됨", "Not measured"),
                 detail: [record.name, ModelListStore.size(record), record.installed ? "" : L("받지 않음", "not on this Mac")].filter { !$0.isEmpty }.joined(separator: " · "),
                 note: values + (EyeEngine.model == record.name ? L(" · 지금 Eye가 씀", " · Eye uses it now") : ""), warn: !p.measured) {
            if list.busy == record.id || eye.checking == record.name {
                ProgressView().controlSize(.small)
                Button(L("취소", "Cancel")) { list.cancel(); eye.cancel() }
            } else if !record.installed {
                Button(L("받기", "Get")) { list.get(record) }.disabled(list.busy != nil || !EyeEngine.engineReady)
            } else {
                Button(L("확인", "Check")) { eye.check(record.name) }.disabled(eye.checking != nil || EyeEngine.isOn || !EyeEngine.engineReady)
                    .help(L("그린 화면에서 버튼 5개를 가리키게 해 봐요", "Asks it to point at five controls on a drawn screen"))
                Button { list.confirmDelete(record, model: model) } label: { Image(systemName: "trash") }
                    .buttonStyle(.plainHit).foregroundStyle(.secondary).disabled(list.busy != nil)
            }
            if added.contains(record.name), !record.installed {
                Button { ModelStore.forget(record.id); list.refresh() } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.plainHit).foregroundStyle(.secondary).help(L("목록에서 빼기", "Remove from the list"))
            }
        }
    }
}

struct ModelsEnginesTab: View {
    @ObservedObject var list: ModelListStore
    @ObservedObject var model: AppModel

    private var venvs: [ModelRecord] { list.records.filter { $0.engine == .venv } }
    // The newest ready one of each kind runs (mlx_cluster.py venvs()/eye_venvs()); the helper refuses to delete it.
    private var current: Set<String> {
        let ready = venvs.filter(\.installed)
        let kinds = Dictionary(grouping: ready) { $0.name.hasPrefix("eye-") }
        return Set(kinds.values.compactMap { $0.max { $0.name.localizedStandardCompare($1.name) == .orderedAscending }?.name })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LocalBox(title: L("엔진 (Python venv)", "Engines (Python venvs)"), detail: totalDetail) {
                    if venvs.isEmpty { LocalNote(text: L("아직 없어요. MLX나 Eye를 처음 쓸 때 만들어져요.", "None yet. Made the first time MLX or Eye is used.")) }
                    ForEach(venvs) { record in
                        let inUse = current.contains(record.name)
                        LocalRow(title: record.title, tag: record.name.hasPrefix("eye-") ? "Eye" : "MLX",
                                 detail: [record.name, ModelListStore.size(record)].filter { !$0.isEmpty }.joined(separator: " · "),
                                 note: inUse ? L("지금 쓰는 엔진", "The engine in use") : (record.installed ? L("옛 엔진 · 지워도 돼요", "Older engine · safe to delete") : L("설치가 끝나지 않음", "Install did not finish")),
                                 dimmed: !inUse) {
                            if list.busy == record.id { ProgressView().controlSize(.small) }
                            Button { list.confirmDelete(record, model: model) } label: { Image(systemName: "trash") }
                                .buttonStyle(.plainHit).foregroundStyle(.secondary).disabled(inUse || list.busy != nil)
                                .help(inUse ? L("지금 쓰는 엔진은 못 지워요", "The engine in use stays") : L("엔진 폴더 지우기", "Delete the engine folder"))
                        }
                    }
                }
                LocalBox(title: L("OS가 관리하는 모델", "Models macOS keeps")) {
                    ForEach(list.records.filter { $0.engine == .system }) { record in
                        LocalRow(title: record.title, detail: L("Eye의 귀 · 받기와 지우기는 macOS가 해요", "Eye's ears · macOS gets and removes it")) { EmptyView() }
                    }
                }
            }
        }
    }
    private var totalDetail: String {
        String(format: "%.1fGB", Double(venvs.compactMap(\.bytes).reduce(0, +)) / 1e9)
    }
}
