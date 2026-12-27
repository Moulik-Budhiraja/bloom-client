import Foundation

/// Maps a choice in Bloom to the name and values understood by the other clients.
struct Setting {
    let name: String
    private let path: PartialKeyPath<Settings>?
    private let differs: (Settings, Settings) -> Bool
    let read: (Settings) -> String?
    let apply: (String, inout Settings) -> Bool

    private init<T: Codable & Equatable>(_ name: String, _ path: WritableKeyPath<Settings, T>,
                                        valid: @escaping (T) -> Bool = { _ in true }) {
        self.init(name, path: path, get: { $0[keyPath: path] }, set: { $0[keyPath: path] = $1 }, valid: valid)
    }

    private init<T: Codable & Equatable>(_ name: String, path: PartialKeyPath<Settings>? = nil,
                                        get: @escaping (Settings) -> T, set: @escaping (inout Settings, T) -> Void,
                                        valid: @escaping (T) -> Bool = { _ in true }) {
        self.name = name
        self.path = path
        differs = { get($0) != get($1) }
        read = { settings in
            let value = get(settings)
            guard valid(value), let data = try? JSONEncoder().encode(value) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        apply = { text, settings in
            guard let value = try? JSONDecoder().decode(T.self, from: Data(text.utf8)), valid(value) else { return false }
            set(&settings, value)
            return true
        }
    }

    static func segment(_ kind: String) -> Setting {
        Setting("segmentActions." + kind, get: { $0.segmentActions[kind] ?? .ask }, set: { $0.segmentActions[kind] = $1 })
    }

    static func library(_ id: String, account: String) -> Setting {
        let key = account + "/" + id
        return Setting("hiddenLibraries." + id, get: { $0.hiddenLibraries.contains(key) }, set: { settings, hidden in
            settings.hiddenLibraries.removeAll { $0 == key }
            if hidden { settings.hiddenLibraries.append(key) }
        })
    }

    static let videoRates = [0, 120_000_000, 80_000_000, 60_000_000, 40_000_000, 20_000_000, 10_000_000, 6_000_000, 5_000_000, 3_000_000, 1_500_000]
    static let all: [Setting] = [
        Setting("homeBitrate", \.homeBitrate, valid: videoRates.contains),
        Setting("awayBitrate", \.awayBitrate, valid: videoRates.contains),
        Setting("maxHeight", \.maxHeight, valid: [0, 720, 1080, 2160].contains),
        Setting("hdr", \.hdr), Setting("renderer", \.renderer), Setting("hardwareDecoding", \.hardwareDecoding),
        Setting("playNext", \.playNext), Setting("stillWatchingAfter", \.stillWatchingAfter, valid: [0, 2, 3, 5].contains),
        Setting("skipBack", \.skipBack, valid: [5, 10, 15, 30].contains),
        Setting("skipForward", \.skipForward, valid: [5, 10, 15, 30, 60].contains),
        Setting("resumeRewind", \.resumeRewind, valid: [0, 5, 10, 20].contains),
        Setting("rememberSpeed", \.rememberSpeed), Setting("showsRemainingTime", \.showsRemainingTime),
        Setting("openFullScreen", \.openFullScreen), Setting("slidesLevels", \.slidesLevels),
        Setting("holdSpeed", \.holdSpeed, valid: [0, 1.5, 2, 3].contains),
        Setting("controlsSeconds", \.controlsSeconds, valid: [2, 3, 4, 6, 10].contains),
        Setting("cinemaMode", \.cinemaMode),
        Setting("audioChannels", \.audioChannels, valid: [0, 2, 6].contains),
        Setting("passthrough", \.passthrough), Setting("normalization", \.normalization),
        Setting("musicBitrate", \.musicBitrate, valid: [0, 128_000, 192_000, 320_000].contains),
        Setting("showBackdropMusic", \.showBackdropMusic),
        Setting("backdropMusicVolume", \.backdropMusicVolume, valid: [20, 40, 75].contains),
        Setting("subtitleSize", \.subtitleSize, valid: Settings.subtitleSizes.contains),
        Setting("subtitlePosition", \.subtitlePosition, valid: Settings.subtitleHeights.contains),
        Setting("subtitleFont", \.subtitleFont, valid: ["", "Helvetica Neue", "Avenir Next", "Georgia", "Verdana", "Courier New"].contains),
        Setting("subtitleColor", \.subtitleColor, valid: { $0.count == 7 && $0.first == "#" && $0.dropFirst().allSatisfy(\.isHexDigit) }),
        Setting("subtitleBold", \.subtitleBold), Setting("subtitleOutline", \.subtitleOutline),
        Setting("subtitleOpacity", \.subtitleOpacity, valid: (30...100).contains),
        Setting("subtitleBackground", \.subtitleBackground, valid: (0...100).contains),
        Setting("subtitleOverrideStyled", \.subtitleOverrideStyled), Setting("burnInSubtitles", \.burnInSubtitles),
        Setting("cardSize", \.cardSize, valid: (60...180).contains), Setting("textSize", \.textSize, valid: (80...140).contains),
        Setting("showsNames", \.showsNames), Setting("showsWatchedMarks", \.showsWatchedMarks), Setting("showsLogos", \.showsLogos),
        Setting("homeSections", \.homeSections, valid: { Set($0).count == $0.count }),
        Setting("nextUpDays", \.nextUpDays, valid: [30, 90, 365, 36500].contains), Setting("nextUpRewatching", \.nextUpRewatching),
    ] + Settings().segmentActions.keys.map(segment)

    static func field(_ path: PartialKeyPath<Settings>) -> Setting {
        guard let field = all.first(where: { $0.path == path }) else { preconditionFailure("Missing setting for \(path)") }
        return field
    }

    static func named(_ name: String, account: String) -> Setting? {
        let prefix = "hiddenLibraries."
        if name.hasPrefix(prefix) {
            let id = String(name.dropFirst(prefix.count))
            return id.isEmpty || id.contains("/") ? nil : library(id, account: account)
        }
        return all.first { $0.name == name }
    }

    static func changes(from old: Settings, to new: Settings, account: String) -> [Setting] {
        var changes = all.filter { $0.differs(old, new) }
        if old.hiddenLibraries != new.hiddenLibraries {
            let prefix = account + "/"
            for key in Set(old.hiddenLibraries).symmetricDifference(new.hiddenLibraries) where key.hasPrefix(prefix) {
                changes.append(library(String(key.dropFirst(prefix.count)), account: account))
            }
        }
        return changes
    }
}

/// The account copy doubles as the offline queue. A newer choice wins for that setting alone.
/// Values are JSON strings so older clients can pass on choices they don't understand.
struct AccountSettingsCache: Codable {
    struct Entry: Codable, Equatable, Sendable {
        var value: String
        var updated: Int64
    }
    var shared: [String: Entry] = [:]
    var local: [String: String] = [:]

