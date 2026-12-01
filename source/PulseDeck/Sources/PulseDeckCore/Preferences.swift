import Foundation

/// Platform-independent shortcut semantics; the app maps these to Carbon flags.
public struct Shortcut: Codable, Equatable, Sendable {
    public var keyCode: UInt16
    public var command: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool

    public init(keyCode: UInt16 = 46, command: Bool = true, shift: Bool = true, option: Bool = false, control: Bool = false) {
        self.keyCode = keyCode
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    /// Require a non-typing modifier and a physical key supported by the recorder.
    /// Shift alone is deliberately insufficient; modifier/media/input-source keys are not bindable.
    public var isValid: Bool {
        guard command || option || control else { return false }
        switch keyCode {
        case 0...50, 53, 64, 65, 67, 69, 71, 75, 76, 78...101,
             103, 105...107, 109, 111, 113...126: return true
        default: return false
        }
    }

    private enum CodingKeys: String, CodingKey {
        case keyCode, command, shift, option, control
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            keyCode: (try? values.decode(UInt16.self, forKey: .keyCode)) ?? 46,
            command: (try? values.decode(Bool.self, forKey: .command)) ?? true,
            shift: (try? values.decode(Bool.self, forKey: .shift)) ?? true,
            option: (try? values.decode(Bool.self, forKey: .option)) ?? false,
            control: (try? values.decode(Bool.self, forKey: .control)) ?? false
        )
    }
}

public enum CompanionPet: String, Codable, CaseIterable, Sendable {
    case cat, dog, rabbit, fox, panda, bear, squirrel, robot, penguin, jelly, hidden

    public var label: String {
        switch self {
        case .cat: return "Cat"
        case .dog: return "Dog"
        case .rabbit: return "Rabbit"
        case .fox: return "Fox"
        case .panda: return "Panda"
        case .bear: return "Bear"
        case .squirrel: return "Squirrel"
        case .robot: return "Robot"
        case .penguin: return "Penguin"
        case .jelly: return "Jelly"
        case .hidden: return "None"
        }
    }
}

public enum CompanionPlacement: String, Codable, CaseIterable, Sendable {
    case above, beside, hidden

    public var label: String {
        switch self {
        case .above: return "Above capsule"
        case .beside: return "Beside capsule"
        case .hidden: return "Hidden"
        }
    }
}

public enum CompanionSize: String, Codable, CaseIterable, Sendable {
    case small, medium, large

    public var label: String { rawValue.capitalized }
    public var width: Double {
        switch self {
        case .small: return 32
        case .medium: return 40
        case .large: return 48
        }
    }
}

public struct Preferences: Codable, Equatable, Sendable {
    public static let refreshIntervals: [Double] = [1, 2, 5]

    public var interactiveOpacity: Double {
        didSet { interactiveOpacity = Self.opacity(interactiveOpacity, fallback: 0.90) }
    }
    public var clickThroughOpacity: Double {
        didSet { clickThroughOpacity = Self.opacity(clickThroughOpacity, fallback: 0.35) }
    }
    public var refreshInterval: Double {
        didSet { refreshInterval = Self.interval(refreshInterval) }
    }
    public var compact: Bool
    public var clickThrough: Bool
    public var notificationsEnabled: Bool
    public var shortcut: Shortcut
    public var companionPet: CompanionPet
    public var companionPlacement: CompanionPlacement
    public var companionSize: CompanionSize
    public var companionAnimations: Bool

    public init(interactiveOpacity: Double = 0.90, clickThroughOpacity: Double = 0.35, refreshInterval: Double = 2, compact: Bool = false, clickThrough: Bool = false, notificationsEnabled: Bool = false, shortcut: Shortcut = Shortcut(), companionPet: CompanionPet = .cat, companionPlacement: CompanionPlacement = .above, companionSize: CompanionSize = .small, companionAnimations: Bool = true) {
        self.interactiveOpacity = Self.opacity(interactiveOpacity, fallback: 0.90)
        self.clickThroughOpacity = Self.opacity(clickThroughOpacity, fallback: 0.35)
        self.refreshInterval = Self.interval(refreshInterval)
        self.compact = compact
        self.clickThrough = clickThrough
        self.notificationsEnabled = notificationsEnabled
        self.shortcut = shortcut
        self.companionPet = companionPet
        self.companionPlacement = companionPlacement
        self.companionSize = companionSize
        self.companionAnimations = companionAnimations
    }

    private enum CodingKeys: String, CodingKey {
        case interactiveOpacity, clickThroughOpacity, refreshInterval
        case compact, clickThrough, notificationsEnabled, shortcut, companionPet, companionPlacement
        case companionSize, companionAnimations
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            interactiveOpacity: (try? values.decode(Double.self, forKey: .interactiveOpacity)) ?? 0.90,
            clickThroughOpacity: (try? values.decode(Double.self, forKey: .clickThroughOpacity)) ?? 0.35,
            refreshInterval: (try? values.decode(Double.self, forKey: .refreshInterval)) ?? 2,
            compact: (try? values.decode(Bool.self, forKey: .compact)) ?? false,
            clickThrough: (try? values.decode(Bool.self, forKey: .clickThrough)) ?? false,
            notificationsEnabled: (try? values.decode(Bool.self, forKey: .notificationsEnabled)) ?? false,
            shortcut: (try? values.decode(Shortcut.self, forKey: .shortcut)) ?? Shortcut(),
            companionPet: (try? values.decode(CompanionPet.self, forKey: .companionPet)) ?? .cat,
            companionPlacement: (try? values.decode(CompanionPlacement.self, forKey: .companionPlacement)) ?? .above,
            companionSize: (try? values.decode(CompanionSize.self, forKey: .companionSize)) ?? .small,
            companionAnimations: (try? values.decode(Bool.self, forKey: .companionAnimations)) ?? true
        )
    }

    private static func opacity(_ value: Double, fallback: Double) -> Double {
        value.isFinite ? min(1, max(0.10, value)) : fallback
    }

    private static func interval(_ value: Double) -> Double {
        refreshIntervals.contains(value) ? value : 2
    }
}
