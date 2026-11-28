import Foundation
import PulseDeckCore
import PulseDeckMac
import CPulseDeckSensors

func testClaudeProcessMonitorRecognizesOnlyClaudeExecutableName() throws {
    try expect(ClaudeProcessMonitor.isClaudeProcess(name: "claude"), "Claude executable is counted")
    for name in ["claude-code", "node", "PulseDeck", nil, ""] {
        try expect(!ClaudeProcessMonitor.isClaudeProcess(name: name), "unrelated process is not counted: \(name ?? "nil")")
    }
}

private func states(_ values: [(String, Int64)], table: [Double] = [], device: FMDevice = FM_DEVICE_GPU) -> (FMReading, FMReading) {
    let names = values.map { strdup($0.0)! }
    defer { names.forEach { free($0) } }
    let raw = zip(names, values).map { FMState(name: UnsafePointer($0.0), residency: $0.1.1) }
    var usage = FMReading(), frequency = FMReading()
    raw.withUnsafeBufferPointer { buffer in
        table.withUnsafeBufferPointer {
            fm_parse_states(buffer.baseAddress, buffer.count, device, $0.baseAddress, $0.count, &usage, &frequency)
        }
    }
    return (usage, frequency)
}

func testSensorResidenciesDoNotRequireNanosecondUnits() throws {
    let (usage, frequency) = states([("OFF", 72), ("600 MHz", 12), ("1200000000 Hz", 36)])
    try expect(usage.status == FM_AVAILABLE && abs(usage.value - 40) < 0.001, "active fraction uses all residency units")
    try expect(frequency.status == FM_AVAILABLE && frequency.value == 1050, "frequency weights active states only")
}

func testSensorUnknownFrequencyPreservesUsage() throws {
    for label in ["P1", "600", "600 kHz", "600MHz garbage", "NaN MHz", "-3 MHz"] {
        let (usage, frequency) = states([("OFF", 1), (label, 3)])
        try expect(usage.status == FM_AVAILABLE && usage.value == 75, "unmapped state still contributes usage")
        try expect(frequency.status != FM_AVAILABLE, "unknown/invalid frequency must not be invented: \(label)")
    }
}

func testSensorIdleAndInvalidResidencies() throws {
    let (usage, frequency) = states([("DOWN", 10), ("IDLE", 20), ("2000 MHz", 0)], device: FM_DEVICE_CPU_P)
    try expect(usage.status == FM_AVAILABLE && usage.value == 0, "idle is measured zero, not missing")
    try expect(frequency.status != FM_AVAILABLE, "no active residency means no measured frequency")
    try expect(states([("OFF", 0), ("P1", 0)]).0.status != FM_AVAILABLE, "zero total has no usage")
    try expect(states([("OFF", 1), ("P1", -1)]).0.status != FM_AVAILABLE, "negative delta is invalid")
}

func testSensorDVFSAssociationRequiresExactShape() throws {
    let values = [("DOWN", Int64(1)), ("IDLE", Int64(1)), ("arbitrary_A", Int64(2)), ("arbitrary_B", Int64(6))]
    let result = states(values, table: [1000, 2000], device: FM_DEVICE_CPU_P)
    try expect(result.0.status == FM_AVAILABLE && result.0.value == 80, "usage is independent of frequency association")
    try expect(result.1.status == FM_UNSUPPORTED, "matching table length is not evidence that arbitrary labels map to MHz")
    let explicit = states([("DOWN", 2), ("1000 MHz", 2), ("2000000000 Hz", 6)], table: [4000, 5000], device: FM_DEVICE_CPU_P)
    try expect(explicit.1.status == FM_AVAILABLE && explicit.1.value == 1750, "explicit units remain authoritative despite conflicting table data")
}

func testSensorChannelIdentitySupportsDiePrefixes() throws {
    for name in ["PCPU0", "DIE_0_PCPU3", "DIE1_PCPU0", "DIE_0_PCPU1_CPU0", "DIE_1_PCPU_CPU1", "PACC0_PCPU0"] {
        try expect(name.withCString { fm_channel_device($0) } == FM_DEVICE_CPU_P, "P core discovery: \(name)")
    }
    try expect("DIE_1_ECPU0".withCString { fm_channel_device($0) } == FM_DEVICE_CPU_E, "E core discovery")
    try expect("GPUPH".withCString { fm_channel_device($0) } == FM_DEVICE_GPU, "GPU discovery")
    for name in ["MCPU0", "randomPCPU0suffix", "TC0P", "PCPU", "PCPU0 junk"] {
        try expect(name.withCString { fm_channel_device($0) } == FM_DEVICE_UNKNOWN, "no guessing unknown channel: \(name)")
    }
}