    mutating func publish(_ value: String, for key: String) {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        shared[key] = Entry(value: value, updated: max(now, (shared[key]?.updated ?? 0) + 1))
    }

    mutating func merge(_ remote: inout [String: Entry], account: String) -> Bool {
        var changed = false
        for key in Set(shared.keys).union(remote.keys) {
            if let other = remote[key] {
                // A newer version may have a choice this one can't use. Leave it intact.
                var check = Settings()
                guard let field = Setting.named(key, account: account),
                      (0...9_007_199_254_740_991).contains(other.updated),
                      field.apply(other.value, &check) else { continue }
                if other.updated >= (shared[key]?.updated ?? 0) {
                    if shared[key] != other { shared[key] = other }
                    continue
                }
            }
            remote[key] = shared[key]
            changed = true
        }
        return changed
    }

    func resolved(over device: Settings, account: String) -> Settings {
        var next = device.deviceSettings
        for (key, value) in shared.mapValues(\.value).merging(local, uniquingKeysWith: { _, here in here }) {
            _ = Setting.named(key, account: account)?.apply(value, &next)
        }
        next.hiddenLibraries.sort()
        return next
    }
}

extension Settings {
    var deviceSettings: Settings {
        var copy = Settings()
        copy.externalPlayer = externalPlayer
        copy.volume = volume
        copy.muted = muted
        copy.speed = speed
        copy.lastLibrary = lastLibrary
        copy.lastTab = lastTab
        return copy
    }
}
