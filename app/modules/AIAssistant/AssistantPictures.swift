import Foundation
import ImageIO
import UniformTypeIdentifiers

// Pictures the user attaches to a lane message: pictures/<id>.png beside the lane, shrunk like the chat's (longest side
// AssistantLimits.pictureEdge, PNG under 4.5 MB, which every engine's image input takes). The message keeps only their
// ids; forgetting it deletes the files. Other Macs see them, and a Mac that takes over gets them, through the sync
// folder's assistant/pictures (AssistantCenter writes it with the mirror).
extension AssistantStore {
    var pictureFolder: URL { root.appendingPathComponent("pictures") }
    func pictureFile(_ id: UUID, in folder: URL? = nil) -> URL { (folder ?? pictureFolder).appendingPathComponent(id.uuidString + ".png") }

    public func pictureURL(_ id: UUID) -> URL? {
        let file = pictureFile(id)
        return fm.fileExists(atPath: file.path) ? file : nil
    }

    // nil: not a picture this Mac can read, or too big even shrunk.
    public func addPicture(_ data: Data, maxEdge: Int = AssistantLimits.pictureEdge) -> UUID? {
        guard data.count <= 25 * 1024 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxEdge] as CFDictionary) else { return nil }
        let encoded = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else { return nil }
        if encoded.length > 4_500_000 { return maxEdge > 1024 ? addPicture(data, maxEdge: 1024) : nil }
        let id = UUID()
        do {
            try fm.createDirectory(at: pictureFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try (encoded as Data).write(to: pictureFile(id), options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pictureFile(id).path)
        } catch { return nil }
        return id
    }

    public func removePictures(_ ids: [UUID]) {
        for id in ids { try? fm.removeItem(at: pictureFile(id)) }
    }

    // The copy for other Macs: the lane's pictures that folder lacks are added, the ones no message keeps leave it.
    func copyPictures(to folder: URL, keep: [LaneMessage]) {
        let ids = Set(keep.flatMap(\.pictureIDs))
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for id in ids {
            let target = pictureFile(id, in: folder)
            if let local = pictureURL(id), !fm.fileExists(atPath: target.path) { try? fm.copyItem(at: local, to: target) }
        }
        for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !ids.contains(id) else { continue }
            try? fm.removeItem(at: file)
        }
    }

    // One picture from the copy (it arrived after the take-over); nil: not there either.
    func takePicture(_ id: UUID, from folder: URL) -> URL? {
        let source = pictureFile(id, in: folder)
        guard fm.fileExists(atPath: source.path) else { return nil }
        try? fm.createDirectory(at: pictureFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return (try? fm.copyItem(at: source, to: pictureFile(id))) != nil ? pictureFile(id) : nil
    }

    // Taking over: the copy's pictures come here, and this Mac's own that the adopted lane no longer has go.
    func takePictures(from folder: URL?) {
        let ids = Set(recent(Int.max).flatMap(\.pictureIDs))
        try? fm.createDirectory(at: pictureFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let folder {
            for id in ids where pictureURL(id) == nil {
                let source = pictureFile(id, in: folder)
                if fm.fileExists(atPath: source.path) { try? fm.copyItem(at: source, to: pictureFile(id)) }
            }
        }
        for file in (try? fm.contentsOfDirectory(at: pictureFolder, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !ids.contains(id) else { continue }
            try? fm.removeItem(at: file)
        }
    }
}