private func temperature(_ type: String, _ bytes: [UInt8]) -> Double? {
    var value = 0.0
    let valid = type.withCString { name in
        bytes.withUnsafeBufferPointer { fm_decode_temperature(name, $0.baseAddress, $0.count, &value) }
    }
    return valid ? value : nil
}

func testSensorSMCDecodesSupportedFormats() throws {
    try expect(temperature("sp78", [0x2a, 0x80]) == 42.5, "signed BE 8.8")
    try expect(temperature("fp88", [0x2a, 0x80]) == 42.5, "unsigned BE 8.8")
    let bits = Float(42.5).bitPattern
    let bytes = (0..<4).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) }
    try expect(temperature("flt ", bytes) == 42.5, "LE IEEE float")
}

func testSensorSMCRejectsInvalidLengthsAndValues() throws {
    for count in [0, 1, 3, 5, 32, 33] {
        try expect(temperature("sp78", Array(repeating: 0, count: count)) == nil, "sp78 exact length")
        try expect(temperature("flt ", Array(repeating: 0, count: count)) == nil, "float exact length")
    }
    try expect(temperature("flt ", [0, 0, 0x80, 0x7f]) == nil, "infinity rejected")
    try expect(temperature("flt ", [0, 0, 0xc0, 0x7f]) == nil, "NaN rejected")
    try expect(temperature("sp78", [0xff, 0]) == nil, "negative C rejected")
    try expect(temperature("fp88", [151, 0]) == nil, "implausible C rejected")
    try expect(temperature("ui16", [42, 0]) == nil, "non-temperature format rejected")
}

func testSensorTemperatureIdentityIsNotAllTPrefixes() throws {
    try expect("Tp09".withCString { fm_temperature_device($0) } == FM_DEVICE_CPU_P, "known CPU-associated key")
    try expect("Te05".withCString { fm_temperature_device($0) } == FM_DEVICE_CPU_E, "known E CPU-associated key")
    try expect("TC0P".withCString { fm_temperature_device($0) } == FM_DEVICE_CPU_P, "CPU proximity key")
    try expect("Tg0f".withCString { fm_temperature_device($0) } == FM_DEVICE_GPU, "known GPU-associated key")
    for key in ["TB0T", "Ts0P", "Tz99", "TpZZ", "TgZZ", "TC0Z"] {
        try expect(key.withCString { fm_temperature_device($0) } == FM_DEVICE_UNKNOWN, "unknown key must not be attributed: \(key)")
    }
}

func testSensorDVFSUnitsAreChipGated() throws {
    func decode(_ raw: UInt32, _ chip: String, _ device: FMDevice) -> [Double] {
        let bytes = (0..<4).map { UInt8(truncatingIfNeeded: raw >> ($0 * 8)) } + [1, 0, 0, 0]
        var output = [Double](repeating: 0, count: 8)
        let count = chip.withCString { chip in bytes.withUnsafeBufferPointer { bytes in
            output.withUnsafeMutableBufferPointer { fm_decode_dvfs(bytes.baseAddress, bytes.count, chip, device, $0.baseAddress, $0.count) }
        } }
        return Array(output.prefix(count))
    }
    try expect(decode(2_000_000_000, "Apple M2", FM_DEVICE_CPU_P) == [2000], "M1-M3 CPU Hz")
    try expect(decode(2_000_000, "Apple M4 Pro", FM_DEVICE_CPU_E) == [2000], "M4 CPU kHz")
    try expect(decode(2_000_000, "Apple M5 Pro", FM_DEVICE_CPU_P) == [2000], "M5 CPU kHz")
    try expect(decode(1_000_000_000, "Apple M5 Pro", FM_DEVICE_GPU) == [1000], "M5 GPU remains Hz")
    try expect(decode(1_000_000_000, "Apple M4", FM_DEVICE_GPU) == [1000], "GPU remains Hz")
    try expect(decode(2_000_000, "unknown", FM_DEVICE_CPU_P).isEmpty, "unknown chip must not invent units")
    try expect(decode(2_000_000, "Apple M40", FM_DEVICE_CPU_P).isEmpty, "chip matching must be exact")
}

