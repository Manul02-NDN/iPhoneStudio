import Foundation

public enum StudioConstants {
    public static let bonjourServiceType = "_iphonestudio._tcp"
    public static let bonjourDomain = "local."
    public static let protocolVersion: Int = 1
    public static let macAppBundleID = "com.pashamac.iphonestudio.mac"
    public static let iosAppBundleID = "com.pashamac.iphonestudio.camera"
}

public enum StudioLanguage: String, CaseIterable, Codable, Hashable, Sendable {
    case en
    case uk
    case ru

    public static let defaultLanguage: StudioLanguage = .en

    public var displayName: String {
        switch self {
        case .en: return "English"
        case .uk: return "Українська"
        case .ru: return "Русский"
        }
    }

    public var shortCodeLabel: String {
        switch self {
        case .en: return "EN"
        case .uk: return "UK"
        case .ru: return "RU"
        }
    }

    public var localeIdentifier: String {
        switch self {
        case .en: return "en_US"
        case .uk: return "uk_UA"
        case .ru: return "ru_RU"
        }
    }
}
