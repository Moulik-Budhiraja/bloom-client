import CryptoKit
import Foundation
import Observation

struct Account: Codable, Hashable, Identifiable, Sendable {
    var serverID: String
    var serverName: String
    var serverURL: URL
    var serverVersion: String
    var userID: String
    var userName: String
    var userImageTag: String?
    /// Other addresses that reach the same server, such as one for home and one for away.
    var otherURLs: [URL]?
    /// Whether opening this account on this device asks for a passcode.
    var hasPasscode: Bool?
    /// What this person has set on the server for the lists, as it was the last time. See `AppModel.listSettings`.
    var listSettings: [String]?

    var id: String { serverID + "/" + userID }
    var addresses: [URL] { [serverURL] + (otherURLs ?? []) }
}

/// The people signed in on this device, and which one is active.
@MainActor @Observable
final class Accounts {
    private(set) var all: [Account] = []
    private(set) var current: Account?
    private(set) var client: JellyfinClient? {
        didSet {
            connection += 1
            MissingArtwork.use(client)
            ImageLoader.use(current?.addresses ?? [])
            PageStore.shared.account = current?.id ?? ""
        }
    }
    /// Goes up whenever there's a new client, for another account or for another address of the same server.
    private(set) var connection = 0
    /// Set while a passcode-protected account waits to be unlocked.
    var locked: Account?
    /// Set while an account waits for its password, because the server doesn't take its sign-in anymore.
    var expired: Account?

    /// The address that was left because it said nothing, or too little to compare it. It may only have been slow, so this stays until it has answered or nobody asks again.
    @ObservationIgnored var leftInDoubt: URL?

