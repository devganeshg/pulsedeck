import Foundation
import Dispatch
import AppKit
import PulseDeckCore
import CPulseDeckSensors
@testable import PulseDeckMac

private func processor(_ value: Double?, availability: MetricAvailability = .available) -> ProcessorMetrics {
    let reading = MetricReading(value: value, capturedAt: Date(timeIntervalSince1970: 123), source: "fixture", availability: availability)
    return ProcessorMetrics(usage: reading, frequencyMHz: reading, temperatureC: reading)
}

private final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { storage = value }
    func read() -> T { lock.lock(); defer { lock.unlock() }; return storage }
    @discardableResult func change<R>(_ body: (inout T) -> R) -> R {
        lock.lock(); defer { lock.unlock() }; return body(&storage)
    }
}

private func cycle(_ coordinator: MetricCoordinator) throws -> MetricSnapshot {
    let done = DispatchSemaphore(value: 0)
    let result = LockedValue<MetricSnapshot?>(nil)
    coordinator.cycle { snapshot in result.change { $0 = snapshot }; done.signal() }
    try expect(done.wait(timeout: .now() + 3) == .success, "Cycle must finish within three seconds")
    guard let snapshot = result.read() else { throw TestFailure(description: "Missing snapshot") }
    return snapshot
}

func testCoordinatorDiagnosticsAndPreferenceReschedule() throws {
    let time = LockedValue(0.0)
    let calls = LockedValue(0)
    let coordinator = MetricCoordinator(cpu: { calls.change { $0 += 1 }; return processor(20) },
        memory: { nil }, gpu: { throw CollectionFailure.unavailable(1) },
        clock: { time.read() }, diagnosticChip: { "Fixture Chip" }, callbackQueue: .global())
    try expect(coordinator.diagnostics.chip == "Fixture Chip" && coordinator.diagnostics.privateFailures == 0, "diagnostics use provider cache without acquisition")
    for t in [0.0, 2, 4] { time.change { $0 = t }; _ = try cycle(coordinator) }
    try expect(coordinator.diagnostics.privateFailures == 3 && coordinator.diagnostics.privateRetryAfter == 30, "real private failure backoff exposed")
    coordinator.setRefreshInterval(1)
    time.change { $0 = 5 }; _ = try cycle(coordinator)
    try expect(calls.read() == 4 && coordinator.diagnostics.privateRetryAfter == 29, "healthy sampler rescheduled without bypassing private backoff")
    coordinator.stop()
    try expect(coordinator.diagnostics.privateRetryAfter == nil, "stopped sampler has no claimed retry countdown")
}

func testWakeDoesNotWaitForPrivateReset() throws {
    let gpuResetEntered = DispatchSemaphore(value: 0)
    let releaseGPUReset = DispatchSemaphore(value: 0)
    let cycleDone = DispatchSemaphore(value: 0)
    let cpuSampled = DispatchSemaphore(value: 0)
    let cpuReset = LockedValue(false)
    let crossedCPUReset = LockedValue(false)
    let gpuSampled = DispatchSemaphore(value: 0)
    let coordinator = MetricCoordinator(cpu: {
        if !cpuReset.read() { crossedCPUReset.change { $0 = true } }
        cpuSampled.signal()
        return processor(42)
    }, memory: { nil }, gpu: { gpuSampled.signal(); return processor(1) }, resetCPU: {
        cpuReset.change { $0 = true }
    }, resetGPU: {
        gpuResetEntered.signal()
        _ = releaseGPUReset.wait(timeout: .now() + 2)
    }, callbackQueue: .global())
    coordinator.wake()
    defer { releaseGPUReset.signal() }
    try expect(gpuResetEntered.wait(timeout: .now() + 1) == .success, "GPU reset entered")
    coordinator.cycle { _ in cycleDone.signal() }
    let sampledBeforeReset = cpuSampled.wait(timeout: .now() + 0.3) == .success
    let gpuCrossedReset = gpuSampled.wait(timeout: .now() + 0.05) == .success
    releaseGPUReset.signal()
    try expect(cycleDone.wait(timeout: .now() + 2) == .success, "Reset must not deadlock")
    try expect(sampledBeforeReset && !crossedCPUReset.read(), "CPU must only wait for its own baseline reset, never GPU reset")
    try expect(!gpuCrossedReset, "GPU reset and acquisition stay sequential")
}

