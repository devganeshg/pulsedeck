import Foundation
import PulseDeckCore
import CPulseDeckSensors

/// Bounded, worker-only hardware diagnostics; fields are read from the snapshot cache.
/// A CLI deadline does not attempt to cancel a kernel call. A worker owns the handle
/// until it returns; the CLI exits at the deadline even if a driver is wedged.
public enum SensorDiagnostics {
    private final class ResultBox: @unchecked Sendable {
        let lock = NSLock()
        var result: [String: Any] = [:]
        var cancelled = false
    }

    public static func run(timeout: TimeInterval = 5, sampleInterval: TimeInterval = 0.3) -> Data {
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let limit = timeout.isFinite ? min(5, max(0, timeout)) : 5
        let interval = sampleInterval.isFinite ? min(1, max(0.26, sampleInterval)) : 0.3
        var result: [String: Any] = ["os": os, "chip": NSNull(), "chipAvailability": "unavailable",
                                     "samples": [], "timedOut": true]
        guard limit > 0 else { return try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) }
        DispatchQueue.global(qos: .utility).async {
            let sensors = SensorBridge()
            defer { sensors.close(); done.signal() }
            let mach = MachSampler()
            var samples = [[String: Any]]()
            for index in 0..<2 {
                box.lock.lock()
                let cancelled = box.cancelled
                box.lock.unlock()
                if cancelled { return }
                if index > 0 { Thread.sleep(forTimeInterval: interval) } // Deliberate residency delta interval.
                var cpu: [String: Any] = ["value": NSNull(), "availability": "unavailable", "source": "Mach.host_processor_info"]
                do {
                    let reading = try mach.sampleCPU().usage
                    cpu["value"] = reading.value as Any? ?? NSNull()
                    cpu["availability"] = reading.availability.rawValue
                } catch {
                    cpu["availability"] = (error as? CollectionFailure)?.availability.rawValue ?? "unavailable"
                    cpu["osError"] = (error as? CollectionFailure)?.osError as Any? ?? NSNull()
                }
                _ = sensors.sampleGPU() // The only hardware acquisition path, on this worker.
                samples.append(["cpuUsage": cpu, "sensors": sensors.diagnosticFields()])
            }
            let chip = sensors.chip
            box.lock.lock()
            box.result = ["os": os, "chip": chip as Any? ?? NSNull(), "chipAvailability": chip == nil ? "unavailable" : "available",
                          "samples": samples, "timedOut": false,
                          "note": "Null IOReport results without an OS error are unavailable, not proof of denial or unsupported hardware. SMC keys are associated, uncalibrated sensors."]
            box.lock.unlock()
        }
        let completed = done.wait(timeout: .now() + limit) == .success
        box.lock.lock()
        if completed { result = box.result }
        else { box.cancelled = true }
        box.lock.unlock()
        return try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
    }
}

/// Only sampleGPU enters the serial hardware worker. CPU, chip and diagnostic
/// reads take an independent short cache lock and never wait for driver/reset work.
public final class SensorBridge {
    private let worker = DispatchQueue(label: "PulseDeck.private-sensors", qos: .utility)
    private let cacheLock = NSLock()
    // Handle/open state is confined to worker; all other mutable state uses cacheLock.
    private var handle: OpaquePointer?
    private var opened = false
    private var cached: FMSnapshot?
    private var cachedAt = -Double.infinity
    private var capturedAt = Date()
    private var cachedChip: String?
    private var generation: UInt64 = 0
    private var closed = false
    private let acquire: (() -> FMSnapshot)?
    private let resetHardware: () -> Void
    private let clock: () -> TimeInterval
    private let maxCacheAge: TimeInterval

    /// The acquisition/reset closures replace the real driver boundary, not the cache
    /// or scheduling behavior. Initialization never opens or samples hardware.
    public init(acquire: (() -> FMSnapshot)? = nil, resetHardware: @escaping () -> Void = {},
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, maxCacheAge: TimeInterval = 6) {
        self.acquire = acquire
        self.resetHardware = resetHardware
        self.clock = clock
        self.maxCacheAge = maxCacheAge.isFinite && maxCacheAge > 0 ? maxCacheAge : 6
    }