    private let defaults: UserDefaults
    @ObservationIgnored private var lastID: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: "accounts"), let saved = try? JSONDecoder().decode([Account].self, from: data) { all = saved }
        if let id = defaults.string(forKey: "currentAccount"), let account = all.first(where: { $0.id == id }) { open(account) }
    }

    func add(_ result: AuthResult, info: PublicInfo, url: URL, others: [URL] = []) {
        var account = Account(
            serverID: info.id ?? url.absoluteString, serverName: info.serverName ?? url.host() ?? "Jellyfin", serverURL: url,
            serverVersion: info.version ?? "10.8.0", userID: result.user.id, userName: result.user.name ?? "",
            userImageTag: result.user.primaryImageTag
        )
        account.otherURLs = others
        if let old = all.first(where: { $0.id == account.id }) {
            account.otherURLs = Array(Set(others + (old.otherURLs ?? []) + [old.serverURL])).filter { $0 != url }
            account.hasPasscode = old.hasPasscode
        }
        // Books are kept for each sign-in, and nobody could get to those of the last one any more.
        if let old = Keychain.read("token/" + account.id), old != result.accessToken { KeptBooks(token: old).forget() }
        Keychain.write(result.accessToken, "token/" + account.id)
        all.removeAll { $0.id == account.id }
        all.append(account)
        save()
        activate(account)
    }

    /// Opens an account, stopping at the passcode when it has one.
    func open(_ account: Account) {
        if account.hasPasscode == true, current?.id != account.id { locked = account } else { activate(account) }
    }

    func unlock(_ passcode: String) -> Bool {
        guard let locked, Keychain.read("passcode/" + locked.id) == Self.digest(passcode, salt: locked.id) else { return false }
        self.locked = nil
        activate(locked)
        return true
    }

    func setPasscode(_ passcode: String?) {
        guard var account = current else { return }
        Keychain.write(passcode.map { Self.digest($0, salt: account.id) }, "passcode/" + account.id)
        account.hasPasscode = passcode != nil
        update(account)
    }

    private static func digest(_ passcode: String, salt: String) -> String {
        var hash = Data((salt + passcode).utf8)
        for _ in 0 ..< 50_000 { hash = Data(SHA256.hash(data: hash)) }
        return hash.base64EncodedString()
    }

    /// The account whose sign-in couldn't be read yet.
    @ObservationIgnored private var waiting: Account?
    /// Opens it once the phone has been unlocked.
    func wake() { if current == nil, locked == nil, let waiting { activate(waiting) } }

    private func activate(_ account: Account) {
        let found = Keychain.find("token/" + account.id)
        waiting = found.isLocked ? account : nil
        guard let token = found.value else {
            // The system can start the app while the phone is locked.
            if found.isLocked { return }
            // The token is gone, so send the person back to sign in.
            current = nil
            client = nil
            expired = account
            return
        }
        #if os(iOS)
        Keychain.keepReadable("token/" + account.id)
        #endif
        expired = nil
        current = account
        client = JellyfinClient(base: account.serverURL, token: token, userID: account.userID, version: account.serverVersion)
        defaults.set(account.id, forKey: "currentAccount")
    }

    /// Reaches the server for someone without opening their account, to go on with what they began.
    func client(for id: String) -> JellyfinClient? {
        if id == current?.id { return client }
        guard let account = all.first(where: { $0.id == id }), let token = Keychain.find("token/" + id).value else { return nil }
        return JellyfinClient(base: account.serverURL, token: token, userID: account.userID, version: account.serverVersion)
    }

    func update(_ account: Account) {
        guard let index = all.firstIndex(where: { $0.id == account.id }) else { return }
        all[index] = account
        if current?.id == account.id {
            current = account
            // At a new address it waits for the client that goes there.
            if client?.base == account.serverURL { ImageLoader.use(account.addresses) }
        }
        if locked?.id == account.id { locked = account }
        save()
    }

    /// Refreshes what we know about the server, and switches to whichever of its addresses is quickest from here.
    /// - Returns: The addresses it gave up, because a different copy of the server answers there.
    @discardableResult
    func refresh(probe: @escaping Discovery.Probe = Discovery.timed) async -> [URL] {
        guard let asked = current ?? locked, let client = client(for: asked.id) else { return [] }
        let id = asked.serverID, token = client.token, others = asked.otherURLs ?? []
        // One that was left in doubt goes first, so it's taken back when it's about as quick. The other one works meanwhile, so it gets more time to answer.
        let left = others.first { $0 == leftInDoubt }
        let found = try? await Discovery.quickest([left, asked.serverURL].compactMap { $0 } + others.filter { $0 != left }, shortest: left == nil ? 0.5 : 2, accepts: { $0.id == id }, knows: { url in
            await JellyfinClient(base: url, token: token, userID: asked.userID, version: asked.serverVersion).isSignedIn()
        }, probe: probe)
        // Another answer can have come first, or someone changed the addresses meanwhile. A look that was cut short hasn't heard everyone.
        guard !Task.isCancelled, let (info, url, strangers, isCompared) = found, var account = current ?? locked, account.id == asked.id, account.serverURL == asked.serverURL, account.otherURLs == asked.otherURLs, self.client(for: account.id)?.token == token else { return [] }
        let changed = url != account.serverURL || info.version != account.serverVersion
        if url != account.serverURL {
            account.otherURLs = ((account.otherURLs ?? []) + [account.serverURL]).filter { $0 != url }
            account.serverURL = url
        }
        leftInDoubt = isCompared ? nil : left ?? asked.serverURL
        if !strangers.isEmpty { account.otherURLs?.removeAll { strangers.contains($0) } }
        account.serverVersion = info.version ?? account.serverVersion
        account.serverName = info.serverName ?? account.serverName
        update(account)
        // The others on this server have moved along with it.
        for var other in all where other.id != account.id && other.serverID == id && other.serverURL != url && other.otherURLs?.contains(url) == true {
            other.otherURLs = (other.otherURLs ?? []).filter { $0 != url } + [other.serverURL]
            other.serverURL = url
            update(other)
        }
        // One that waits for its passcode stays closed.
        guard current != nil else { return [] }
        if changed { activate(account) }
        return strangers
    }

    /// Asks for the password of the current account again.
    func expire() {
        let account = current
        showSignIn()
        expired = account
    }

    /// The next launch still opens the last account, in case this was only a look.
    func showSignIn() {
        lastID = current?.id
        current = nil
        client = nil
        locked = nil
        expired = nil
    }

    /// Whether there's an account to go back to from the sign-in page.
    var canReturn: Bool { current == nil && locked == nil && !all.isEmpty }
    func returnToLast() { if let account = all.first(where: { $0.id == lastID }) ?? all.first { open(account) } }

    func signOut(_ account: Account) {
        if let token = Keychain.read("token/" + account.id) {
            let client = JellyfinClient(base: account.serverURL, token: token, userID: account.userID, version: account.serverVersion)
            Task { try? await client.signOut() }
            KeptBooks(token: token).forget()
        }
        Keychain.write(nil, "token/" + account.id)
        Keychain.write(nil, "passcode/" + account.id)
        all.removeAll { $0.id == account.id }
        save()
        guard current?.id == account.id else { return }
        if let next = all.first { open(next) } else { showSignIn() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: "accounts") }
    }
}
