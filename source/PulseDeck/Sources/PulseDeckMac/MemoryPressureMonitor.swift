import Foundation
import Dispatch
import PulseDeckCore

public final class MemoryPressureMonitor {
    private let lock = NSLock()
    private var current: MemoryPressure = .unknown
    private let source: DispatchSourceMemoryPressure

    public init() {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical],
                                                        queue: DispatchQueue(label: "PulseDeck.memory-pressure", qos: .utility))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.receive(self.source.data)
        }
        source.resume()
    }

    deinit { source.cancel() }

    public var pressure: MemoryPressure {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    // Shared by the dispatch callback and deterministic event tests.
    func receive(_ event: DispatchSource.MemoryPressureEvent) {
        lock.lock()
        defer { lock.unlock() }
        if event.contains(.critical) { current = .critical }
        else if event.contains(.warning) { current = .warning }
        else if event.contains(.normal) { current = .normal }
    }
}
