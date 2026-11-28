import Combine
import ServiceManagement

/// Initialization/refresh only read status. Only an explicit UI toggle registers.
@MainActor
public final class LoginItemService: ObservableObject {
    public enum Status: String {
        case enabled = "Enabled"
        case requiresApproval = "Requires approval in System Settings"
        case notRegistered = "Not registered"
        case notFound = "App not found — use an installed app bundle"
        case unknown = "Unknown status"
    }
    @Published public private(set) var status: Status
    @Published public private(set) var error: String?
    private let readStatus: () -> Status
    private let register: () throws -> Void
    private let unregister: () throws -> Void

    public convenience init() {
        self.init(status: {
            switch SMAppService.mainApp.status {
            case .enabled: return .enabled
            case .requiresApproval: return .requiresApproval
            case .notRegistered: return .notRegistered
            case .notFound: return .notFound
            @unknown default: return .unknown
            }
        }, register: { try SMAppService.mainApp.register() },
        unregister: { try SMAppService.mainApp.unregister() })
    }

    public init(status: @escaping () -> Status, register: @escaping () throws -> Void,
                unregister: @escaping () throws -> Void) {
        readStatus = status; self.register = register; self.unregister = unregister
        self.status = status()
    }
    public var isEnabled: Bool { status == .enabled || status == .requiresApproval }
    public func refresh() { status = readStatus() }
    public func setEnabled(_ enabled: Bool) {
        do {
            if enabled { try register() } else { try unregister() }
            error = nil
        } catch { self.error = error.localizedDescription }
        refresh()
    }
    public func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}
