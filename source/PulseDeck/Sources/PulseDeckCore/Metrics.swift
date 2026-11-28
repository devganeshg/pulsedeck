import Foundation

public enum MetricAvailability: String, Codable, Equatable, Sendable {
    case available
    case unavailable
    case unsupported
    case denied
    case stale
}

public struct MetricReading: Equatable, Sendable {
    public let value: Double?
    public let capturedAt: Date
    public let source: String
    public let sensorLabel: String?
    public let availability: MetricAvailability

    public init(value: Double?, capturedAt: Date, source: String, sensorLabel: String? = nil, availability: MetricAvailability = .available) {
        let valid = value?.isFinite == true
        self.availability = availability == .available && !valid ? .unavailable : availability
        self.value = self.availability == .available ? value : nil
        self.capturedAt = capturedAt
        self.source = source
        self.sensorLabel = sensorLabel
    }
}

public struct ProcessorMetrics: Equatable, Sendable {
    public let usage: MetricReading
    public let frequencyMHz: MetricReading
    public let temperatureC: MetricReading
    public let performanceUsage: MetricReading?
    public let efficiencyUsage: MetricReading?
    public let performanceFrequencyMHz: MetricReading?
    public let efficiencyFrequencyMHz: MetricReading?

    public init(usage: MetricReading, frequencyMHz: MetricReading, temperatureC: MetricReading, performanceUsage: MetricReading? = nil, efficiencyUsage: MetricReading? = nil, performanceFrequencyMHz: MetricReading? = nil, efficiencyFrequencyMHz: MetricReading? = nil) {
        self.usage = usage
        self.frequencyMHz = frequencyMHz
        self.temperatureC = temperatureC
        self.performanceUsage = performanceUsage
        self.efficiencyUsage = efficiencyUsage
        self.performanceFrequencyMHz = performanceFrequencyMHz
        self.efficiencyFrequencyMHz = efficiencyFrequencyMHz
    }
}

public enum MemoryPressure: String, Codable, Equatable, Sendable {
    case unknown
    case normal
    case warning
    case critical
}

public struct MemoryMetrics: Equatable, Sendable {
    public let usedBytes: UInt64
    public let totalBytes: UInt64
    public let pressure: MemoryPressure

    public init(usedBytes: UInt64, totalBytes: UInt64, pressure: MemoryPressure = .unknown) {
        self.usedBytes = min(usedBytes, totalBytes)
        self.totalBytes = totalBytes
        self.pressure = pressure
    }

    public var percent: Double? {
        totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) * 100 : nil
    }

    public var decimalGB: Double { Double(usedBytes) / 1_000_000_000 }
    public var totalDecimalGB: Double { Double(totalBytes) / 1_000_000_000 }
}

public struct MetricSnapshot: Equatable, Sendable {
    public let cpu: ProcessorMetrics
    public let gpu: ProcessorMetrics
    public let memory: MemoryMetrics?
    public let timestamp: Date

    public init(cpu: ProcessorMetrics, gpu: ProcessorMetrics, memory: MemoryMetrics?, timestamp: Date) {
        self.cpu = cpu
        self.gpu = gpu
        self.memory = memory
        self.timestamp = timestamp
    }
}

public enum UtilizationLevel: Equatable {
    case normal
    case warning
    case critical

    public init(percent: Double) {
        if percent >= 85 {
            self = .critical
        } else if percent >= 60 {
            self = .warning
        } else {
            self = .normal
        }
    }
}