func testBlockedSensorAcquisitionDoesNotBlockMachOrWake() throws {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let cpuPublished = DispatchSemaphore(value: 0)
    let ticks = LockedValue(UInt64(0))
    let acquisitions = LockedValue(0)
    let resets = LockedValue(0)
    let now = LockedValue(0.0)
    let sensors = SensorBridge(acquire: {
        acquisitions.change { $0 += 1 }
        entered.signal()
        _ = release.wait(timeout: .now() + 3)
        return FMSnapshot()
    }, resetHardware: { resets.change { $0 += 1 } })
    try expect(acquisitions.read() == 0, "constructing a bridge must not acquire hardware")
    let sampler = MachSampler(cpuTicks: {
        let n = ticks.change { $0 += 10; return $0 }
        return [CPUTicks(user: n, system: 0, idle: n, nice: 0)]
    })
    let coordinator = MetricCoordinator(cpu: { sensors.sampleCPU(merging: try sampler.sampleCPU()) },
        memory: { nil }, gpu: { sensors.sampleGPU() }, resetCPU: sampler.resetBaseline,
        resetGPU: {}, invalidatePrivateCache: sensors.reset, clock: { now.read() },
        callbackQueue: .global(), onUpdate: { snapshot in
            if snapshot.cpu.usage.source == "Mach.host_processor_info" { cpuPublished.signal() }
        })
    coordinator.cycle { _ in finished.signal() }
    defer { release.signal(); sensors.close() }
    try expect(entered.wait(timeout: .now() + 1) == .success, "private acquisition entered")
    try expect(cpuPublished.wait(timeout: .now() + 0.3) == .success, "Mach baseline must publish while real bridge acquisition is blocked")
    now.change { $0 = 2 }
    let independent = try cycle(coordinator)
    try expect(independent.cpu.usage.value == 50, "CPU completion and computed Mach usage must not wait for sensors")
    coordinator.wake()
    let woken = try cycle(coordinator)
    try expect(woken.cpu.usage.source == "Mach.host_processor_info" && woken.cpu.usage.value == nil, "wake must publish a new Mach baseline without waiting for the old private call")
    try expect(resets.read() == 0 && acquisitions.read() == 1, "hardware reset stays behind acquisition, without a duplicate call")
    release.signal()
    try expect(finished.wait(timeout: .now() + 2) == .success, "old private acquisition terminates")
    try expect(sensors.sampleCPU(merging: processor(50)).temperatureC.value == nil, "pre-wake acquisition must not refill the invalidated cache")
}

func testLiveCoordinatorBindsSensorSupplement() throws {
    let coordinator = MetricCoordinator(callbackQueue: .global())
    let snapshot = try cycle(coordinator)
    try expect(snapshot.cpu.usage.source == "Mach.host_processor_info", "live CPU stays Mach")
    try expect(snapshot.cpu.temperatureC.source == "AppleSMC.read-only", "live CPU gets sensor supplement")
    try expect(snapshot.gpu.usage.source == "IOReport.GPU.residency", "default coordinator binds real GPU bridge")
    coordinator.wake()
    let fresh = try cycle(coordinator)
    try expect(fresh.cpu.usage.value == nil, "wake discards Mach baseline")
    try expect(fresh.gpu.usage.value == nil, "wake discards IOReport delta baseline")
}

func testMachCPUStartsUnknownAndAggregatesAllCores() throws {
    let index = LockedValue(0)
    let sampler = MachSampler(cpuTicks: {
        let n = index.change { value in defer { value += 1 }; return value }
        if n == 0 { return [CPUTicks(user: 0, system: 0, idle: 100, nice: 0), CPUTicks(user: 0, system: 0, idle: 100, nice: 0)] }
        return [CPUTicks(user: 10, system: 0, idle: 110, nice: 0), CPUTicks(user: 80, system: 5, idle: 130, nice: 5)]
    })
    let first = try sampler.sampleCPU()
    try expect(first.usage.value == nil && first.usage.availability == .unavailable, "No CPU percentage before a baseline")
    let second = try sampler.sampleCPU()
    try expect(abs((second.usage.value ?? -1) - 100.0 / 140.0 * 100) < 0.0001, "CPU must sum per-core ticks, including nice and system, before normalization")
    try expect(second.frequencyMHz.value == nil && second.temperatureC.value == nil, "Mach must not invent private sensor readings")
    sampler.resetBaseline()
    let reset = try sampler.sampleCPU()
    try expect(reset.usage.value == nil, "Explicit reset must rebaseline")
}

