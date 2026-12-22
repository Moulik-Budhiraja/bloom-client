import Foundation
import Sparkle

/// Keeps the app up to date. Builds without an update key leave it off.
@MainActor
final class Updates {
    private let controller: SPUStandardUpdaterController?

    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        func has(_ key: String) -> Bool { !((info[key] as? String) ?? "").isEmpty }
        controller = has("SUPublicEDKey") && has("SUFeedURL") ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil) : nil
    }

    var isAvailable: Bool { controller != nil }
    func check() { controller?.checkForUpdates(nil) }
}
