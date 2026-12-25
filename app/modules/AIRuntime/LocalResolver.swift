import AIAccounts
import AILocalization
import AIModels

enum LocalResolver {
    static func pick(_ role: ModelRole, _ ask: ModelAsk) -> ModelPick {
        let none = ModelPick.none(L("사용할 로컬 모델이 없어요", "No local model available"))
        guard role.kinds.contains(.local) else { return none }
        if role == .chatJudge {
            // Only reuse the model this turn will load. Never start a different large model just to judge.
            guard let account = ask.answerer, account.isLocal, !Illuminati.unresolved(account),
                  !account.isSchool, ask.allowed(account), LocalModel.tier(account, probe: false) == .large else { return none }
            let spec = Illuminati.spec(of: account) ?? Illuminati.spec(account)
            var abilities: Set<ModelAbility> = [.streams]
            if spec.vision == true { abilities.insert(.vision) }
            if spec.tools != false { abilities.insert(.tools) }
            guard ask.need.isSubset(of: abilities), !ask.skip.contains(spec.id) else { return none }
            return .picked(ModelInfo(ref: .local(recordID: spec.id), title: spec.title, shortTitle: spec.title,
                                     kind: .local, company: account.provider, tier: .large, abilities: abilities,
                                     personal: true, pair: spec.isPair, promptBudget: LocalModel.budget(.large).context), note: nil)
        }
        if role == .eyeStep || role == .eyePointer {
            let id = ModelRecord.id(.eye, EyeEngine.model)
            return info(id, role: role, ask: ask).map { .picked($0, note: nil) } ?? none
        }
        return none
    }

    /// This Mac's picture model for drawing or editing, as ImageEngine chooses it: the role's model, else the catalog's
    /// first (drawing) or one that edits (editing). A picked model that is gone falls back the same way, never unavailable;
    /// one in `ask.skip` hands over to the next in the catalog's order.
    static func picture(_ role: ModelRole, _ ask: ModelAsk) -> ModelPick {
        let edit = role == .imageEdit
        let none = ModelPick.none(edit ? L("말로 고칠 수 있는 그림 모델이 없어요", "No picture model here edits by words")
                                       : L("이 Mac에 그림 모델이 없어요", "No picture model on this Mac"))
        let first = edit ? ImageEngine.model(for: PictureSettings(edit: true)).model : ImageEngine.chosen
        let order = ImageEngine.catalog.map(\.repo)
        let rank = { (m: ImageEngine.Model) in order.firstIndex(of: m.repo) ?? order.count }
        let rest = ImageEngine.installed().filter { $0.supported && (!edit || $0.edits) && $0.repo != first?.repo }
            .enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        for model in (first.map { [$0] } ?? []) + rest {
            let id = ModelRecord.id(.image, model.repo)
            let record = ModelRecord(engine: .image, name: model.repo, title: model.title,
                                     tasks: model.edits ? [.imageDraw, .imageEdit] : [.imageDraw], installed: true)
            let row = row(id, record, Illuminati.account)
            if !ask.skip.contains(id), ask.allowed(Illuminati.account), ask.need.isSubset(of: row.abilities) { return .picked(row, note: nil) }
        }
        return none
    }

    static func fixed(_ id: String, role: ModelRole, ask: ModelAsk) -> ModelPick {
        guard let row = info(id, role: role, ask: ask) else {
            return .unavailable(L("고른 로컬 모델을 쓸 수 없어요", "The selected local model is unavailable"))
        }
        return .picked(row, note: nil)
    }

    private static func info(_ id: String, role: ModelRole, ask: ModelAsk) -> ModelInfo? {
        guard !ask.skip.contains(id), let (record, account) = found(id), role.fits(record), ask.allowed(account) else { return nil }
        let row = row(id, record, account)
        return ask.need.isSubset(of: row.abilities) ? row : nil
    }

    /// The installed, ready model of this record id and the account that runs it; nil when it cannot run here.
    static func found(_ id: String) -> (record: ModelRecord, account: Account)? {
        if id.hasPrefix("eye:") {
            let repo = String(id.dropFirst("eye:".count))
            guard MLXCluster.validRepo(repo), EyeEngine.engineReady, EyeEngine.modelReady(repo) else { return nil }
            return (ModelRecord(engine: .eye, name: repo, tasks: [.vision, .eyeAction], installed: true), EyeEngine.account(repo))
        }
        // A picture model straight from its manifests, without scanning every engine's folders.
        if id.hasPrefix(ModelRecord.Engine.image.rawValue + ":") {
            guard let record = ModelSources.images().first(where: { $0.id == id && $0.status != .unsupported }) else { return nil }
            return (record, Illuminati.account)
        }
        guard let found = ModelStore.scan().first(where: { $0.id == id && $0.installed && $0.status != .unsupported }) else { return nil }
        return (found, Illuminati.account)
    }

    static func row(_ id: String, _ record: ModelRecord, _ account: Account) -> ModelInfo {
        var abilities = Set<ModelAbility>()
        if record.tasks.contains(.vision) { abilities.insert(.vision) }
        if record.tasks.contains(.eyeAction) { abilities.insert(.ephemeral) }
        if record.tasks.contains(.chat) { abilities.insert(.streams) }
        if record.tasks.contains(.imageDraw) { abilities.insert(.pictures) }
        let size = LocalModel.tier(model: record.name, parameters: nil)
        let tier: ModelTier = size == .large ? .large : size == .medium ? .medium : .small
        return ModelInfo(ref: .local(recordID: id), title: record.title, shortTitle: ModelRecord.shortTitle(record.name),
                         kind: .local, company: account.provider, tier: tier, abilities: abilities, personal: true)
    }
}