func testMachCPUFailureDropsBaseline() throws {
    let count = LockedValue(0)
    let sampler = MachSampler(cpuTicks: {
        let n = count.change { $0 += 1; return $0 }
        if n == 2 { throw CollectionFailure.denied(5) }
        return [CPUTicks(user: UInt64(n * 10), system: 0, idle: UInt64(n * 10), nice: 0)]
    })
    _ = try sampler.sampleCPU()
    do { _ = try sampler.sampleCPU(); throw TestFailure(description: "Expected denial") }
    catch CollectionFailure.denied { }
    let recovered = try sampler.sampleCPU()
    try expect(recovered.usage.value == nil, "A failed capture invalidates the CPU interval")
}

func testMachMemoryUsesActualInputsAndPreservesUnknown() throws {
    let raw = MachSampler.VMReading(counters: VMCounters(active: 10, inactive: 5, wired: 3, compressed: 2, purgeable: 1, external: 4), pageSize: 16_384, physicalMemory: 1_000_000)
    let sampler = MachSampler(vm: { raw })
    let sample = try sampler.sampleMemory()
    try expect(sample?.usedBytes == 15 * 16_384 && sample?.totalBytes == 1_000_000, "VM must use Task2 math and measured page size/capacity")
    try expect(sample?.pressure == .unknown, "VM utilization does not imply normal pressure")
    let invalid = MachSampler(vm: { MachSampler.VMReading(counters: raw.counters, pageSize: 0, physicalMemory: raw.physicalMemory) })
    let unknown = try invalid.sampleMemory()
    try expect(unknown == nil, "Unknown memory must be nil, not zero")
}

func testPressureStartsUnknownAndSerializesEvents() throws {
    let monitor = MemoryPressureMonitor()
    try expect(monitor.pressure == .unknown, "Pressure starts unknown, not normal")
    DispatchQueue.concurrentPerform(iterations: 100) { n in
        monitor.receive(n % 2 == 0 ? .warning : .normal)
        _ = monitor.pressure
    }
    monitor.receive([.normal, .critical])
    try expect(monitor.pressure == .critical, "Critical wins when event flags are combined")
    monitor.receive(.warning)
    try expect(monitor.pressure == .warning, "Pressure callback updates must be retained")
    monitor.receive(.normal)
    try expect(monitor.pressure == .normal, "Normal must be explicitly observed")
}

func testCollectorsIsolateFailuresAndNeverUseMain() throws {
    let offMain = LockedValue(true)
    let coordinator = MetricCoordinator(cpu: {
        offMain.change { $0 = $0 && !Thread.isMainThread }; return processor(42)
    }, memory: {
        offMain.change { $0 = $0 && !Thread.isMainThread }; throw CollectionFailure.unavailable(9)
    }, gpu: { throw CollectionFailure.denied(13) }, callbackQueue: .global())
    let result = try cycle(coordinator)
    try expect(result.cpu.usage.value == 42, "GPU/memory failures must not suppress CPU")
    try expect(result.memory == nil, "Failed memory capture remains unknown")
    try expect(result.gpu.usage.availability == .denied, "Observed denial is not unsupported")
    try expect(offMain.read(), "CPU and memory sampling must run off the main thread")
}

func testPrivateBackoffAndSuccessReset() throws {
    let time = LockedValue(0.0)
    let calls = LockedValue((cpu: 0, gpu: 0))
    let coordinator = MetricCoordinator(cpu: { calls.change { $0.cpu += 1 }; return processor(42) }, memory: { nil }, gpu: {
        let n = calls.change { $0.gpu += 1; return $0.gpu }
        if n == 4 { return processor(12) }
        throw CollectionFailure.unavailable(1)
    }, clock: { time.read() }, callbackQueue: .global())
    for t in stride(from: 0.0, through: 32, by: 2) { time.change { $0 = t }; _ = try cycle(coordinator) }
    try expect(calls.read().gpu == 3 && calls.read().cpu == 17, "Only private GPU backs off after its third consecutive failure")
    time.change { $0 = 34 }; let recovered = try cycle(coordinator)
    try expect(recovered.gpu.usage.value == 12, "Private collector retries after thirty seconds")
    for t in [36.0, 38, 40] { time.change { $0 = t }; _ = try cycle(coordinator) }
    try expect(calls.read().gpu == 7, "Success resets the consecutive-failure counter and normal interval")
    time.change { $0 = 42 }; _ = try cycle(coordinator)
    try expect(calls.read().gpu == 7, "A fresh third failure reenters backoff")
}

func testUnavailablePrivateReadingsAlsoBackOff() throws {
    let time = LockedValue(0.0)
    let calls = LockedValue(0)
    let coordinator = MetricCoordinator(cpu: { processor(1) }, memory: { nil }, gpu: {
        calls.change { $0 += 1 }; return processor(nil, availability: .denied)
    }, clock: { time.read() }, callbackQueue: .global())
    for t in [0.0, 2, 4, 6] { time.change { $0 = t }; _ = try cycle(coordinator) }
    try expect(calls.read() == 3, "Unavailable returns count as private collector failures, not successes")
}

