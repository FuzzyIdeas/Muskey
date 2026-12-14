import UIKit

/// The device that separates a song's instruments, transcribes its notes or times its lyrics: this iPhone or iPad, or
/// a paired Mac.
enum WorkPlace: Equatable {
    case here
    case mac(MacInfo)

    /// `iPhone`, `iPad`, or the Mac's name.
    var name: String {
        switch self {
        case .here: DeviceSymbol.hereName
        case let .mac(mac): mac.name
        }
    }

    var symbol: String {
        switch self {
        case .here: DeviceSymbol.here
        case let .mac(mac): DeviceSymbol.of(mac)
        }
    }
}

/// The SF Symbols that stand for devices, read from one place so that every screen draws a device the same way.
enum DeviceSymbol {
    static var here: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }
    static var hereName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    /// The symbol of a paired Mac.
    static func of(_ mac: MacInfo) -> String { "macbook" }
}
