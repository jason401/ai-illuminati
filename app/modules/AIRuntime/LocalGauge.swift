import Foundation
import Combine
import IOKit

// What a model on this Mac takes of it, for the menu bar, the usage panel and the chat window. Read only while a model
// is in memory (memory every 5 s) and while a chat asks for the GPU (every second); nothing is read when no local
// model is set up.
public enum LocalGauge {
    // macOS's memory pressure (kern.memorystatus_vm_pressure_level): colors go by it, not by "used %", which file
    // cache keeps high on every Mac.
    public enum Pressure: Int { case normal, warn, critical }

    // Bytes. `used` is what Activity Monitor calls Memory Used (app memory + wired + compressed, no file cache);
    // `model` is the model's part of it (an MLX run's process tree footprint, or what Ollama says it holds).
    public struct Memory: Equatable {
        public let total: Int64, used: Int64, model: Int64, swap: Int64
        public let pressure: Pressure
        public var others: Int64 { max(0, used - model) }
        public var free: Int64 { max(0, total - used) }
        init(total: Int64, used: Int64, model: Int64, swap: Int64, pressure: Pressure) {
            self.total = max(total, 1); self.used = min(max(used, 0), self.total); self.model = min(max(model, 0), self.used)
            self.swap = max(swap, 0); self.pressure = pressure
        }
    }

    // "6.1" (GB, one decimal) and "18" for a whole Mac's memory.
    public static func gb(_ bytes: Int64) -> String { String(format: "%.1f", Double(bytes) / 1_073_741_824) }
    public static func wholeGB(_ bytes: Int64) -> String { String(Int((Double(bytes) / 1_073_741_824).rounded())) }
    // Minutes until the model leaves memory (rounded up), nil while it stays (answering, or no keep time).
    public static func minutesLeft(_ until: Date?, now: Date = Date()) -> Int? {
        until.map { max(0, Int(($0.timeIntervalSince(now) / 60).rounded(.up))) }
    }

    public static func memory(model: Int64) -> Memory {
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        let page = Int64(vm_kernel_page_size)
        let used = ok == KERN_SUCCESS
            ? (Int64(stats.internal_page_count) - Int64(stats.purgeable_count) + Int64(stats.wire_count) + Int64(stats.compressor_page_count)) * page
            : 0
        var swap = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        let swapped = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 ? Int64(swap.xsu_used) : 0
        return Memory(total: total, used: used, model: model, swap: swapped, pressure: pressure())
    }

    // Free, inactive and purgeable pages, as the MLX helper counts them (its vm_stat "free" leaves speculative out and
    // adds it back, so free_count holds both); nil when unreadable.
    static func ready() -> Int64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard ok == KERN_SUCCESS else { return nil }
        return (Int64(stats.free_count) + Int64(stats.inactive_count) + Int64(stats.purgeable_count)) * Int64(vm_kernel_page_size)
    }

    // Wired pages: what no app can push out (the MLX helper's physical_gb leaves them); nil when unreadable.
    static func wired() -> Int64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        return ok == KERN_SUCCESS ? Int64(stats.wire_count) * Int64(vm_kernel_page_size) : nil
    }

    static func pressure() -> Pressure {
        var level: Int32 = 0, size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .normal }
        return level >= 4 ? .critical : level >= 2 ? .warn : .normal
    }

    // The other Mac's numbers from the MLX helper (GB).
    static func memory(totalGB: Double, usedGB: Double, modelGB: Double, swapGB: Double, pressure level: Int) -> Memory {
        let gb = 1_073_741_824.0
        return Memory(total: Int64(totalGB * gb), used: Int64(usedGB * gb), model: Int64(modelGB * gb), swap: Int64(swapGB * gb),
                      pressure: level >= 4 ? .critical : level >= 2 ? .warn : .normal)
    }

    // The whole Mac's GPU use now, 0–100 (IOAccelerator's "Device Utilization %"; macOS has no public number per
    // process, so other apps' GPU work is in it). nil when the GPU does not say.
    public static func gpu() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                  let value = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            best = max(best ?? 0, min(max(value, 0), 100))
        }
        return best
    }
}