func testCollectorIntervalsAreIndependent() throws {
    let time = LockedValue(0.0)
    let calls = LockedValue([0, 0, 0])
    let coordinator = MetricCoordinator(cpu: { calls.change { $0[0] += 1 }; return processor(1) }, memory: {
        calls.change { $0[1] += 1 }; return MemoryMetrics(usedBytes: 10, totalBytes: 100)
    }, gpu: { calls.change { $0[2] += 1 }; return processor(2) }, intervals: .init(cpu: 1, memory: 2, gpu: 5), clock: { time.read() }, callbackQueue: .global())
    for t in 0...5 { time.change { $0 = Double(t) }; _ = try cycle(coordinator) }
    try expect(calls.read() == [6, 3, 2], "Each collector has its own approved cadence")
    coordinator.setRefreshInterval(5)
    time.change { $0 = 10 }; _ = try cycle(coordinator)
    time.change { $0 = 11 }; _ = try cycle(coordinator)
    try expect(calls.read() == [7, 4, 3], "Runtime refresh preference updates every collector")
    try expect(MetricCoordinator.Intervals(cpu: 3, memory: .nan, gpu: -1) == .init(), "Invalid cadence falls back to two seconds")
}

func testConcurrentCyclesDoNotOverlapAndPublishIndependently() throws {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let cpuPublished = DispatchSemaphore(value: 0)
    let calls = LockedValue(0)
    let coordinator = MetricCoordinator(cpu: { processor(42) }, memory: { nil }, gpu: {
        calls.change { $0 += 1 }; entered.signal()
        guard release.wait(timeout: .now() + 3) == .success else { throw CollectionFailure.unavailable(1) }
        return processor(5)
    }, callbackQueue: .global(), onUpdate: { snapshot in if snapshot.cpu.usage.value == 42 { cpuPublished.signal() } })
    coordinator.cycle { _ in finished.signal() }
    defer { release.signal() }
    try expect(entered.wait(timeout: .now() + 2) == .success, "Private collector should start")
    try expect(cpuPublished.wait(timeout: .now() + 2) == .success, "Healthy CPU must publish without waiting for blocked GPU")
    let group = DispatchGroup()
    DispatchQueue.concurrentPerform(iterations: 20) { _ in
        group.enter(); coordinator.cycle { _ in group.leave() }
    }
    try expect(group.wait(timeout: .now() + 2) == .success, "Concurrent cycles must not wait on an already-inflight collector")
    try expect(calls.read() == 1, "Only one sample per collector may be in flight")
    release.signal()
    try expect(finished.wait(timeout: .now() + 2) == .success, "Bounded blocked cycle must finish")
}

func testPauseResumeAndWakeRebaseline() throws {
    let time = LockedValue(0.0)
    let calls = LockedValue(0)
    let resets = LockedValue([0, 0])
    let coordinator = MetricCoordinator(cpu: { calls.change { $0 += 1 }; return processor(42) }, memory: { nil }, gpu: { processor(1) }, resetCPU: { resets.change { $0[0] += 1 } }, resetGPU: { resets.change { $0[1] += 1 } }, clock: { time.read() }, callbackQueue: .global())
    _ = try cycle(coordinator)
    coordinator.pause()
    time.change { $0 = 10 }; _ = try cycle(coordinator)
    try expect(calls.read() == 1, "Paused collectors must not execute")
    coordinator.resume()
    try expect(coordinator.snapshot.cpu.usage.value == nil, "Resume must clear stale readings immediately")
    _ = try cycle(coordinator)
    try expect(resets.read() == [1, 1] && calls.read() == 2, "Resume resets both baselines before sampling")
    coordinator.wake()
    try expect(coordinator.snapshot.cpu.usage.value == nil, "Wake must invalidate old CPU intervals")
    _ = try cycle(coordinator)
    try expect(resets.read() == [2, 2], "Wake must reset private subscriptions too")
}

func testWakeDiscardsInflightResults() throws {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    let coordinator = MetricCoordinator(cpu: {
        entered.signal(); _ = release.wait(timeout: .now() + 3); return processor(99)
    }, memory: { nil }, gpu: { processor(1) }, callbackQueue: .global())
    coordinator.cycle { _ in done.signal() }
    defer { release.signal() }
    try expect(entered.wait(timeout: .now() + 2) == .success, "CPU must enter")
    coordinator.wake()
    release.signal()
    try expect(done.wait(timeout: .now() + 2) == .success, "Inflight cycle must terminate")
    try expect(coordinator.snapshot.cpu.usage.value == nil, "Pre-wake completion must not replace the unknown post-wake baseline")
}