func testSensorCacheOnlyCPUAndFreshness() throws {
    var calls = 0
    var time = 0.0
    var acquiredOnMain = false
    let bridge = SensorBridge(acquire: {
        calls += 1
        acquiredOnMain = Thread.isMainThread
        var raw = FMSnapshot()
        raw.cpu_temperature = FMReading()
        raw.cpu_temperature.status = FM_AVAILABLE
        raw.cpu_temperature.value = 42
        return raw
    }, clock: { time }, maxCacheAge: 6)
    defer { bridge.close() }
    let reading = MetricReading(value: 31, capturedAt: Date(), source: "Mach.host_processor_info")
    let mach = ProcessorMetrics(usage: reading, frequencyMHz: reading, temperatureC: reading)
    try expect(bridge.sampleCPU(merging: mach).temperatureC.availability == .unavailable && calls == 0, "CPU cannot open or sample hardware even before first GPU sample")
    try expect(bridge.diagnosticFields()["cpuTemperatureC"] as? [String: Any] != nil && calls == 0, "diagnostic fields read cache only")
    _ = bridge.sampleGPU()
    let fresh = bridge.sampleCPU(merging: mach)
    try expect(fresh.temperatureC.value == 42 && fresh.usage == reading && calls == 1, "private worker supplies next CPU cadence from cache")
    try expect(!acquiredOnMain, "even a direct GPU request confines driver work off-main")
    time = 7
    let stale = bridge.sampleCPU(merging: mach)
    try expect(stale.temperatureC.availability == .stale && stale.temperatureC.value == nil, "expired supplements cannot masquerade as current values")
    try expect(stale.temperatureC.capturedAt == fresh.temperatureC.capturedAt && stale.usage == reading && calls == 1, "stale cache preserves capture timestamp and Mach; no implicit refresh")
    bridge.reset()
    try expect(bridge.sampleCPU(merging: mach).temperatureC.availability == .unavailable, "reset invalidates the cache immediately")
    bridge.close()
    _ = bridge.sampleGPU()
    try expect(calls == 1, "closed bridge cannot reopen hardware")
}

func testSensorResetInvalidatesWithoutWaitingForHardware() throws {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let sampled = DispatchSemaphore(value: 0)
    let resetReturned = DispatchSemaphore(value: 0)
    let resetEntered = DispatchSemaphore(value: 0)
    let releaseReset = DispatchSemaphore(value: 0)
    let resetFinished = DispatchSemaphore(value: 0)
    let bridge = SensorBridge(acquire: {
        entered.signal()
        _ = release.wait(timeout: .now() + 3)
        var raw = FMSnapshot()
        raw.cpu_temperature.status = FM_AVAILABLE
        raw.cpu_temperature.value = 99
        return raw
    }, resetHardware: {
        resetEntered.signal()
        _ = releaseReset.wait(timeout: .now() + 3)
        resetFinished.signal()
    })
    let value = MetricReading(value: 12, capturedAt: Date(), source: "Mach.host_processor_info")
    let mach = ProcessorMetrics(usage: value, frequencyMHz: value, temperatureC: value)
    DispatchQueue.global().async { _ = bridge.sampleGPU(); sampled.signal() }
    defer { release.signal(); releaseReset.signal(); bridge.close() }
    try expect(entered.wait(timeout: .now() + 1) == .success, "acquisition entered")
    DispatchQueue.global().async { bridge.reset(); resetReturned.signal() }
    try expect(resetReturned.wait(timeout: .now() + 0.3) == .success, "reset only takes the short cache lock")
    try expect(resetEntered.wait(timeout: .now() + 0.05) == .timedOut, "driver reset cannot race acquisition")
    release.signal()
    try expect(sampled.wait(timeout: .now() + 1) == .success, "acquisition returns")
    try expect(resetEntered.wait(timeout: .now() + 1) == .success, "driver reset follows acquisition on worker")
    try expect(bridge.sampleCPU(merging: mach).temperatureC.value == nil, "generation prevents stale refill even while reset is blocked")
    releaseReset.signal()
    try expect(resetFinished.wait(timeout: .now() + 1) == .success, "driver reset completes")
}

