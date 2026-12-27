import AppKit
import CoreMedia
import CoreVideo
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
// Eye of Providence's eyes: the main display as a stream (ScreenCaptureKit, 1x points, 8 frames a second, AI Illuminati's
// own windows left out so its HUD and cards never count as changes), and which parts of it really changed.
// A frame's dirty rectangles say where macOS redrew; a tile of `EyeTiles.side` points counts as changed only when its
// pixels differ from the last frame (a redraw of the same pixels, a blinking caret in another tile, are not changes).
// Every tile keeps a version, so the app can tell whether the place an action points at is still what the model saw.
@available(macOS 14.0, *)
public final class EyeScreen: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "eye.screen")
    private let lock = NSLock()
    private var stream: SCStream?
    private var tiles = EyeTiles(width: 0, height: 0)
    private var motion = EyeMotion()
    private var hashes: [UInt64] = []
    private var pixels: [UInt8] = []
    private var bytesPerRow = 0
    private var size = CGSize.zero
    private var origin = CGPoint.zero
    /// New changed tiles (as merged rectangles in screen points), on the stream's queue.
    public var changed: (([CGRect]) -> Void)?
    /// The stream ended by itself (the display went away, permission withdrawn): why.
    public var ended: ((String) -> Void)?

    public override init() { super.init() }

    /// The display's size in points and its origin among all displays.
    public var screen: CGRect { lock.withLock { CGRect(origin: origin, size: size) } }

    /// V5 · josh J10 (PilotController.focusArea): padding kept around the front window for menus and popups.
    static let focusMargin: CGFloat = 24
    static let minCropGain: CGFloat = 1.25

    /// V5: the front window cropped from `display` (global points) when cropping makes the target at least 1.25x larger
    /// after scaling to `longest` points. nil: send the whole display.
    static func focusArea(display: CGRect, front: CGRect?, longest: CGFloat = EyePrompt.longest) -> CGRect? {
        guard let front, display.width > 0, display.height > 0, longest > 0 else { return nil }
        let area = front.insetBy(dx: -focusMargin, dy: -focusMargin).intersection(display).integral.intersection(display)
        guard !area.isNull, area.width > 200, area.height > 150 else { return nil }
        let before = min(1, longest / max(display.width, display.height))
        let after = min(1, longest / max(area.width, area.height))
        return after >= before * minCropGain ? area : nil
    }

    /// Converts a global display rectangle into display-local coordinates for `png(_:)`.
    static func localRect(_ global: CGRect, in display: CGRect) -> CGRect {
        CGRect(x: global.minX - display.minX, y: global.minY - display.minY, width: global.width, height: global.height)
    }

    /// Frontmost non-own window frame in global CG points (top-left origin), or nil when unavailable.
    @MainActor static func frontWindowFrame() -> CGRect? {
        guard AXIsProcessTrusted(),
              let front = NSWorkspace.shared.frontmostApplication,
              EyeHands.allowedApp(front.bundleIdentifier),
              let win = MacControl.window(front) else { return nil }
        return MacControl.frame(win)
    }

    /// V7: pure exclusion plan for ScreenCaptureKit so Eye's panel, pill, overlays and cursor stay out of captures.
    struct ExclusionPlan: Equatable {
        let appPIDs: [pid_t]
        let windowIDs: [CGWindowID]
    }
    static func exclusionPlan(ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
                              appPIDs: [pid_t],
                              windows: [(id: CGWindowID, ownerPID: pid_t)]) -> ExclusionPlan {
        ExclusionPlan(appPIDs: appPIDs.filter { $0 == ownPID },
                      windowIDs: windows.filter { $0.ownerPID == ownPID }.map(\.id))
    }

    public func start(displayID: CGDirectDisplayID = CGMainDisplayID()) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw MacControl.HandError(message: L("화면 기록 권한이 꺼져 있어요: Eye of Providence 설정 › 권한에서 켜 주세요", "Screen Recording access is off. Turn it on in Eye of Providence Settings › Permissions."))
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw MacControl.HandError(message: L("선택한 화면을 찾을 수 없어요.", "The selected display is unavailable."))
        }
        // V7: exclude both Eye of Providence's own windows and AI Illuminati's windows from captures.
        let plan = Self.exclusionPlan(appPIDs: content.applications.map(\.processID),
                                      windows: content.windows.compactMap { w in w.owningApplication.map { (w.windowID, $0.processID) } })
        let own = content.applications.filter {
            plan.appPIDs.contains($0.processID) || MacControl.isProtectedOwnBundle($0.bundleIdentifier)
        }
        let ownWindows = content.windows.filter {
            plan.windowIDs.contains($0.windowID) || MacControl.isProtectedOwnBundle($0.owningApplication?.bundleIdentifier)
        }
        // Prefer excluding our whole application (also covers future panels/overlays); fall back to own windows if macOS omits an LSUIElement app.
        let filter = own.isEmpty
            ? SCContentFilter(display: display, excludingWindows: ownWindows)
            : SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = display.width            // points: what the model and the clicks use
        config.height = display.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: 8)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.queueDepth = 4
        lock.withLock {
            size = CGSize(width: display.width, height: display.height)
            origin = CGDisplayBounds(displayID).origin
            tiles = EyeTiles(width: display.width, height: display.height)
            hashes = []
            motion = EyeMotion()
            pixels = []
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        lock.withLock { self.stream = stream }
    }

    public func stop() {
        let stream = lock.withLock { () -> SCStream? in
            defer { self.stream = nil }
            return self.stream
        }
        Task { try? await stream?.stopCapture() }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { self.stream = nil }
        ended?(error.localizedDescription)
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let image = CMSampleBufferGetImageBuffer(buffer) else { return }
        let dirty = (info[.dirtyRects] as? [NSDictionary])?.compactMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return }
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image), row = CVPixelBufferGetBytesPerRow(image)
        var news: [CGRect] = []
        lock.withLock {
            guard width == Int(size.width), height == Int(size.height) else { return }
            let first = pixels.isEmpty || bytesPerRow != row || pixels.count != row * height
            if first {
                pixels = [UInt8](repeating: 0, count: row * height)
                bytesPerRow = row
                hashes = [UInt64](repeating: 0, count: tiles.count)
            }
            pixels.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(start: base, count: row * height)) }
            // No dirty rectangles: the whole frame may have changed.
            let rects = first ? [CGRect(x: 0, y: 0, width: width, height: height)] : dirty ?? [CGRect(x: 0, y: 0, width: width, height: height)]
            var touched: [Int] = []
            for index in Set(rects.flatMap { tiles.indices(in: $0) }) {
                let hash = tileHash(index, width: width, height: height)
                if hash != hashes[index] { hashes[index] = hash; touched.append(index) }
            }
            if !first, !touched.isEmpty {
                motion.note(touched, at: ProcessInfo.processInfo.systemUptime)
                news = tiles.mark(touched.sorted())
            }
        }
        if !news.isEmpty { changed?(news) }
    }

    // Every second pixel of every second row: enough to see a change of text, a fraction of the cost.
    private func tileHash(_ index: Int, width: Int, height: Int) -> UInt64 {
        let r = tiles.rect(index)
        var hash: UInt64 = 1469598103934665603
        pixels.withUnsafeBytes { p in
            let words = p.bindMemory(to: UInt32.self)
            var y = Int(r.minY)
            while y < min(height, Int(r.maxY)) {
                var x = Int(r.minX)
                let rowStart = y * bytesPerRow / 4
                while x < min(width, Int(r.maxX)) {
                    hash = (hash ^ UInt64(words[rowStart + x])) &* 1099511628211
                    x += 2
                }
                y += 2
            }
        }
        return hash
    }

    // MARK: What the app reads

    /// The newest frame (or a part of it, in screen points relative to the display) as a PNG at points.
    public func png(_ rect: CGRect? = nil) -> Data? {
        lock.withLock {
            guard !pixels.isEmpty, size.width > 0 else { return nil }
            let whole = CGRect(origin: .zero, size: size)
            let part = (rect ?? whole).integral.intersection(whole)
            guard !part.isEmpty else { return nil }
            let provider = CGDataProvider(data: Data(pixels) as CFData)
            guard let provider, let image = CGImage(width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bitsPerPixel: 32,
                                                    bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let cropped = image.cropping(to: part) else { return nil }
            let data = NSMutableData()
            guard let out = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(out, cropped, nil)
            return CGImageDestinationFinalize(out) ? data as Data : nil
        }
    }

    /// Suppress only wakeups. Every pixel change still invalidates pending input.
    public func needsUpdate(since seen: [Int]) -> Bool {
        lock.withLock {
            guard !pixels.isEmpty else { return false }
            if seen.count != tiles.count { return true }
            let now = ProcessInfo.processInfo.systemUptime
            return tiles.versions.indices.contains { i in
                guard tiles.versions[i] != seen[i] else { return false }
                let r = tiles.rect(i)
                if r.minY < 24 && r.maxX > tiles.width - 116 { return false }
                return !motion.moving(i, at: now)
            }
        }
    }

    /// The tiles' versions now: keep them with what the model was shown, compare before acting.
    public func versions() -> [Int] { lock.withLock { tiles.versions } }
    /// Changed tiles since `seen` within `radius` points of `point` (display points): the model's picture is out of date there.
    public func changed(at point: CGPoint, since seen: [Int], radius: CGFloat = 24) -> Bool {
        lock.withLock { tiles.changed(near: point, since: seen, radius: radius) }
    }
    /// Share of the screen's area changed since `seen` (0…1). Moving tiles (video, spinner, clock) are excluded unless `includeMoving`.
    public func share(since seen: [Int], includeMoving: Bool = false) -> Double {
        lock.withLock {
            let skip = includeMoving ? Set<Int>() : motion.movingIndices(at: ProcessInfo.processInfo.systemUptime)
            return tiles.share(since: seen, excluding: skip)
        }
    }
    /// 6/9: the share of the screen changed since `seen` outside `areas` (display points), moving tiles included: a page
    /// changing in steps is a change too.
    func share(since seen: [Int], outside areas: [CGRect]) -> Double {
        lock.withLock { tiles.share(since: seen, outside: areas) }
    }
    /// Changed places since `seen`, merged, snapped to `unit` points and cut to the screen. Moving tiles excluded unless `includeMoving`.
    public func rects(since seen: [Int], unit: Double, includeMoving: Bool = false) -> [CGRect] {
        lock.withLock {
            let skip = includeMoving ? Set<Int>() : motion.movingIndices(at: ProcessInfo.processInfo.systemUptime)
            return tiles.rects(since: seen, unit: unit, excluding: skip)
        }
    }
}

