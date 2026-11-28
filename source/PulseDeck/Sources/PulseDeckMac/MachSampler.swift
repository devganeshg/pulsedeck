import Foundation
import Darwin
import PulseDeckCore

/// Preserve an observed permission denial; it does not mean absent hardware.
public enum CollectionFailure: Error {
    case denied(Int32)
    case unsupported
    case unavailable(Int32)

    public var availability: MetricAvailability {
        switch self {
        case .denied: return .denied
        case .unsupported: return .unsupported
        case .unavailable: return .unavailable
        }
    }

    public var osError: Int32? {
        switch self {
        case .denied(let code), .unavailable(let code): return code
        case .unsupported: return nil
        }
    }
}

public final class MachSampler {
    public struct VMReading {
        public let counters: VMCounters
        public let pageSize: UInt64
        public let physicalMemory: UInt64

        public init(counters: VMCounters, pageSize: UInt64, physicalMemory: UInt64) {
            self.counters = counters
            self.pageSize = pageSize
            self.physicalMemory = physicalMemory
        }
    }

    private let cpuTicks: () throws -> [CPUTicks]
    private let vm: () throws -> VMReading
    private let pressure: () -> MemoryPressure
    private let date: () -> Date
    private let cpuLock = NSLock()
    private var previous: [CPUTicks]?

    /// The same acquisition closures are used by live and injected collectors.
    /// CPU state is locked separately so VM acquisition can run independently.
    public init(cpuTicks: (() throws -> [CPUTicks])? = nil,
                vm: (() throws -> VMReading)? = nil,
                pressure: @escaping () -> MemoryPressure = { .unknown },
                date: @escaping () -> Date = Date.init) {
        self.cpuTicks = cpuTicks ?? Self.readCPUTicks
        self.vm = vm ?? Self.readVM
        self.pressure = pressure
        self.date = date
    }

    public func resetBaseline() {
        cpuLock.lock()
        defer { cpuLock.unlock() }
        previous = nil
    }

    public func sampleCPU() throws -> ProcessorMetrics {
        cpuLock.lock()
        defer { cpuLock.unlock() }
        let current: [CPUTicks]
        do { current = try cpuTicks() }
        catch { previous = nil; throw error }
        let old = previous
        previous = current.isEmpty ? nil : current
        var percent: Double?
        if let old, old.count == current.count, !current.isEmpty,
           zip(old, current).allSatisfy({ before, after in
               after.user >= before.user && after.system >= before.system &&
               after.idle >= before.idle && after.nice >= before.nice
           }), let before = Self.sum(old), let after = Self.sum(current) {
            percent = cpuPercent(previous: before, current: after)
        }
        let capturedAt = date()
        return ProcessorMetrics(
            usage: MetricReading(value: percent, capturedAt: capturedAt, source: "Mach.host_processor_info"),
            frequencyMHz: MetricReading(value: nil, capturedAt: capturedAt, source: "not-collected"),
            temperatureC: MetricReading(value: nil, capturedAt: capturedAt, source: "not-collected")
        )
    }

    public func sampleMemory() throws -> MemoryMetrics? {
        let raw = try vm()
        guard raw.physicalMemory > 0,
              let used = usedMemoryBytes(counters: raw.counters, pageSize: raw.pageSize, physicalMemory: raw.physicalMemory) else { return nil }
        return MemoryMetrics(usedBytes: used, totalBytes: raw.physicalMemory, pressure: pressure())
    }

    private static func sum(_ cores: [CPUTicks]) -> CPUTicks? {
        var values: [UInt64] = [0, 0, 0, 0]
        for core in cores {
            for (index, value) in [core.user, core.system, core.idle, core.nice].enumerated() {
                let (sum, overflow) = values[index].addingReportingOverflow(value)
                guard !overflow else { return nil }
                values[index] = sum
            }
        }
        return CPUTicks(user: values[0], system: values[1], idle: values[2], nice: values[3])
    }

    private static func check(_ code: kern_return_t) throws {
        guard code != KERN_SUCCESS else { return }
        if code == KERN_NO_ACCESS || code == KERN_PROTECTION_FAILURE {
            throw CollectionFailure.denied(code)
        }
        throw CollectionFailure.unavailable(code)
    }

    private static func readCPUTicks() throws -> [CPUTicks] {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var processors: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        let code = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &processors, &info, &count)
        // count is the number of integer_t elements, not the number of CPUs.
        defer {
            if let info {
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                              vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride))
            }
        }
        try check(code)
        let stride = Int(CPU_STATE_MAX)
        guard processors > 0, let info, Int(count) >= Int(processors) * stride else {
            throw CollectionFailure.unavailable(KERN_FAILURE)
        }
        return (0..<Int(processors)).map { core in
            let start = core * stride
            // Mach counters are unsigned ticks stored in an integer_t array.
            func tick(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[start + Int(state)])) }
            return CPUTicks(user: tick(CPU_STATE_USER), system: tick(CPU_STATE_SYSTEM),
                            idle: tick(CPU_STATE_IDLE), nice: tick(CPU_STATE_NICE))
        }
    }

    private static func readVM() throws -> VMReading {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var pageSize: vm_size_t = 0
        try check(host_page_size(host, &pageSize))
        var statistics = vm_statistics64_data_t()
        let capacity = MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let code = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        try check(code)
        guard count >= capacity else { throw CollectionFailure.unavailable(KERN_FAILURE) }
        return VMReading(
            counters: VMCounters(active: UInt64(statistics.active_count), inactive: UInt64(statistics.inactive_count),
                                 wired: UInt64(statistics.wire_count), compressed: UInt64(statistics.compressor_page_count),
                                 purgeable: UInt64(statistics.purgeable_count), external: UInt64(statistics.external_page_count)),
            pageSize: UInt64(pageSize), physicalMemory: ProcessInfo.processInfo.physicalMemory
        )
    }
}
