import Foundation

/// Only successful deliveries belong here. No prompts, paths or tool input are persisted.
public struct NotificationDeduper: Codable, Equatable {
    public struct Key: Hashable, Codable {
        public let identity: SessionIdentity
        public let state: SessionState
        public let stateChangedAt: Date
        public init(_ record: SessionRecord) {
            identity = record.id; state = record.state; stateChangedAt = record.stateChangedAt
        }
    }
    public private(set) var keys: Set<Key> = []
    public init() { }
    public func shouldDeliver(_ record: SessionRecord) -> Bool { record.isWaiting && !keys.contains(Key(record)) }
    public mutating func recordDelivered(_ key: Key) {
        // One latest delivery per compound identity suffices, including across restart.
        keys = keys.filter { $0.identity != key.identity }
        keys.insert(key)
        bound()
    }
    public mutating func prune(active: [SessionRecord], at: Date) {
        let current = Dictionary(active.map { ($0.id, Key($0)) }, uniquingKeysWith: { _, last in last })
        keys = keys.filter { key in
            // Keep the exact active transition even when a verified live session waits for weeks.
            // Obsolete timestamps/identities are discarded without forgetting that active delivery.
            current[key.identity] == key
        }
        bound()
    }
    private mutating func bound() {
        keys = Set(keys.sorted {
            if $0.stateChangedAt != $1.stateChangedAt { return $0.stateChangedAt > $1.stateChangedAt }
            if $0.identity.sessionID != $1.identity.sessionID { return $0.identity.sessionID < $1.identity.sessionID }
            return ($0.identity.agentID ?? "") < ($1.identity.agentID ?? "")
        }.prefix(512))
    }
}
