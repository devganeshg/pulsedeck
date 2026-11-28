import Foundation
import PulseDeckCore

func testPercentBelow60IsNormal() throws {
    try expect(UtilizationLevel(percent: 59.9) == .normal, "59.9% should be normal")
}

func testPercentAt60IsWarning() throws {
    try expect(UtilizationLevel(percent: 60) == .warning, "60% should be warning")
}

func testPercentAt85IsCritical() throws {
    try expect(UtilizationLevel(percent: 85) == .critical, "85% should be critical")
}

func testCPUPercentUsesAllCoreDeltas() throws {
    let previous = CPUTicks(user: 10, system: 10, idle: 80, nice: 0)
    let current = CPUTicks(user: 30, system: 20, idle: 150, nice: 0)
    try expect(cpuPercent(previous: previous, current: current) == 30, "Busy delta 30 / total delta 100 should be 30%")
    let nice = CPUTicks(user: 10, system: 10, idle: 80, nice: 100)
    try expect(cpuPercent(previous: previous, current: nice) == 100, "Nice ticks are busy ticks")
}

func testCPUPercentRejectsResetAndZeroDelta() throws {
    let previous = CPUTicks(user: 10, system: 10, idle: 80, nice: 1)
    try expect(cpuPercent(previous: previous, current: previous) == nil, "No elapsed ticks is unavailable")
    let resets = [
        CPUTicks(user: 9, system: 20, idle: 100, nice: 2),
        CPUTicks(user: 20, system: 9, idle: 100, nice: 2),
        CPUTicks(user: 20, system: 20, idle: 79, nice: 2),
        CPUTicks(user: 20, system: 20, idle: 100, nice: 0)
    ]
    for current in resets {
        try expect(cpuPercent(previous: previous, current: current) == nil, "Any counter reset invalidates the interval")
    }
}

func testCPUPercentChecksDeltaOverflow() throws {
    let zero = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
    let overflow = CPUTicks(user: .max, system: 1, idle: 0, nice: 0)
    try expect(cpuPercent(previous: zero, current: overflow) == nil, "Summing deltas must not wrap")
    let large = CPUTicks(user: .max, system: .max, idle: .max, nice: .max)
    let previous = CPUTicks(user: .max - 1, system: .max - 1, idle: .max - 1, nice: .max - 1)
    try expect(cpuPercent(previous: previous, current: large) == 75, "Only deltas, not absolute totals, need to fit")
}

func testFrequencyWeightsOnlyActiveResidency() throws {
    let states = [
        FrequencyState(mhz: 1_000, ticks: 10, isIdle: false),
        FrequencyState(mhz: 3_000, ticks: 30, isIdle: false),
        FrequencyState(mhz: 0, ticks: 10_000, isIdle: true)
    ]
    try expect(activeFrequencyMHz(states) == 2_500, "Idle residency must not dilute active frequency")
}

func testFrequencyRejectsMissingResidency() throws {
    try expect(activeFrequencyMHz([]) == nil, "No verified states is unavailable")
    try expect(activeFrequencyMHz([FrequencyState(mhz: 2_000, ticks: 0, isIdle: false)]) == nil, "Zero active ticks is unavailable")
    try expect(activeFrequencyMHz([FrequencyState(mhz: 0, ticks: 100, isIdle: true)]) == nil, "Idle-only data is unavailable")
}

func testFrequencyRejectsInvalidMHz() throws {
    for invalid in [-1.0, Double.nan, Double.infinity, -Double.infinity] {
        let states = [FrequencyState(mhz: invalid, ticks: 1, isIdle: false)]
        try expect(activeFrequencyMHz(states) == nil, "Invalid MHz must not be reported")
    }
    let invalidIdle = [
        FrequencyState(mhz: 2_000, ticks: 1, isIdle: false),
        FrequencyState(mhz: .nan, ticks: 1, isIdle: true)
    ]
    try expect(activeFrequencyMHz(invalidIdle) == nil, "Invalid state metadata invalidates the sample")
}

func testFrequencyAvoidsIntermediateOverflow() throws {
    let states = [
        FrequencyState(mhz: 2_000, ticks: .max, isIdle: false),
        FrequencyState(mhz: 4_000, ticks: .max, isIdle: false)
    ]
    try expect(activeFrequencyMHz(states) == 3_000, "Large residency counters must not overflow")
    let largeMHz = [FrequencyState(mhz: .greatestFiniteMagnitude, ticks: .max, isIdle: false)]
    try expect(activeFrequencyMHz(largeMHz) == .greatestFiniteMagnitude, "Avoid multiplying raw MHz by ticks")
}

func testMemorySubtractsReclaimablePages() throws {
    let counters = VMCounters(active: 10, inactive: 20, wired: 30, compressed: 40, purgeable: 5, external: 15)
    try expect(usedMemoryBytes(counters: counters, pageSize: 4_096, physicalMemory: 1_000_000) == 327_680, "(100 - 20) pages should be used")
}

func testMemoryClampsToPhysicalBounds() throws {
    let negative = VMCounters(active: 1, inactive: 0, wired: 0, compressed: 0, purgeable: 2, external: 0)
    try expect(usedMemoryBytes(counters: negative, pageSize: 4_096, physicalMemory: 100) == 0, "Negative used pages clamp to zero")
    let positive = VMCounters(active: 100, inactive: 0, wired: 0, compressed: 0, purgeable: 0, external: 0)
    try expect(usedMemoryBytes(counters: positive, pageSize: 4_096, physicalMemory: 100) == 100, "Used bytes clamp to physical RAM")
    try expect(usedMemoryBytes(counters: positive, pageSize: 4_096, physicalMemory: 0) == 0, "Zero physical RAM is a zero bound")
}

