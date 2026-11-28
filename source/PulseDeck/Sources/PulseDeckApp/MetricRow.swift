import SwiftUI
import PulseDeckCore

struct MetricRow: View {
    let title: String
    let metrics: ProcessorMetrics
    var isCPU = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Text(title).fontWeight(.semibold)
                Spacer(minLength: 0)
                reading(metrics.usage, format: "%.0f%%", name: "\(title) usage")
                Text("·").foregroundStyle(.secondary)
                let frequency = isCPU ? (metrics.performanceFrequencyMHz ?? metrics.frequencyMHz) : metrics.frequencyMHz
                reading(frequency, format: "%.2f GHz", divisor: 1000,
                        prefix: isCPU && frequency.value != nil ? "P " : "", name: "\(title) active frequency estimate")
                Text("·").foregroundStyle(.secondary)
                reading(metrics.temperatureC, format: "%.0f°C", name: "\(title) associated, uncalibrated sensor temperature")
            }
            MetricBar(percent: metrics.usage.value, tint: usageColor(metrics.usage.value))
            if isCPU, metrics.performanceUsage?.value != nil || metrics.efficiencyUsage?.value != nil {
                HStack(spacing: 4) {
                    Text("P cores")
                    optionalReading(metrics.performanceUsage, name: "P core usage")
                    Text("· E cores")
                    optionalReading(metrics.efficiencyUsage, name: "E core usage")
                }
                .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
        .monospacedDigit()
    }

    private func reading(_ value: MetricReading, format: String, divisor: Double = 1,
                         prefix: String = "", name: String) -> some View {
        let text = value.value.map { prefix + String(format: format, $0 / divisor) } ?? "—"
        return Text(text).help(metricHelp(value)).accessibilityLabel("\(name): \(text). \(metricHelp(value))")
    }

    private func optionalReading(_ value: MetricReading?, name: String) -> some View {
        let text = value?.value.map { String(format: "%.0f%%", $0) } ?? "—"
        return Text(text).help(value.map(metricHelp) ?? "Unavailable: no identified core channel")
            .accessibilityLabel("\(name): \(text)")
    }
}

struct MemoryRow: View {
    let memory: MemoryMetrics?
    private var pressure: MemoryPressure { memory?.pressure ?? .unknown }
    private var tint: Color {
        switch pressure {
        case .unknown: return .gray
        case .normal: return .green
        case .warning: return .yellow
        case .critical: return .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Memory").fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(memory?.percent.map { String(format: "%.0f%%", $0) } ?? "—")
                    .help(memory?.percent == nil ? "Unavailable: no live Mach VM sample" : "Mach VM used / physical memory")
                Text("·").foregroundStyle(.secondary)
                Text(capacity).help(memory == nil ? "Unavailable: no live Mach VM sample" : "Decimal GB (1 GB = 1,000,000,000 bytes)")
            }
            MetricBar(percent: memory?.percent, tint: tint)
            Text("Pressure: \(pressure.rawValue.capitalized)")
                .font(.system(size: 10)).foregroundStyle(tint)
                .help("Measured memory-pressure events; never inferred from memory usage. Unknown until observed.")
        }
        .font(.system(size: 11)).monospacedDigit()
    }

    private var capacity: String {
        guard let memory, memory.totalBytes > 0 else { return "— / — GB" }
        return String(format: "%.1f / %.1f GB", memory.decimalGB, memory.totalDecimalGB)
    }
}

struct MetricBar: View {
    let percent: Double?
    let tint: Color
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                Capsule().fill(tint).frame(width: geometry.size.width * min(1, max(0, (percent ?? 0) / 100)))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

func metricHelp(_ reading: MetricReading) -> String {
    "\(reading.availability.rawValue.capitalized) · \(reading.source)" + (reading.sensorLabel.map { " · \($0)" } ?? "")
}

func usageColor(_ value: Double?) -> Color {
    guard let value else { return .gray }
    switch UtilizationLevel(percent: value) {
    case .normal: return .green
    case .warning: return .yellow
    case .critical: return .red
    }
}