// Ignore repeating motion (caret, spinner, video) until it settles or expires after 10 s, then deliver its final frame.
struct EyeMotion {
    static let maxSuppress: TimeInterval = 10
    private var recent: [Int: (at: TimeInterval, count: Int, since: TimeInterval)] = [:]
    mutating func note(_ indices: [Int], at now: TimeInterval) {
        for i in indices {
            if let old = recent[i], now - old.at < 1.2 {
                // Expire suppression after 10 seconds so long-running video areas still refresh periodically.
                if old.count >= 3 && now - old.since >= Self.maxSuppress {
                    recent[i] = (now, 1, now)
                } else {
                    recent[i] = (now, old.count + 1, old.since)
                }
            } else {
                recent[i] = (now, 1, now)
            }
        }
    }
    func moving(_ i: Int, at now: TimeInterval) -> Bool {
        guard let old = recent[i] else { return false }
        return old.count >= 3 && now - old.at < 1.2 && now - old.since < Self.maxSuppress
    }
    func movingIndices(at now: TimeInterval) -> Set<Int> {
        Set(recent.compactMap { i, old in (old.count >= 3 && now - old.at < 1.2 && now - old.since < Self.maxSuppress) ? i : nil })
    }
}

// The pure part (tested): tiles, versions, merging and snapping.
public struct EyeTiles: Equatable {
    public static let side: CGFloat = 16
    public let columns: Int, rows: Int
    public let width: CGFloat, height: CGFloat
    public private(set) var versions: [Int]
    private var clock = 0

