import Foundation
import Dispatch
import AppKit
import PulseDeckCore

/// Three independent serial workers, with short state transitions on a fourth queue.
/// A slow private collector never holds up CPU/memory publication.
public final class MetricCoordinator {
    public struct Intervals: Equatable {
        public let cpu: TimeInterval
        public let memory: TimeInterval
        public let gpu: TimeInterval

        public init(cpu: TimeInterval = 2, memory: TimeInterval = 2, gpu: TimeInterval = 2) {
            self.cpu = Self.valid(cpu)
            self.memory = Self.valid(memory)
            self.gpu = Self.valid(gpu)
        }

        private static func valid(_ value: TimeInterval) -> TimeInterval {
            Preferences.refreshIntervals.contains(value) ? value : 2
        }

        fileprivate var values: [TimeInterval] { [cpu, memory, gpu] }
    }

    private enum Sample {
        case cpu(ProcessorMetrics)
        case memory(MemoryMetrics?)
        case gpu(ProcessorMetrics)
    }

    public struct Diagnostics {
        public let chip: String?
        public let privateFailures: Int
        public let privateRetryAfter: TimeInterval?
    }

    private let diagnosticChip: () -> String?
    private let state = DispatchQueue(label: "PulseDeck.collector-state", qos: .utility)
    private let workers = ["cpu", "memory", "gpu"].map { DispatchQueue(label: "PulseDeck.collector.\($0)", qos: .utility) }
    private let cpu: () throws -> ProcessorMetrics
    private let memory: () throws -> MemoryMetrics?
    private let gpu: () throws -> ProcessorMetrics
    private let resetCPU: () -> Void
    private let resetGPU: () -> Void
    private let invalidatePrivateCache: () -> Void
    private let clock: () -> TimeInterval
    private let date: () -> Date
    private let callbackDelivery: DispatchQueue
    private let onUpdate: (MetricSnapshot) -> Void
    private let diagnosticLog: DiagnosticLog?
    private var intervals: Intervals
    private var inFlight = [false, false, false]
    private var nextDue = [-Double.infinity, -Double.infinity, -Double.infinity]
    private var privateFailures = 0
    private var generation: UInt64 = 0
    private var paused = false
    private var latest: MetricSnapshot
    private var timer: DispatchSourceTimer?
    private var wakeObserver: NSObjectProtocol?

    /// Live collectors keep CPU usage on Mach and merge only private supplements.
    public convenience init(intervals: Intervals = .init(),
                            gpu: (() throws -> ProcessorMetrics)? = nil,
                            resetGPU: @escaping () -> Void = {},
                            diagnosticLog: DiagnosticLog? = nil,
                            callbackQueue: DispatchQueue = .main,
                            onUpdate: @escaping (MetricSnapshot) -> Void = { _ in }) {
        let pressure = MemoryPressureMonitor()
        let sampler = MachSampler(pressure: { pressure.pressure })
        let sensors = SensorBridge()
        self.init(cpu: { sensors.sampleCPU(merging: try sampler.sampleCPU()) },
                  memory: sampler.sampleMemory, gpu: gpu ?? { sensors.sampleGPU() },
                  resetCPU: sampler.resetBaseline,
                  resetGPU: resetGPU, invalidatePrivateCache: sensors.reset, intervals: intervals,
                  diagnosticChip: { sensors.chip }, diagnosticLog: diagnosticLog, callbackQueue: callbackQueue, onUpdate: onUpdate)
    }

