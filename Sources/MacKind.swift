import CoreGraphics
import Foundation
import IOKit
import IOKit.ps

/// What kind of Mac this is, which the iPhone app shows as the symbol of the Mac in its pickers.
enum MacKind: String, Codable, Sendable {
    case laptop, imac, mini, studio, pro, desktop

    static let current = detect()

    /// An internal battery makes a laptop, also with its lid closed. A built-in display without a battery makes an
    /// iMac. Other Macs are told apart by the name that the device tree gives them (`Mac mini (2024)`), and on Intel
    /// Macs, which lack that name, by their model identifier.
    static func detect() -> MacKind {
        if hasInternalBattery { return .laptop }
        if hasBuiltInDisplay { return .imac }
        if let name = productName, let kind = kind(productName: name) { return kind }
        return kind(model: model) ?? .desktop
    }

    static func kind(productName name: String) -> MacKind? {
        let name = name.lowercased()
        if name.contains("macbook") { return .laptop }
        if name.contains("imac") { return .imac }
        if name.contains("mac mini") { return .mini }
        if name.contains("mac studio") { return .studio }
        if name.contains("mac pro") { return .pro }
        return nil
    }

    /// Model identifiers of Apple silicon desktops whose name the device tree didn't give.
    static let models: [String: MacKind] = [
        "Mac13,1": .studio, "Mac13,2": .studio, "Mac14,13": .studio, "Mac14,14": .studio, "Mac15,14": .studio, "Mac16,9": .studio,
        "Mac14,3": .mini, "Mac14,12": .mini, "Mac16,10": .mini, "Mac16,11": .mini,
        "Mac14,8": .pro,
    ]

    static func kind(model: String) -> MacKind? {
        if model.hasPrefix("MacBook") { return .laptop }
        if model.hasPrefix("iMac") { return .imac }
        if model.hasPrefix("Macmini") { return .mini }
        if model.hasPrefix("MacPro") { return .pro }
        return models[model]
    }

    private static var hasInternalBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }
        return sources.contains { source in
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else { return false }
            return description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }

    private static var hasBuiltInDisplay: Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) != 0 }
    }

    /// The marketing name in the device tree, like `MacBook Pro (16-inch, M5 Pro)`. Apple silicon Macs have it.
    private static var productName: String? {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/")
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        guard let data = IORegistryEntryCreateCFProperty(root, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data
        else { return nil }
        let name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private static var model: String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "" }
        return String(cString: bytes)
    }
}