    public init(width: Int, height: Int) {
        self.width = CGFloat(width); self.height = CGFloat(height)
        columns = max(0, Int((CGFloat(width) / Self.side).rounded(.up))); rows = max(0, Int((CGFloat(height) / Self.side).rounded(.up)))
        versions = [Int](repeating: 0, count: columns * rows)
    }
    public var count: Int { versions.count }

    public func rect(_ index: Int) -> CGRect {
        CGRect(x: CGFloat(index % columns) * Self.side, y: CGFloat(index / columns) * Self.side, width: Self.side, height: Self.side)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
    }
    public func indices(in rect: CGRect) -> [Int] {
        let r = rect.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !r.isNull, !r.isEmpty, columns > 0 else { return [] }
        let c0 = Int(r.minX / Self.side), c1 = min(columns - 1, Int((r.maxX - 0.001) / Self.side))
        let r0 = Int(r.minY / Self.side), r1 = min(rows - 1, Int((r.maxY - 0.001) / Self.side))
        guard c0 <= c1, r0 <= r1 else { return [] }
        return (r0...r1).flatMap { row in (c0...c1).map { row * columns + $0 } }
    }
    /// Marks tiles changed (a new version each) and returns them merged into rectangles.
    public mutating func mark(_ indices: [Int]) -> [CGRect] {
        clock += 1
        for i in indices where i >= 0 && i < versions.count { versions[i] = clock }
        if indices.count > 256 { return [CGRect(x: 0, y: 0, width: width, height: height)] }
        return Self.merge(indices.map(rect), gap: Self.side)
    }
    func changedIndices(since seen: [Int]) -> [Int] {
        guard seen.count == versions.count else { return Array(versions.indices) }
        return versions.indices.filter { versions[$0] != seen[$0] }
    }
    public func changed(near point: CGPoint, since seen: [Int], radius: CGFloat) -> Bool {
        let near = Set(indices(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)))
        return changedIndices(since: seen).contains(where: near.contains) || seen.count != versions.count
    }
    public func share(since seen: [Int], excluding: Set<Int> = []) -> Double {
        if versions.isEmpty { return 0 }
        let changed = excluding.isEmpty ? changedIndices(since: seen) : changedIndices(since: seen).filter { !excluding.contains($0) }
        return Double(changed.count) / Double(versions.count)
    }
    func share(since seen: [Int], outside areas: [CGRect]) -> Double {
        share(since: seen, excluding: areas.reduce(into: Set<Int>()) { $0.formUnion(indices(in: $1)) })
    }
    public func rects(since seen: [Int], unit: Double, excluding: Set<Int> = []) -> [CGRect] {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let rawChanged = changedIndices(since: seen)
        let changed = excluding.isEmpty ? rawChanged : rawChanged.filter { !excluding.contains($0) }
        // Coalesce adjacent runs before the 2D merge, which otherwise repeatedly shifts thousands of tiles.
        var runs: [CGRect] = []
        for index in changed {
            let r = rect(index)
            if let last = runs.last, last.minY == r.minY, last.maxX == r.minX { runs[runs.count - 1] = last.union(r) }
            else { runs.append(r) }
        }
        let snapped = Self.merge(runs, gap: Self.side).map { Self.snap($0, unit: unit, in: bounds) }
        return Self.merge(snapped, gap: 0)
    }

    /// Rectangles that touch or lie within `gap` of each other become one, until none do.
    public static func merge(_ rects: [CGRect], gap: CGFloat) -> [CGRect] {
        var out = rects.filter { !$0.isEmpty }
        var joined = true
        while joined {
            joined = false
            outer: for i in out.indices {
                for j in out.indices where j > i && out[i].insetBy(dx: -gap / 2, dy: -gap / 2).intersects(out[j].insetBy(dx: -gap / 2, dy: -gap / 2)) {
                    out[i] = out[i].union(out[j]); out.remove(at: j); joined = true
                    break outer
                }
            }
        }
        return out.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
    }
    /// Give a changed control its neighbors without turning caret-sized changes into large images.
    public static func context(_ rect: CGRect, in size: CGSize) -> CGRect {
        let margin = min(192, max(32, min(rect.width, rect.height)))
        return rect.insetBy(dx: -margin, dy: -margin).integral.intersection(CGRect(origin: .zero, size: size))
    }

    /// Out to whole multiples of `unit` (the model's token side in points), inside `bounds`.
    public static func snap(_ rect: CGRect, unit: Double, in bounds: CGRect) -> CGRect {
        guard unit > 0 else { return rect.intersection(bounds) }
        let u = CGFloat(unit)
        let x0 = (rect.minX / u).rounded(.down) * u, y0 = (rect.minY / u).rounded(.down) * u
        let x1 = (rect.maxX / u).rounded(.up) * u, y1 = (rect.maxY / u).rounded(.up) * u
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).intersection(bounds)
    }
}