private func queuedDeliveries(after invalidate: (MetricCoordinator) -> Void) throws -> (updates: [MetricSnapshot], completion: MetricSnapshot) {
    let callbackQueue = DispatchQueue(label: "PulseDeck.tests.suspended-callbacks")
    let updates = LockedValue<[MetricSnapshot]>([])
    let result = LockedValue<MetricSnapshot?>(nil)
    let completed = DispatchSemaphore(value: 0)
    let cleared = DispatchSemaphore(value: 0)
    let coordinator = MetricCoordinator(cpu: { processor(42) }, memory: {
        MemoryMetrics(usedBytes: 40, totalBytes: 100)
    }, gpu: { processor(1) }, callbackQueue: callbackQueue, onUpdate: { snapshot in
        updates.change { $0.append(snapshot) }
        if snapshot.cpu.usage.value == nil && snapshot.gpu.usage.value == nil && snapshot.memory == nil { cleared.signal() }
    })
    callbackQueue.suspend()
    var suspended = true
    defer { if suspended { callbackQueue.resume() } }
    coordinator.cycle { snapshot in result.change { $0 = snapshot }; completed.signal() }
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    var captured = coordinator.snapshot
    while (captured.cpu.usage.value != 42 || captured.gpu.usage.value != 1 || captured.memory == nil)
            && ProcessInfo.processInfo.systemUptime < deadline {
        captured = coordinator.snapshot
    }
    try expect(captured.cpu.usage.value == 42 && captured.gpu.usage.value == 1 && captured.memory != nil, "All samples must finish while delivery is suspended")
    // Drain the group notification enqueued by the final sample's state transition.
    _ = coordinator.snapshot
    invalidate(coordinator)
    try expect(coordinator.snapshot.cpu.usage.value == nil, "Lifecycle invalidation must clear the current snapshot")
    suspended = false
    callbackQueue.resume()
    try expect(completed.wait(timeout: .now() + 2) == .success, "Invalidation must not drop a queued cycle completion")
    try expect(cleared.wait(timeout: .now() + 2) == .success, "The invalidated snapshot must still publish")
    guard let completion = result.read() else { throw TestFailure(description: "Missing queued completion") }
    return (updates.read(), completion)
}

func testWakeDiscardsQueuedUpdates() throws {
    let delivered = try queuedDeliveries { $0.wake() }
    try expect(delivered.updates.count == 1 && delivered.updates.allSatisfy { $0.cpu.usage.value == nil && $0.gpu.usage.value == nil && $0.memory == nil }, "Pre-wake queued updates must be skipped, not delivered before the cleared snapshot")
}

func testWakeRefreshesQueuedCompletion() throws {
    let delivered = try queuedDeliveries { $0.wake() }
    try expect(delivered.completion.cpu.usage.value == nil && delivered.completion.gpu.usage.value == nil && delivered.completion.memory == nil, "A pre-wake queued completion must deliver the current snapshot, not captured CPU 42")
}

func testPauseInvalidatesQueuedDeliveries() throws {
    let delivered = try queuedDeliveries { $0.pause() }
    try expect(delivered.updates.count == 1 && delivered.updates.allSatisfy { $0.cpu.usage.value == nil && $0.gpu.usage.value == nil && $0.memory == nil }, "Pause must skip all queued pre-pause updates")
    try expect(delivered.completion.cpu.usage.value == nil && delivered.completion.gpu.usage.value == nil && delivered.completion.memory == nil, "Pause must refresh, not drop, queued cycle completions")
}

func testCallbacksSerializeOnConcurrentTarget() throws {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let completed = DispatchSemaphore(value: 0)
    let first = LockedValue(true)
    let coordinator = MetricCoordinator(cpu: { processor(42) }, memory: { nil }, gpu: { processor(1) }, callbackQueue: .global(), onUpdate: { _ in
        if first.change({ value in defer { value = false }; return value }) {
            entered.signal()
            _ = release.wait(timeout: .now() + 3)
        }
    })
    coordinator.cycle { _ in completed.signal() }
    defer { release.signal() }
    try expect(entered.wait(timeout: .now() + 2) == .success, "The first update must begin")
    let overtookUpdate = completed.wait(timeout: .now() + 0.1) == .success
    release.signal()
    if !overtookUpdate { try expect(completed.wait(timeout: .now() + 2) == .success, "Completion must finish after the blocked update returns") }
    try expect(!overtookUpdate, "Cycle completion must not overtake an executing update on a concurrent callback target")
}