    /// Injected acquisition/clock are also the production integration seam for private
    /// sensors. Sources execute off-main; onUpdate and cycle completion use callbackQueue.
    /// A source must bound its own underlying OS call; an inflight call is never duplicated.
    public init(cpu: @escaping () throws -> ProcessorMetrics,
                memory: @escaping () throws -> MemoryMetrics?,
                gpu: @escaping () throws -> ProcessorMetrics,
                resetCPU: @escaping () -> Void = {}, resetGPU: @escaping () -> Void = {},
                invalidatePrivateCache: @escaping () -> Void = {},
                intervals: Intervals = .init(),
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                date: @escaping () -> Date = Date.init,
                diagnosticChip: @escaping () -> String? = { nil },
                diagnosticLog: DiagnosticLog? = nil,
                callbackQueue: DispatchQueue = .main,
                onUpdate: @escaping (MetricSnapshot) -> Void = { _ in }) {
        self.cpu = cpu
        self.memory = memory
        self.gpu = gpu
        self.resetCPU = resetCPU
        self.resetGPU = resetGPU
        self.invalidatePrivateCache = invalidatePrivateCache
        self.intervals = intervals
        self.clock = clock
        self.date = date
        self.diagnosticChip = diagnosticChip
        self.diagnosticLog = diagnosticLog
        callbackDelivery = DispatchQueue(label: "PulseDeck.callback-delivery", target: callbackQueue)
        self.onUpdate = onUpdate
        latest = Self.emptySnapshot(at: date())
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                         object: nil, queue: nil) { [weak self] _ in
            self?.wake()
        }
    }

    deinit {
        timer?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    public var snapshot: MetricSnapshot { state.sync { latest } }
    /// Cache-only: no new sensor handles, OS sampling, or driver waits on the UI thread.
    public var diagnostics: Diagnostics {
        state.sync {
            Diagnostics(chip: diagnosticChip(), privateFailures: privateFailures,
                privateRetryAfter: !paused && privateFailures >= 3 ? max(0, nextDue[2] - clock()) : nil)
        }
    }

    /// Starts an immediate cycle and a retained timer. Initialization alone does not start polling.
    public func start() {
        state.sync {
            guard timer == nil else { return }
            // stop leaves the lifecycle paused and has already queued resets.
            paused = false
            let timer = DispatchSource.makeTimerSource(queue: state)
            timer.setEventHandler { [weak self] in self?.cycle() }
            self.timer = timer
            scheduleTimer()
            timer.resume()
        }
    }

    public func stop() {
        state.sync {
            timer?.cancel()
            timer = nil
            paused = true
            invalidate()
        }
    }

    /// Completes after samples newly launched by this cycle; already-inflight collectors
    /// are skipped rather than queued. Updates publish independently as each source finishes.
    public func cycle(completion: @escaping (MetricSnapshot) -> Void = { _ in }) {
        state.async { [self] in
            let group = DispatchGroup()
            if !paused {
                let now = clock()
                for index in 0..<3 where !inFlight[index] && now >= nextDue[index] {
                    inFlight[index] = true
                    // Normal cadence is measured from launch, not completion.
                    nextDue[index] = now + intervals.values[index]
                    let token = generation
                    group.enter()
                    workers[index].async { [self] in
                        let result: Result<Sample, Error> = Result {
                            switch index {
                            case 0: return .cpu(try cpu())
                            case 1: return .memory(try memory())
                            default: return .gpu(try gpu())
                            }
                        }
                        state.async { [self] in
                            inFlight[index] = false
                            if token == generation && !paused {
                                apply(result, index: index)
                            }
                            scheduleTimer()
                            group.leave()
                        }
                    }
                }
            }
            scheduleTimer()
            group.notify(queue: state) { [self] in
                deliver(completion, refreshIfInvalidated: true)
            }
        }
    }

    public func setIntervals(_ intervals: Intervals) {
        state.sync {
            self.intervals = intervals
            let now = clock()
            for index in 0..<3 {
                // A preference change must not bypass a private-failure backoff.
                if index != 2 || privateFailures < 3 { nextDue[index] = now + intervals.values[index] }
            }
            if timer != nil { scheduleTimer() }
        }
    }

    public func setRefreshInterval(_ interval: TimeInterval) {
        setIntervals(Intervals(cpu: interval, memory: interval, gpu: interval))
    }

    public func pause() {
        state.sync {
            paused = true
            // Invalidate pending results now; reset baselines once, on resume.
            generation &+= 1
            latest = Self.emptySnapshot(at: date())
            publish()
        }
    }

    public func resume() {
        state.sync {
            guard paused else { return }
            paused = false
            invalidate()
            scheduleTimer()
        }
    }

    /// Also invoked by the retained NSWorkspace wake observer. Resets run on their
    /// own worker queues behind any old acquisition, before any new acquisition.
    public func wake() {
        state.sync {
            invalidate()
            scheduleTimer()
        }
    }

    private func scheduleTimer() {
        guard let timer else { return }
        // Schedule the earliest actual due time rather than testing eligibility on a
        // repeating timer's jittery ticks (which can miss a whole interval).
        let pending = (0..<3).filter { !inFlight[$0] }.map { nextDue[$0] }
        let wait: TimeInterval
        if paused || pending.isEmpty { wait = intervals.values.min() ?? 2 }
        else { wait = max(0, (pending.min() ?? clock()) - clock()) }
        timer.schedule(deadline: .now() + wait, leeway: .milliseconds(50))
    }

    private func invalidate() {
        generation &+= 1
        privateFailures = 0
        nextDue = [-Double.infinity, -Double.infinity, -Double.infinity]
        latest = Self.emptySnapshot(at: date())
        let resetCPU = self.resetCPU
        let resetGPU = self.resetGPU
        // Cache invalidation must be fast and driver-free. Each baseline/reset runs
        // only behind its own collector; CPU never waits for the private worker.
        invalidatePrivateCache()
        workers[0].async { resetCPU() }
        workers[2].async { resetGPU() }
        publish()
    }

    private func apply(_ result: Result<Sample, Error>, index: Int) {
        let now = date()
        var cpuValue = latest.cpu
        var gpuValue = latest.gpu
        var memoryValue = latest.memory
        var availability: MetricAvailability = .available
        var osError: Int32?
        switch result {
        case .success(.cpu(let value)):
            cpuValue = value
            availability = Self.status(value)
        case .success(.memory(let value)):
            memoryValue = value
            availability = value == nil ? .unavailable : .available
        case .success(.gpu(let value)):
            gpuValue = value
            availability = Self.status(value)
        case .failure(let error):
            let failure = error as? CollectionFailure
            availability = failure?.availability ?? .unavailable
            osError = failure?.osError
            switch index {
            case 0: cpuValue = Self.unknownProcessor(source: "cpu", at: now, availability: availability)
            case 1: memoryValue = nil
            default: gpuValue = Self.unknownProcessor(source: "private-gpu", at: now, availability: availability)
            }
        }
        if index == 2 {
            privateFailures = availability == .available ? 0 : min(privateFailures + 1, 3)
        }
        if index == 2 && privateFailures >= 3 { nextDue[index] = clock() + 30 }
        latest = MetricSnapshot(cpu: cpuValue, gpu: gpuValue, memory: memoryValue, timestamp: now)
        let source: DiagnosticLog.Source = index == 0 ? .cpu : index == 1 ? .memory : .gpu
        // Logging failure never prevents collection or changes metric availability.
        try? diagnosticLog?.record(source: source, availability: availability, osError: osError)
        publish()
    }

    private func publish() {
        deliver(onUpdate)
    }

    /// Called on state; validate again on the serial delivery queue, then leave state
    /// before invoking user code so callbacks can safely read state or change lifecycle.
    private func deliver(_ callback: @escaping (MetricSnapshot) -> Void, refreshIfInvalidated: Bool = false) {
        let value = latest
        let token = generation
        callbackDelivery.async { [self] in
            let current: MetricSnapshot? = state.sync {
                if token == generation { return value }
                return refreshIfInvalidated ? latest : nil
            }
            if let current { callback(current) }
        }
    }

    private static func status(_ value: ProcessorMetrics) -> MetricAvailability {
        let readings = [value.usage, value.frequencyMHz, value.temperatureC, value.performanceUsage, value.efficiencyUsage].compactMap { $0 }
        if readings.contains(where: { $0.availability == .available }) { return .available }
        if readings.contains(where: { $0.availability == .denied }) { return .denied }
        if readings.allSatisfy({ $0.availability == .unsupported }) { return .unsupported }
        return .unavailable
    }

    private static func unknownProcessor(source: String, at date: Date, availability: MetricAvailability = .unavailable) -> ProcessorMetrics {
        let reading = MetricReading(value: nil, capturedAt: date, source: source, availability: availability)
        return ProcessorMetrics(usage: reading, frequencyMHz: reading, temperatureC: reading)
    }

    private static func emptySnapshot(at date: Date) -> MetricSnapshot {
        MetricSnapshot(cpu: unknownProcessor(source: "cpu", at: date),
                       gpu: unknownProcessor(source: "private-gpu", at: date), memory: nil, timestamp: date)
    }
}