// The model in memory and what it takes, kept fresh for every screen that shows it (one reader for all of them).
// Every 15 s it asks which model is in memory (Ollama's /api/ps and the servers the app started; about nothing when
// none runs), every 5 s while one is, and at once when a local answer starts or ends.
public final class LocalWatch: ObservableObject {
    public static let shared = LocalWatch()

    public struct Sample: Equatable { public let at: Date; public let percent: Double }

    @Published public private(set) var loaded: LocalModel.Loaded?
    @Published public private(set) var memory: LocalGauge.Memory?
    @Published public private(set) var peer: LocalGauge.Memory?     // the other Mac of a two-Mac run (read when asked)
    @Published public private(set) var peerFailed = false           // the last ask did not reach it
    @Published public private(set) var answering = false
    @Published public private(set) var gpu: [Sample] = []           // the last 60 s, newest last

    // The app's switch: local models set up and turned on. Off: nothing is read.
    public var enabled: () -> Bool = { false }

    private var timer: Timer?
    private var gpuTimer: Timer?
    private var gpuWanted: Set<String> = []
    private var reading = false, again = false
    private var peerRead: Date?
    private let queue = DispatchQueue(label: "local-watch", qos: .utility)

    public func start() {
        guard timer == nil else { return }
        schedule(15)
        refresh()
    }

    // Reads again now (the panel opens, a model was unloaded).
    public func refresh() {
        DispatchQueue.main.async { [self] in
            guard !reading else { again = true; return }
            guard enabled() else { publish(nil, nil); return }
            reading = true
            queue.async { [self] in
                let loaded = LocalModel.loaded()
                let memory = loaded.map { LocalGauge.memory(model: $0.bytes) }
                DispatchQueue.main.async { [self] in
                    reading = false
                    publish(loaded, memory)
                    if again { again = false; refresh() }
                }
            }
        }
    }
    // An answer started or ended: Ollama lists the model a moment after it loads.
    func refreshSoon() {
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.refresh() }
    }

    private func publish(_ loaded: LocalModel.Loaded?, _ memory: LocalGauge.Memory?) {
        let busy = LocalModel.answering
        if self.loaded != loaded { self.loaded = loaded }
        if self.memory != memory { self.memory = memory }
        if answering != busy { answering = busy }
        if loaded?.pair != true, peer != nil || peerFailed { peer = nil; peerFailed = false; peerRead = nil }
        schedule(loaded == nil ? 15 : 5)
    }

    private func schedule(_ seconds: TimeInterval) {
        guard timer?.timeInterval != seconds else { return }
        timer?.invalidate()
        let ticker = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in self?.refresh() }
        ticker.tolerance = seconds / 5
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    // The other Mac's memory for a two-Mac run (ssh, a second or two): when the panel opens, at most every 10 s.
    public func refreshPeer() {
        guard loaded?.pair == true, peerRead.map({ Date().timeIntervalSince($0) > 10 }) ?? true else { return }
        peerRead = Date()
        queue.async { [weak self] in
            let memory = MLXCluster.peerMemory()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loaded?.pair == true else { return }
                self.peer = memory
                self.peerFailed = memory == nil
            }
        }
    }

    // A chat window shows the GPU: sampled every second while at least one asks (`by` tells them apart).
    public func wantGPU(_ on: Bool, by key: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        if on { gpuWanted.insert(key) } else { gpuWanted.remove(key) }
        if gpuWanted.isEmpty { gpuTimer?.invalidate(); gpuTimer = nil; return }
        guard gpuTimer == nil else { return }
        sampleGPU()
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.sampleGPU() }
        ticker.tolerance = 0.2
        RunLoop.main.add(ticker, forMode: .common)
        gpuTimer = ticker
    }

    private func sampleGPU() {
        queue.async { [weak self] in
            guard let percent = LocalGauge.gpu() else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let now = Date()
                self.gpu = self.gpu.filter { now.timeIntervalSince($0.at) < 60 } + [Sample(at: now, percent: percent)]
            }
        }
    }
}
