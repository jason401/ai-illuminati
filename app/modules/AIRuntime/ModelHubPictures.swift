import Foundation
import AILocalization
import AIModels

// This Mac's picture models through the hub (B4): the chat reads, draws and the models window gets and deletes them
// here, not through ImageEngine. The names are aliases until the engine moves to AILocal (D2); its values then move to
// AIModels under these names.

/// One picture model on this Mac (ImageEngine.Model): its repo, title, alias, defaults and what it can do.
public typealias PictureModel = ImageEngine.Model
/// What one picture may change, as the user types it or an AI writes it (PictureSettings): the parser, the option
/// table, the preview and `/draw help`.
public typealias PictureOptions = PictureSettings
/// Where this Mac's picture model stands among the picture makers for the AIs' pictures (Settings by AI).
public typealias PictureOrder = ImageEngine.Order
/// A picture model the app can get (local_models.json's "images" list).
public typealias ModelCatalogEntry = ImageEngine.Entry
/// ModelHub.draw's result, for modules that see AIModels only through this one.
public typealias ModelPicture = AIModels.ModelPicture

extension ModelHub {
    /// The picture models on this Mac this app can run, in folder order.
    public static var pictureModels: [PictureModel] { ImageEngine.installed().filter(\.supported) }

    /// The picture model `pick(.imageDraw)` or `pick(.imageEdit)` gives (the role's, else the first that fits); nil: none.
    public static func pictureModel(_ role: ModelRole) -> PictureModel? {
        guard case .picked(let info, _) = pick(role, ModelAsk()), case .local(let id) = info.ref else { return nil }
        return pictureModels.first { ModelRecord.id(.image, $0.repo) == id }
    }
    /// The picture model a user or an AI named ("qwen", a repo, a title); nil when none here has that name.
    public static func pictureModel(named name: String) -> PictureModel? { ImageEngine.model(named: name) }
    /// The picture model that draws with these options (the named one, an edit's model, else the default), and a name
    /// no model here has.
    public static func pictureModel(for options: PictureOptions) -> (model: PictureModel?, unknown: String?) {
        ImageEngine.model(for: options)
    }

    /// Settings by AI → Illuminati's picture maker (off, last, first).
    public static var pictureOrder: PictureOrder { ImageEngine.order }

    /// The starting picture a ```picture request names ("from: image 2" → "image 2").
    public static func startingPicture(_ request: String) -> String? { ImageEngine.startingPicture(request) }

    /// One picture by this Mac's picture model as the request says: its "model:" line, an edit's model, else the
    /// `image.draw` role's. `edit`: the starting picture. `progress` says when it waits or loads, `steps(step, of)` after
    /// each step.
    public static func draw(_ request: String, edit: URL?, cancel: RunCancellation, progress: ((RunProgress) -> Void)?,
                            steps: @escaping (Int, Int) -> Void) -> Result<ModelPicture, ModelFailure> {
        ImageEngine.draw(request, source: edit, cancellation: cancel, progress: progress, steps: steps)
    }

    // MARK: Getting and deleting (the models window)

    /// The picture models the app can get.
    public static var catalog: [ModelCatalogEntry] { ImageEngine.catalog }

    /// Gets a picture model (`image:<repo>`): download, conversion, the original removed. `progress` gets "download" or
    /// "convert" and the fraction. nil when done, else why not.
    public static func install(_ ref: ModelRef, cancel: RunCancellation,
                               progress: @escaping (_ step: String, _ fraction: Double?) -> Void) -> String? {
        guard let repo = pictureRepo(ref) else { return L("이 모델은 여기서 받지 않아요.", "This model is not downloaded here.") }
        return ImageEngine.pull(repo, cancellation: cancel, progress: progress)
    }

    /// Deletes a picture model (`image:<repo>`), stopping its server first when it is loaded. nil when done.
    public static func remove(_ ref: ModelRef) -> String? {
        guard let repo = pictureRepo(ref) else { return L("이 앱이 지우는 모델이 아니에요.", "This app does not delete this model.") }
        return ImageEngine.remove(repo)
    }

    static func pictureRepo(_ ref: ModelRef) -> String? {
        let prefix = ModelRecord.Engine.image.rawValue + ":"
        guard case .local(let id) = ref, id.hasPrefix(prefix), id.count > prefix.count else { return nil }
        return String(id.dropFirst(prefix.count))
    }
}