func testCallbacksCanReenterCoordinator() throws {
    let reference = LockedValue<MetricCoordinator?>(nil)
    let first = LockedValue(true)
    let updated = DispatchSemaphore(value: 0)
    let completed = DispatchSemaphore(value: 0)
    let coordinator = MetricCoordinator(cpu: { processor(42) }, memory: { nil }, gpu: { processor(1) }, callbackQueue: .global(), onUpdate: { _ in
        guard let coordinator = reference.read() else { return }
        _ = coordinator.snapshot
        if first.change({ value in defer { value = false }; return value }) {
            coordinator.wake()
            updated.signal()
        }
    })
    reference.change { $0 = coordinator }
    defer { reference.change { $0 = nil } }
    coordinator.cycle { _ in
        _ = coordinator.snapshot
        coordinator.wake()
        completed.signal()
    }
    try expect(updated.wait(timeout: .now() + 2) == .success, "onUpdate must be able to read state and wake without deadlocking")
    try expect(completed.wait(timeout: .now() + 2) == .success, "Completion must be able to read state and wake without deadlocking")
}

func testSnapshotsKeepCaptureFreshnessAndNotify() throws {
    let time = LockedValue(0.0)
    let dates = LockedValue(Date(timeIntervalSince1970: 200))
    let notified = DispatchSemaphore(value: 0)
    let coordinator = MetricCoordinator(cpu: { processor(10) }, memory: { nil }, gpu: { processor(1) }, clock: { time.read() }, date: { dates.read() }, callbackQueue: .global(), onUpdate: { _ in notified.signal() })
    let first = try cycle(coordinator)
    try expect(notified.wait(timeout: .now() + 2) == .success, "AppModel must receive snapshot updates")
    dates.change { $0 = Date(timeIntervalSince1970: 201) }; time.change { $0 = 1 }
    let skipped = try cycle(coordinator)
    try expect(skipped.cpu.usage.capturedAt == Date(timeIntervalSince1970: 123), "Coordinator must preserve source capture timestamps")
    try expect(skipped.timestamp == first.timestamp, "A skipped cycle must not falsely refresh snapshot freshness")
}

func testDiagnosticLogRotatesPrivatelyWithoutPayloads() throws {
    let temporary = ProcessInfo.processInfo.environment["TMPDIR"]!
    let directory = URL(fileURLWithPath: temporary, isDirectory: true).appendingPathComponent("pulsedeck-log-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = try DiagnosticLog(directory: directory, maxBytes: 220, clock: { 12.5 })
    for _ in 0..<20 { try log.record(source: .gpu, availability: .denied, osError: 13) }
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    try expect(files.count == 2, "Exactly two bounded files after rotation")
    for file in files {
        let data = try Data(contentsOf: file)
        try expect(data.count <= 220, "Every rotated file obeys the cap")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        try expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "Diagnostic files must be private")
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            try expect(Set(object?.keys.map { $0 } ?? []) == ["source", "availability", "osError", "monotonicTime"], "Log schema accepts only source/status metadata, never arbitrary messages")
        }
    }
    let permissions = try FileManager.default.attributesOfItem(atPath: directory.path)
    try expect((permissions[.posixPermissions] as? NSNumber)?.intValue == 0o700, "Diagnostic directory must be private")
}

func testCadenceUsesLaunchTimeRatherThanCompletionTime() throws {
    let time = LockedValue(0.0)
    let calls = LockedValue(0)
    let coordinator = MetricCoordinator(cpu: {
        calls.change { $0 += 1 }
        time.change { $0 += 0.05 } // Real sampling consumes a small part of the interval.
        return processor(1)
    }, memory: { nil }, gpu: { processor(2) }, clock: { time.read() }, callbackQueue: .global())
    _ = try cycle(coordinator)
    time.change { $0 = 2 }
    _ = try cycle(coordinator)
    try expect(calls.read() == 2, "Sampling duration must not make a two-second timer miss every second tick")
}

func testTimerHonorsTwoSecondCadenceDespiteSamplingDuration() throws {
    let captures = DispatchSemaphore(value: 0)
    let coordinator = MetricCoordinator(cpu: {
        // Bounded realistic acquisition work, not an unbounded runtime test.
        let until = ProcessInfo.processInfo.systemUptime + 0.02
        while ProcessInfo.processInfo.systemUptime < until { _ = 1 + 1 }
        captures.signal()
        return processor(1)
    }, memory: { nil }, gpu: { processor(1) }, callbackQueue: .global())
    coordinator.start()
    defer { coordinator.stop() }
    try expect(captures.wait(timeout: .now() + 1) == .success, "Immediate timer capture")
    try expect(captures.wait(timeout: .now() + 2.8) == .success, "Next capture must arrive at two seconds, not four")
}