func testSensorQueuedPreResetAcquisitionIsDiscarded() throws {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let done = DispatchGroup()
    let lock = NSLock()
    var calls = 0
    let bridge = SensorBridge(acquire: {
        lock.lock(); calls += 1; lock.unlock()
        entered.signal()
        _ = release.wait(timeout: .now() + 3)
        return FMSnapshot()
    })
    defer { release.signal(); release.signal(); bridge.close() }
    done.enter()
    DispatchQueue.global().async { _ = bridge.sampleGPU(); done.leave() }
    try expect(entered.wait(timeout: .now() + 1) == .success, "first hardware call entered")
    let queued = DispatchSemaphore(value: 0)
    done.enter()
    DispatchQueue.global().async { queued.signal(); _ = bridge.sampleGPU(); done.leave() }
    try expect(queued.wait(timeout: .now() + 1) == .success, "second caller started")
    // The second caller must have time to queue behind the blocked hardware call.
    let queueDeadline = DispatchSemaphore(value: 0)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { queueDeadline.signal() }
    _ = queueDeadline.wait(timeout: .now() + 1)
    bridge.reset()
    release.signal(); release.signal()
    try expect(done.wait(timeout: .now() + 2) == .success, "queued callers finish")
    lock.lock(); let count = calls; lock.unlock()
    try expect(count == 1, "a request queued before reset cannot sample or publish against the old driver baseline")
}

func testSensorSupplementPreservesMachAndTemperatureIdentity() throws {
    let now = Date()
    let cpu = MetricReading(value: 31, capturedAt: now, source: "Mach.host_processor_info")
    let missing = MetricReading(value: nil, capturedAt: now, source: "test")
    let mach = ProcessorMetrics(usage: cpu, frequencyMHz: missing, temperatureC: missing)
    let bridge = SensorBridge()
    defer { bridge.close() }
    let gpu = bridge.sampleGPU()
    let merged = bridge.sampleCPU(merging: mach)
    try expect(merged.usage == cpu, "CPU utilization stays Mach regardless of private sensor failures")
    try expect(merged.performanceFrequencyMHz != nil && merged.efficiencyFrequencyMHz != nil, "P and E frequencies retain separate status-tagged fields")
    try expect(gpu.temperatureC.source.contains("SMC"), "GPU temp provenance remains SMC even if absent")
    try expect(merged.temperatureC.source.contains("SMC"), "CPU temp provenance remains SMC even if absent")
    bridge.reset()
    bridge.close()
    bridge.close()
    try expect(bridge.sampleGPU().usage.value == nil, "closed handle cannot emit cached data")
}

func testSensorDiagnosticsAreBoundedAndJSONSafe() throws {
    let start = ProcessInfo.processInfo.systemUptime
    let data = SensorDiagnostics.run(timeout: 5, sampleInterval: 0.3)
    let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    try expect(ProcessInfo.processInfo.systemUptime - start < 6, "diagnostic wall time bounded")
    try expect(json["os"] is String && json["chipAvailability"] is String, "OS/chip status explicit")
    let samples = json["samples"] as? [[String: Any]] ?? []
    try expect(samples.count == 2, "exactly two samples when calls complete")
    let sensors = samples.last?["sensors"] as? [String: [String: Any]] ?? [:]
    try expect(sensors.count == 8, "all private fields reported independently")
    try expect(sensors["gpuUsage"]?["source"] as? String == "IOReport.GPU.residency", "IOReport provenance")
    let statuses = Set(["available", "denied", "unsupported", "unavailable"])
    for reading in sensors.values {
        try expect(statuses.contains(reading["availability"] as? String ?? ""), "status-tagged diagnostic field")
        if reading["availability"] as? String != "available" { try expect(reading["value"] is NSNull, "no fake value") }
    }
    let timeoutData = SensorDiagnostics.run(timeout: 0, sampleInterval: 1)
    let timeoutJSON = try JSONSerialization.jsonObject(with: timeoutData) as! [String: Any]
    try expect(timeoutJSON["timedOut"] as? Bool == true, "zero deadline returns immediately with explicit timeout")
}

func testSensorIOReturnDistinguishesDenial() throws {
    try expect(fm_status_for_ioreturn(Int32(bitPattern: 0xe00002c1)) == FM_DENIED, "not privileged")
    try expect(fm_status_for_ioreturn(Int32(bitPattern: 0xe00002e2)) == FM_DENIED, "not permitted")
    try expect(fm_status_for_ioreturn(Int32(bitPattern: 0xe00002c7)) == FM_UNSUPPORTED, "unsupported")
    try expect(fm_status_for_ioreturn(Int32(bitPattern: 0xe00002bc)) == FM_UNAVAILABLE, "generic error is not absent hardware")
}