func testMemoryArithmeticDoesNotWrap() throws {
    let overflow = VMCounters(active: .max, inactive: 1, wired: 0, compressed: 0, purgeable: 0, external: 0)
    try expect(usedMemoryBytes(counters: overflow, pageSize: 1, physicalMemory: .max) == nil, "Unrepresentable page sums are unavailable")
    let subtractOverflow = VMCounters(active: 1, inactive: 0, wired: 0, compressed: 0, purgeable: .max, external: 1)
    try expect(usedMemoryBytes(counters: subtractOverflow, pageSize: 1, physicalMemory: 100) == 0, "Reclaimable overflow still means zero used pages")
    let productOverflow = VMCounters(active: .max, inactive: 0, wired: 0, compressed: 0, purgeable: 0, external: 0)
    try expect(usedMemoryBytes(counters: productOverflow, pageSize: 4_096, physicalMemory: 100) == 100, "Oversized products saturate at physical memory")
    try expect(usedMemoryBytes(counters: productOverflow, pageSize: 0, physicalMemory: 100) == nil, "A missing page size is unavailable")
}

func testMetricReadingPreservesProvenance() throws {
    let date = Date(timeIntervalSince1970: 100)
    let reading = MetricReading(value: 42, capturedAt: date, source: "fixture", sensorLabel: "CPU die", availability: .available)
    try expect(reading.value == 42 && reading.capturedAt == date, "A reading preserves its value and capture time")
    try expect(reading.source == "fixture" && reading.sensorLabel == "CPU die", "A reading preserves source and sensor label")
    try expect(reading.availability == .available, "A valid reading is available")
}

func testMetricReadingRepresentsUnavailableHonestly() throws {
    for reason: MetricAvailability in [.unavailable, .unsupported, .denied, .stale] {
        let reading = MetricReading(value: 99, capturedAt: Date(), source: "fixture", availability: reason)
        try expect(reading.value == nil && reading.availability == reason, "Unavailable readings must not expose a fabricated number")
    }
    for value in [Double.nan, Double.infinity, -Double.infinity] {
        let reading = MetricReading(value: value, capturedAt: Date(), source: "fixture")
        try expect(reading.value == nil && reading.availability == .unavailable, "Nonfinite readings must be unavailable")
    }
    let missing = MetricReading(value: nil, capturedAt: Date(), source: "fixture")
    try expect(missing.availability == .unavailable, "A missing value cannot claim availability")
}

func testMemoryMetricsUseDecimalGBAndUnknownPressure() throws {
    let memory = MemoryMetrics(usedBytes: 3_000_000_000, totalBytes: 8_000_000_000)
    try expect(memory.percent == 37.5 && memory.decimalGB == 3, "Memory uses decimal GB and physical percentage")
    try expect(memory.totalDecimalGB == 8 && memory.pressure == .unknown, "No invented pressure baseline")
    let empty = MemoryMetrics(usedBytes: 10, totalBytes: 0)
    try expect(empty.usedBytes == 0 && empty.percent == nil, "An unknown total has no percentage")
    let bounded = MemoryMetrics(usedBytes: 200, totalBytes: 100, pressure: .warning)
    try expect(bounded.usedBytes == 100 && bounded.percent == 100 && bounded.pressure == .warning, "Memory stays bounded and preserves measured pressure")
    for pressure: MemoryPressure in [.unknown, .normal, .warning, .critical] {
        try expect(MemoryMetrics(usedBytes: 0, totalBytes: 1, pressure: pressure).pressure == pressure, "Preserve each pressure state")
    }
}

func testSnapshotAllowsPartialAvailability() throws {
    let date = Date(timeIntervalSince1970: 100)
    let usage = MetricReading(value: 30, capturedAt: date, source: "ticks")
    let unsupported = MetricReading(value: nil, capturedAt: date, source: "fixture", availability: .unsupported)
    let cpu = ProcessorMetrics(usage: usage, frequencyMHz: unsupported, temperatureC: unsupported, performanceUsage: usage)
    let gpu = ProcessorMetrics(usage: unsupported, frequencyMHz: unsupported, temperatureC: unsupported)
    let snapshot = MetricSnapshot(cpu: cpu, gpu: gpu, memory: MemoryMetrics(usedBytes: 1, totalBytes: 2), timestamp: date)
    try expect(snapshot.cpu.usage.value == 30 && snapshot.gpu.usage.value == nil, "A missing GPU must not hide a valid CPU")
    try expect(snapshot.cpu.frequencyMHz.availability == .unsupported, "Missing sensors retain their reason")
    try expect(snapshot.cpu.performanceUsage?.value == 30 && snapshot.cpu.efficiencyUsage == nil, "Cluster readings are optional")
    try expect(snapshot.memory?.percent == 50 && snapshot.timestamp == date, "Snapshot preserves memory and timestamp")
    let missingMemory = MetricSnapshot(cpu: cpu, gpu: gpu, memory: nil, timestamp: date)
    try expect(missingMemory.memory == nil && missingMemory.cpu.usage.value == 30, "Unavailable memory is absent, not a fabricated zero-byte sample")
}