func testTimerStartStopAndRestart() throws {
    let updates = DispatchSemaphore(value: 0)
    let calls = LockedValue(0)
    let coordinator = MetricCoordinator(cpu: { calls.change { $0 += 1 }; return processor(1) }, memory: { nil }, gpu: { processor(2) }, callbackQueue: .global(), onUpdate: { snapshot in
        if snapshot.cpu.usage.value == 1 { updates.signal() }
    })
    coordinator.start()
    try expect(updates.wait(timeout: .now() + 2) == .success, "Start must schedule an immediate off-main cycle")
    _ = try cycle(coordinator)
    coordinator.stop()
    _ = try cycle(coordinator)
    let before = calls.read()
    coordinator.start()
    defer { coordinator.stop() }
    _ = try cycle(coordinator)
    try expect(calls.read() == before + 1, "Start after stop must resume collection, not leave the coordinator paused")
}

func testWorkspaceWakeNotificationInvalidatesSnapshot() throws {
    let resets = LockedValue(0)
    let coordinator = MetricCoordinator(cpu: { processor(42) }, memory: { nil }, gpu: { processor(1) }, resetCPU: { resets.change { $0 += 1 } }, callbackQueue: .global())
    _ = try cycle(coordinator)
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
    try expect(coordinator.snapshot.cpu.usage.value == nil, "Actual NSWorkspace wake observer must invalidate metrics")
    _ = try cycle(coordinator)
    try expect(resets.read() == 1, "Workspace wake must reset acquisition baseline")
}

func testMachCPURejectsSingleCoreResetAndChangedTopology() throws {
    let count = LockedValue(0)
    let sampler = MachSampler(cpuTicks: {
        let n = count.change { $0 += 1; return $0 }
        switch n {
        case 1: return [CPUTicks(user: 100, system: 0, idle: 100, nice: 0), CPUTicks(user: 100, system: 0, idle: 100, nice: 0)]
        case 2: return [CPUTicks(user: 90, system: 0, idle: 110, nice: 0), CPUTicks(user: 150, system: 0, idle: 110, nice: 0)]
        default: return [CPUTicks(user: 300, system: 0, idle: 300, nice: 0)]
        }
    })
    _ = try sampler.sampleCPU()
    let reset = try sampler.sampleCPU()
    let topology = try sampler.sampleCPU()
    try expect(reset.usage.value == nil, "Other cores must not mask a single-core counter reset")
    try expect(topology.usage.value == nil, "Changed topology must establish a new baseline")
}

func testDiagnosticLogSerializesConcurrentWritesAndRejectsOversize() throws {
    let temporary = ProcessInfo.processInfo.environment["TMPDIR"]!
    let directory = URL(fileURLWithPath: temporary).appendingPathComponent("pulsedeck-log-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = try DiagnosticLog(directory: directory, maxBytes: 512, clock: { 10 })
    let failures = LockedValue(0)
    DispatchQueue.concurrentPerform(iterations: 100) { _ in
        do { try log.record(source: .cpu, availability: .available) }
        catch { failures.change { $0 += 1 } }
    }
    try expect(failures.read() == 0, "Concurrent logging must serialize complete records")
    for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
        let data = try Data(contentsOf: file)
        try expect(data.count <= 512, "Concurrent writes must respect file cap")
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            _ = try JSONSerialization.jsonObject(with: Data(line.utf8))
        }
    }
    let tinyDirectory = directory.appendingPathComponent("tiny")
    let tiny = try DiagnosticLog(directory: tinyDirectory, maxBytes: 8)
    var rejected = false
    do { try tiny.record(source: .cpu, availability: .denied) }
    catch { rejected = true }
    try expect(rejected, "Oversize records must fail without exceeding the cap")
}

func testPrivateSuccessCannotRetainOldBackoff() throws {
    let time = LockedValue(0.0)
    let calls = LockedValue(0)
    let coordinator = MetricCoordinator(cpu: { processor(1) }, memory: { nil }, gpu: {
        let n = calls.change { $0 += 1; return $0 }
        if n == 4 { return processor(10) }
        throw CollectionFailure.denied(8)
    }, clock: { time.read() }, callbackQueue: .global())
    for t in [0.0, 2, 4] { time.change { $0 = t }; _ = try cycle(coordinator) }
    coordinator.setRefreshInterval(1)
    time.change { $0 = 5 }; _ = try cycle(coordinator)
    try expect(calls.read() == 3, "Refresh changes must not bypass private backoff")
    time.change { $0 = 34 }; _ = try cycle(coordinator)
    time.change { $0 = 35 }; _ = try cycle(coordinator)
    try expect(calls.read() == 5, "Success restores the configured private interval")
}

