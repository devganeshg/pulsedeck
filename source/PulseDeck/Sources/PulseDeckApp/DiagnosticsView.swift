import SwiftUI
import PulseDeckCore

struct DiagnosticsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Live diagnostics").font(.headline)
                    Text("OS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
                    Text("Chip: \(model.samplerDiagnostics?.chip ?? "Unavailable — no chip identity in sensor cache")")
                    Text("Uses the existing collector cache; opening this window does not sample hardware.")
                        .foregroundStyle(.secondary)
                    Divider()
                    ForEach(Array(readings.enumerated()), id: \.offset) { _, entry in
                        metric(entry.0, entry.1, at: context.date)
                    }
                    Divider()
                    Text("Memory: \(model.snapshot.memory == nil ? "Unavailable" : "Available") · Mach.host_statistics64 / physical memory")
                    Text("Used = (active + inactive + wired + compressed − purgeable − external) × page size, clamped to physical memory. Decimal GB; pressure is measured, not inferred.")
                    Text("Pressure: \(model.snapshot.memory?.pressure.rawValue ?? "unknown")")
                    Text("Memory snapshot age: \(age(model.snapshot.timestamp, now: context.date)) s; per-memory capture time is not exposed.")
                    Divider()
                    if let state = model.samplerDiagnostics {
                        Text("Private collector consecutive failures: \(state.privateFailures)")
                        if let retry = state.privateRetryAfter {
                            Text("Private retry in approximately \(Int(ceil(retry))) s (30-second backoff after three failures).")
                        } else { Text("Collector cadence: \(Int(model.preferences.refreshInterval)) s; no private backoff active.") }
                    } else { Text("Sampler not started.") }
                    Text("Frequency is an active-residency estimate, not instantaneous clock speed. P/E frequencies are separate; no unweighted average. Temperature sensors are associated and uncalibrated; no severity is inferred.")
                    Divider()
                    Text("Running Claude processes: \(model.claudeRunningCount.map(String.init) ?? "Unavailable")")
                    Text("Hooks: \(model.hookStatus.rawValue)\(model.hookError.map { " · Error: \($0)" } ?? "")")
                    Text("Notifications: \(model.notificationStatus)\(model.notificationError.map { " · Error: \($0)" } ?? "")")
                    Text("Retention policy: 24 h after explicit end or confirmed death; 7 d without activity for unknown liveness. Never age-delete verified-live sessions. Session store: \(model.sessionStoreError.map { "Error: \($0)" } ?? (model.sessionsLoaded ? "Ready" : "Loading…"))")
                    Text("Last navigation notice: \(model.navigationNotice ?? "Not attempted")")
                }
                .font(.system(size: 12)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        }
    }

    private var readings: [(String, MetricReading?)] {
        let cpu = model.snapshot.cpu, gpu = model.snapshot.gpu
        return [("CPU usage", cpu.usage), ("CPU P usage", cpu.performanceUsage),
                ("CPU E usage", cpu.efficiencyUsage), ("CPU P MHz estimate", cpu.performanceFrequencyMHz ?? cpu.frequencyMHz),
                ("CPU E MHz estimate", cpu.efficiencyFrequencyMHz), ("CPU associated °C", cpu.temperatureC),
                ("GPU usage", gpu.usage), ("GPU MHz estimate", gpu.frequencyMHz), ("GPU associated °C", gpu.temperatureC)]
    }
    private func metric(_ name: String, _ reading: MetricReading?, at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let reading {
                let tooOld = now.timeIntervalSince(reading.capturedAt) > max(6, model.preferences.refreshInterval * 3)
                Text("\(name): \(reading.value.map { String(format: "%.2f", $0) } ?? "—") · \(reading.availability.rawValue)\(tooOld ? " · stale capture" : "")")
                Text("Source: \(reading.source) · Sensor: \(reading.sensorLabel ?? "not identified") · Age: \(age(reading.capturedAt, now: now)) s")
                    .foregroundStyle(.secondary)
            } else { Text("\(name): — · unavailable (no identified channel)") }
        }
    }
    private func age(_ date: Date, now: Date) -> String { String(format: "%.1f", max(0, now.timeIntervalSince(date))) }
}
