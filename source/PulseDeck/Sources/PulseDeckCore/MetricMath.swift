public struct CPUTicks: Equatable, Sendable {
    public let user: UInt64
    public let system: UInt64
    public let idle: UInt64
    public let nice: UInt64

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

public func cpuPercent(previous: CPUTicks, current: CPUTicks) -> Double? {
    guard current.user >= previous.user,
          current.system >= previous.system,
          current.idle >= previous.idle,
          current.nice >= previous.nice else { return nil }

    guard let busy = checkedSum([
        current.user - previous.user,
        current.system - previous.system,
        current.nice - previous.nice
    ]), let total = checkedSum([busy, current.idle - previous.idle]),
          total > 0 else { return nil }
    return Double(busy) / Double(total) * 100
}

/// Residency counters must already describe one verified measurement interval.
public struct FrequencyState: Equatable, Sendable {
    public let mhz: Double
    public let ticks: UInt64
    public let isIdle: Bool

    public init(mhz: Double, ticks: UInt64, isIdle: Bool) {
        self.mhz = mhz
        self.ticks = ticks
        self.isIdle = isIdle
    }
}

/// Only states explicitly identified as active contribute to the weighted mean.
public func activeFrequencyMHz(_ states: [FrequencyState]) -> Double? {
    guard states.allSatisfy({ $0.mhz.isFinite && $0.mhz >= 0 }) else { return nil }
    var mean = 0.0
    var totalTicks = 0.0
    for state in states where !state.isIdle && state.ticks > 0 {
        let ticks = Double(state.ticks)
        totalTicks += ticks
        // An incremental mean avoids MHz * ticks and UInt64 residency-sum overflow.
        mean += (state.mhz - mean) * (ticks / totalTicks)
    }
    return totalTicks > 0 && mean.isFinite ? mean : nil
}

public struct VMCounters: Equatable, Sendable {
    public let active: UInt64
    public let inactive: UInt64
    public let wired: UInt64
    public let compressed: UInt64
    public let purgeable: UInt64
    public let external: UInt64

    public init(active: UInt64, inactive: UInt64, wired: UInt64, compressed: UInt64, purgeable: UInt64, external: UInt64) {
        self.active = active
        self.inactive = inactive
        self.wired = wired
        self.compressed = compressed
        self.purgeable = purgeable
        self.external = external
    }
}

public func usedMemoryBytes(counters: VMCounters, pageSize: UInt64, physicalMemory: UInt64) -> UInt64? {
    guard pageSize > 0,
          let resident = checkedSum([counters.active, counters.inactive, counters.wired, counters.compressed]) else {
        return nil
    }
    guard let reclaimable = checkedSum([counters.purgeable, counters.external]),
          resident > reclaimable else { return 0 }
    let (bytes, overflow) = (resident - reclaimable).multipliedReportingOverflow(by: pageSize)
    return overflow ? physicalMemory : min(bytes, physicalMemory)
}

private func checkedSum(_ values: [UInt64]) -> UInt64? {
    var total: UInt64 = 0
    for value in values {
        let (sum, overflow) = total.addingReportingOverflow(value)
        guard !overflow else { return nil }
        total = sum
    }
    return total
}