func testMemoryFailureClearsPreviouslyValidReading() throws {
    let time = LockedValue(0.0)
    let count = LockedValue(0)
    let coordinator = MetricCoordinator(cpu: { processor(1) }, memory: {
        let n = count.change { $0 += 1; return $0 }
        if n == 1 { return MemoryMetrics(usedBytes: 40, totalBytes: 100) }
        throw CollectionFailure.denied(8)
    }, gpu: { throw CollectionFailure.unsupported }, clock: { time.read() }, callbackQueue: .global())
    let first = try cycle(coordinator)
    try expect(first.memory?.usedBytes == 40, "Valid memory is published")
    try expect(first.gpu.usage.availability == .unsupported, "Only explicit absence is unsupported")
    time.change { $0 = 2 }
    let failed = try cycle(coordinator)
    try expect(failed.memory == nil, "Failed capture must not retain an old known memory value")
    try expect(failed.cpu.usage.value == 1, "Memory denial must not interfere with CPU")
}

func testDiagnosticLogReopensWithSmallerCapAndRejectsSymlinks() throws {
    let temporary = ProcessInfo.processInfo.environment["TMPDIR"]!
    let directory = URL(fileURLWithPath: temporary).appendingPathComponent("pulsedeck-log-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = try DiagnosticLog(directory: directory, maxBytes: 1024)
    for _ in 0..<4 { try log.record(source: .memory, availability: .available) }
    _ = try DiagnosticLog(directory: directory, maxBytes: 128)
    for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
        let data = try Data(contentsOf: file)
        try expect(data.count <= 128, "Reopening must bound old logs too")
    }
    let current = directory.appendingPathComponent("collector.log")
    let target = directory.appendingPathComponent("outside.log")
    try Data("unchanged".utf8).write(to: target)
    try FileManager.default.removeItem(at: current)
    try FileManager.default.createSymbolicLink(at: current, withDestinationURL: target)
    var rejected = false
    do { _ = try DiagnosticLog(directory: directory) }
    catch { rejected = true }
    try expect(rejected, "Logger must not follow a log-file symlink")
    let contents = try String(contentsOf: target)
    try expect(contents == "unchanged", "Symlink target must not be modified")
}

func testDiagnosticLogCapCannotExceedOneMiB() throws {
    let temporary = ProcessInfo.processInfo.environment["TMPDIR"]!
    let directory = URL(fileURLWithPath: temporary).appendingPathComponent("pulsedeck-log-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let file = directory.appendingPathComponent("collector.log")
    try Data(repeating: 0x20, count: 1_048_577).write(to: file)
    _ = try DiagnosticLog(directory: directory, maxBytes: 2_097_152)
    let data = try Data(contentsOf: file)
    try expect(data.count <= 1_048_576, "Injected cap may reduce, never increase, the one-MiB privacy bound")
}

func testBoundedLiveMachProbe() throws {
    let sampler = MachSampler()
    do {
        let first = try sampler.sampleCPU()
        try expect(first.usage.value == nil, "Live CPU first capture is unknown")
        let interval = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.1) { interval.signal() }
        try expect(interval.wait(timeout: .now() + 1) == .success, "Bounded live CPU measurement interval")
        let next = try sampler.sampleCPU()
        if let value = next.usage.value { try expect((0...100).contains(value), "Live CPU usage must be normalized") }
        print("OBSERVED Mach CPU first=unknown next=\(next.usage.value.map { String($0) } ?? "unknown (no tick delta)") source=\(next.usage.source)")
    } catch let failure as CollectionFailure {
        print("OBSERVED Mach CPU status=\(failure.availability.rawValue) code=\(String(describing: failure.osError))")
    }
    do {
        let memory = try sampler.sampleMemory()
        if let memory {
            try expect(memory.totalBytes == ProcessInfo.processInfo.physicalMemory && memory.usedBytes <= memory.totalBytes, "Live VM must respect actual physical memory")
            print("OBSERVED Mach VM used=\(memory.usedBytes) total=\(memory.totalBytes) pressure=\(memory.pressure.rawValue)")
        } else { print("OBSERVED Mach VM unknown") }
    } catch let failure as CollectionFailure {
        print("OBSERVED Mach VM status=\(failure.availability.rawValue) code=\(String(describing: failure.osError))")
    }
}