    deinit {
        // Detach ownership: never close concurrently with an already queued driver call.
        let handle = self.handle
        worker.async { if let handle { fm_sensors_close(handle) } }
    }

    public func close() {
        cacheLock.lock()
        guard !closed else { cacheLock.unlock(); return }
        closed = true
        generation &+= 1
        cached = nil
        cachedChip = nil
        cachedAt = -Double.infinity
        worker.async { [self] in
            if let handle { fm_sensors_close(handle) }
            handle = nil
        }
        cacheLock.unlock()
    }

    /// Invalidates synchronously; actual C reset runs behind acquisition on worker.
    /// A generation token prevents any pre-reset call from refilling the cache.
    public func reset() {
        cacheLock.lock()
        guard !closed else { cacheLock.unlock(); return }
        generation &+= 1
        cached = nil
        cachedAt = -Double.infinity
        worker.async { [self] in
            if let handle { fm_sensors_reset(handle) }
            resetHardware()
        }
        cacheLock.unlock()
    }

    public var chip: String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedChip
    }

    private static func missingSnapshot() -> FMSnapshot {
        var raw = FMSnapshot()
        var reading = FMReading()
        reading.status = FM_UNAVAILABLE
        raw.cpu_p_usage = reading; raw.cpu_e_usage = reading
        raw.cpu_p_frequency = reading; raw.cpu_e_frequency = reading
        raw.gpu_usage = reading; raw.gpu_frequency = reading
        raw.cpu_temperature = reading; raw.gpu_temperature = reading
        return raw
    }

    private func snapshot() -> (FMSnapshot, Date, Bool) {
        cacheLock.lock()
        let raw = cached
        let date = capturedAt
        let time = cachedAt
        cacheLock.unlock()
        return (raw ?? Self.missingSnapshot(), raw == nil ? Date() : date,
                raw != nil && clock() - time > maxCacheAge)
    }

    private final class SampleResult: @unchecked Sendable {
        // Written on worker, read only after the semaphore establishes completion.
        var value: (FMSnapshot, Date) = (SensorBridge.missingSnapshot(), Date())
    }

    private func sample() -> (FMSnapshot, Date) {
        cacheLock.lock()
        let token = generation
        let isClosed = closed
        cacheLock.unlock()
        guard !isClosed else { return (Self.missingSnapshot(), Date()) }
        let result = SampleResult()
        let done = DispatchSemaphore(value: 0)
        // async is deliberate: DispatchQueue.sync may execute inline on the caller.
        worker.async { [self] in
            result.value = sampleOnWorker(token: token)
            done.signal()
        }
        done.wait()
        return result.value
    }

    private func sampleOnWorker(token: UInt64) -> (FMSnapshot, Date) {
        cacheLock.lock()
        let valid = token == generation && !closed
        cacheLock.unlock()
        guard valid else { return (Self.missingSnapshot(), Date()) }
        var raw = Self.missingSnapshot()
        var chip: String?
        if let acquire {
            raw = acquire()
        } else {
            if !opened { handle = fm_sensors_open(); opened = true }
            fm_sensors_sample(handle, &raw)
            var name = [CChar](repeating: 0, count: 128)
            fm_sensors_chip(handle, &name, name.count)
            let value = String(cString: name)
            chip = value.isEmpty ? nil : value
        }
        let date = Date()
        let now = clock()
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard token == generation && !closed else { return (Self.missingSnapshot(), date) }
        cached = raw
        capturedAt = date
        cachedAt = now
        cachedChip = chip
        return (raw, date)
    }

    private static func reading(_ raw: FMReading, at: Date, source: String, stale: Bool = false) -> MetricReading {
        var raw = raw
        let label = withUnsafePointer(to: &raw.sensor) {
            $0.withMemoryRebound(to: CChar.self, capacity: 128) { String(cString: $0) }
        }
        let availability: MetricAvailability
        switch raw.status {
        case FM_AVAILABLE: availability = stale ? .stale : .available
        case FM_DENIED: availability = .denied
        case FM_UNSUPPORTED: availability = .unsupported
        default: availability = .unavailable
        }
        return MetricReading(value: availability == .available ? raw.value : nil,
                             capturedAt: at, source: source,
                             sensorLabel: label.isEmpty ? nil : label, availability: availability)
    }

    /// Cache-only, including before the first private sample and during reset/acquisition.
    public func sampleCPU(merging mach: ProcessorMetrics) -> ProcessorMetrics {
        let (raw, date, stale) = snapshot()
        let pFrequency = Self.reading(raw.cpu_p_frequency, at: date, source: "IOReport.CPU.P.active-frequency", stale: stale)
        let eFrequency = Self.reading(raw.cpu_e_frequency, at: date, source: "IOReport.CPU.E.active-frequency", stale: stale)
        // Never average P and E frequencies without core-count/residency weights.
        // The primary slot explicitly represents P; both tiers remain separately accessible.
        return ProcessorMetrics(
            usage: mach.usage, frequencyMHz: pFrequency,
            temperatureC: Self.reading(raw.cpu_temperature, at: date, source: "AppleSMC.read-only", stale: stale),
            performanceUsage: Self.reading(raw.cpu_p_usage, at: date, source: "IOReport.CPU.P.residency", stale: stale),
            efficiencyUsage: Self.reading(raw.cpu_e_usage, at: date, source: "IOReport.CPU.E.residency", stale: stale),
            performanceFrequencyMHz: pFrequency, efficiencyFrequencyMHz: eFrequency
        )
    }

    public func sampleGPU() -> ProcessorMetrics {
        let (raw, date) = sample()
        return ProcessorMetrics(
            usage: Self.reading(raw.gpu_usage, at: date, source: "IOReport.GPU.residency"),
            frequencyMHz: Self.reading(raw.gpu_frequency, at: date, source: "IOReport.GPU.active-frequency"),
            temperatureC: Self.reading(raw.gpu_temperature, at: date, source: "AppleSMC.read-only")
        )
    }

    /// Includes raw OS errors without losing the per-field denied/unsupported distinction.
    /// Reads the last private sample; callers must request sampleGPU on a worker first.
    public func diagnosticFields() -> [String: Any] {
        let (raw, date, stale) = snapshot()
        let fields: [(String, FMReading, String)] = [
            ("cpuPUsage", raw.cpu_p_usage, "IOReport.CPU.P.residency"),
            ("cpuEUsage", raw.cpu_e_usage, "IOReport.CPU.E.residency"),
            ("cpuPFrequencyMHz", raw.cpu_p_frequency, "IOReport.CPU.P.active-frequency"),
            ("cpuEFrequencyMHz", raw.cpu_e_frequency, "IOReport.CPU.E.active-frequency"),
            ("gpuUsage", raw.gpu_usage, "IOReport.GPU.residency"),
            ("gpuFrequencyMHz", raw.gpu_frequency, "IOReport.GPU.active-frequency"),
            ("cpuTemperatureC", raw.cpu_temperature, "AppleSMC.read-only"),
            ("gpuTemperatureC", raw.gpu_temperature, "AppleSMC.read-only")
        ]
        return Dictionary(uniqueKeysWithValues: fields.map { name, raw, source in
            let metric = Self.reading(raw, at: date, source: source, stale: stale)
            return (name, ["value": metric.value as Any? ?? NSNull(),
                           "availability": metric.availability.rawValue,
                           "source": metric.source,
                           "sensor": metric.sensorLabel as Any? ?? NSNull(),
                           "osError": raw.error == 0 ? NSNull() : raw.error as Any,
                           "capturedAt": ISO8601DateFormatter().string(from: date)] as [String: Any])
        })
    }
}
