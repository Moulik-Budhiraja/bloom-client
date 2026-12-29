import SwiftUI
import UniformTypeIdentifiers

struct SettingsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    private enum Tab: String, CaseIterable { case playback = "Playback", sound = "Sound", subtitles = "Subtitles", look = "Look", home = "Home", account = "Account" }
    @State private var tab = Tab.playback
    @State private var testing = false
    @State private var measured: Double?

    private var preferences: Preferences { model.preferences }

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 26) {
                AdaptiveStack(alignment: .firstTextBaseline, spacing: 18) {
                    PlaceTitle("Settings")
                    TabLine(tab: $tab)
                        .padding(.leading, metrics.isCompact ? -11 : 0).padding(.trailing, metrics.isCompact ? -metrics.margin : 0)
                }
                switch tab {
                case .playback: playback
                case .sound: sound
                case .subtitles: subtitles
                case .look: look
                case .home: home
                case .account: AccountSettings()
                }
            }
            .padding(.horizontal, metrics.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { preferences.refresh() }
    }

    // MARK: Playback

    static let bitrates: [(String, Int)] = Setting.videoRates.map { rate in
        if rate == 0 { return ("Original", 0) }
        return (rate == 1_500_000 ? "1.5 Mbps" : "\(rate / 1_000_000) Mbps", rate)
    }

    @ViewBuilder private var playback: some View {
        SettingsBlock("Quality") {
            choice("At home", Self.bitrates, \.homeBitrate)
            choice("Away from home", Self.bitrates, \.awayBitrate)
            choice("Largest picture", [("Any", 0), ("4K", 2160), ("1080p", 1080), ("720p", 720)], \.maxHeight)
            SettingsLine("Connection") {
                TextOption(title: testing ? "Testing…" : measured.map { "\(Int($0)) Mbps, test again" } ?? "Test the speed", isOn: measured != nil) { test() }
            }
        }
        SettingsBlock("Picture") {
            choice("HDR", Settings.HDR.allCases.map { ($0.title, $0) }, \.hdr)
            choice("Renderer", Settings.Renderer.allCases.map { ($0.title, $0) }, \.renderer)
            toggle("Hardware decoding", \.hardwareDecoding)
        }
        SettingsBlock("While watching") {
            toggle("Play the next episode", \.playNext)
            choice("Ask if you're still watching", [("Never", 0), ("After 2 episodes", 2), ("3", 3), ("5", 5)], \.stillWatchingAfter)
            choice("Skip back", [5, 10, 15, 30].map { ("\($0) s", $0) }, \.skipBack)
            choice("Skip forward", [5, 10, 15, 30, 60].map { ("\($0) s", $0) }, \.skipForward)
            choice("Rewind when resuming", [("Off", 0), ("5 s", 5), ("10 s", 10), ("20 s", 20)], \.resumeRewind)
            toggle("Remember the speed", \.rememberSpeed)
            toggle("Show time left", \.showsRemainingTime)
            #if os(macOS)
            toggle("Start in full screen", \.openFullScreen)
            #else
            choice("Hold the picture to play at", [("Off", 0.0), ("1.5×", 1.5), ("2×", 2), ("3×", 3)], \.holdSpeed)
            toggle("Slide for brightness and volume", \.slidesLevels)
            #endif
            choice("Hide the controls after", [("2 s", 2.0), ("3 s", 3), ("4 s", 4), ("6 s", 6), ("10 s", 10)], \.controlsSeconds)
            toggle("Trailers before movies", \.cinemaMode)
        }
        SettingsBlock("Skipping") {
            ForEach([("Intros", "Intro"), ("Recaps", "Recap"), ("Credits", "Outro"), ("Previews", "Preview"), ("Ads", "Commercial")], id: \.1) { title, kind in
                SettingsLine(title, field: .segment(kind)) {
                    ForEach(SegmentAction.allCases, id: \.self) { action in TextOption(title: action.title, isOn: preferences.segmentActions[kind] == action) { preferences.segmentActions[kind] = action } }
                }
            }
        }
        SettingsBlock("Another player") {
            SettingsLine("Play videos in") {
                TextOption(title: "Bloom", isOn: preferences.externalPlayer.isEmpty) { preferences.externalPlayer = "" }
                #if os(macOS)
                if !preferences.externalPlayer.isEmpty { TextOption(title: ((preferences.externalPlayer as NSString).lastPathComponent as NSString).deletingPathExtension, isOn: true) {} }
                TextOption(title: "Choose an app…") { choosePlayer() }
                #else
                ForEach(ExternalPlayer.allCases, id: \.self) { player in
                    TextOption(title: player.title, isOn: preferences.externalPlayer == player.rawValue) {
                        if player.isInstalled { preferences.externalPlayer = player.rawValue } else { model.show("\(player.title) isn't on \(Platform.thisDevice.lowercased().replacingOccurrences(of: "ip", with: "iP")).") }
                    }
                }
                #endif
            }
        }
    }

    private func test() {
        guard !testing, let client = model.client else { return }
        testing = true
        Task {
            measured = try? await client.measureBitrate(bytes: 20_000_000)
            if measured == nil { model.show("The server didn't answer the test.") }
            testing = false
        }
    }

    #if os(macOS)
    private func choosePlayer() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url { preferences.externalPlayer = url.path }
    }
    #endif

    // MARK: Sound

    @ViewBuilder private var sound: some View {
        SettingsBlock("Output") {
            choice("Channels", [("Automatic", 0), ("Stereo", 2), ("5.1", 6)], \.audioChannels)
            toggle("Send Dolby and DTS untouched", \.passthrough)
            choice("Even out loudness", Settings.Normalization.allCases.map { ($0.title, $0) }, \.normalization)
        }
        SettingsBlock("Language") {
            LanguageLine(title: "Preferred audio", path: \.audioLanguagePreference)
            UserToggle(title: "Use the file's own default", path: \.playDefaultAudioTrack)
            UserToggle(title: "Remember what you pick", path: \.rememberAudioSelections)
        }
        SettingsBlock("Music") {
            choice("Quality", [("Original", 0), ("320 kbps", 320_000), ("192 kbps", 192_000), ("128 kbps", 128_000)], \.musicBitrate)
            toggle("Theme music on show pages", \.showBackdropMusic)
            if preferences.showBackdropMusic { choice("Theme volume", [("Quiet", 20.0), ("Medium", 40), ("Loud", 75)], \.backdropMusicVolume) }
        }
    }

    // MARK: Subtitles

    @ViewBuilder private var subtitles: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Color(red: 0.36, green: 0.4, blue: 0.45), Color(red: 0.16, green: 0.17, blue: 0.2)], startPoint: .top, endPoint: .bottom)
            CaptionText(text: "What brings you to the land\nof the gatekeepers?", settings: preferences.settings, height: 620).multilineTextAlignment(.center).padding(.bottom, 20 + preferences.subtitlePosition * 1.2)
        }
        .frame(maxWidth: 720).frame(height: 230).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)).accessibilityLabel("Subtitle preview")
        SettingsBlock("When to show them") {
            SettingsLine("Subtitles") {
                ForEach([("Default", "Default"), ("Always", "Always"), ("Only foreign speech", "OnlyForced"), ("When the audio is foreign", "Smart"), ("Never", "None")], id: \.1) { title, mode in
                    TextOption(title: title, isOn: (model.user?.configuration?.subtitleMode ?? "Default") == mode) { model.editConfiguration { $0.subtitleMode = mode } }
                }
            }
            LanguageLine(title: "Preferred language", path: \.subtitleLanguagePreference)
            UserToggle(title: "Remember what you pick", path: \.rememberSubtitleSelections)
        }
        SettingsBlock("Look") {
            SettingsLine("Size", field: .field(\.subtitleSize)) { PercentStepper(name: "Size", path: \.subtitleSize, range: Settings.subtitleSizes, by: 10) }
            SettingsLine("Height", field: .field(\.subtitlePosition)) { PercentStepper(name: "Height", path: \.subtitlePosition, range: Settings.subtitleHeights, by: 4, less: "lower", more: "higher") }
            choice("Font", [("Bloom", ""), ("Helvetica", "Helvetica Neue"), ("Avenir", "Avenir Next"), ("Georgia", "Georgia"), ("Verdana", "Verdana"), ("Courier", "Courier New")], \.subtitleFont)
            choice("Color", [("White", "#FFFFFF"), ("Cream", "#F2E7C9"), ("Yellow", "#FFE34D"), ("Gray", "#C8C8C8")], \.subtitleColor)
            toggle("Bold", \.subtitleBold)
            toggle("Outline", \.subtitleOutline)
            SettingsLine("Text strength", field: .field(\.subtitleOpacity)) { PercentStepper(name: "Text strength", path: \.subtitleOpacity, range: 30 ... 100, by: 10, less: "weaker", more: "stronger") }
            SettingsLine("Background", field: .field(\.subtitleBackground)) { PercentStepper(name: "Background", path: \.subtitleBackground, range: 0 ... 100, by: 10, less: "lighter", more: "darker") }
        }
        SettingsBlock("Advanced") {
            toggle("Restyle designed subtitles", \.subtitleOverrideStyled)
            toggle("Burn in when converting", \.burnInSubtitles)
        }
    }

    // MARK: Look

    @ViewBuilder private var look: some View {
        SettingsBlock("Sizes") {
            SettingsLine("Posters", field: .field(\.cardSize)) { PercentStepper(name: "Posters", path: \.cardSize, range: 60 ... 180, by: 10) }
            SettingsLine("Text", field: .field(\.textSize)) { PercentStepper(name: "Text", path: \.textSize, range: 80 ... 140, by: 5) }
        }
        SettingsBlock("Posters") {
            toggle("Names underneath", \.showsNames)
            toggle("Mark what's watched", \.showsWatchedMarks)
        }
        SettingsBlock("Title pages") {
            choice("Titles", [("Logo", true), ("Text", false)], \.showsLogos)
        }
    }

    // MARK: Home

    @ViewBuilder private var home: some View {
        SettingsBlock("Rows", field: .field(\.homeSections)) {
            let shown = preferences.homeSections
            ForEach(shown + HomeSection.allCases.filter { !shown.contains($0) }) { section in
                SettingsLine(section.title) {
                    let place = shown.firstIndex(of: section)
                    TextOption(title: "On", isOn: place != nil) { if place == nil { preferences.homeSections.append(section) } }
                    TextOption(title: "Off", isOn: place == nil) { preferences.homeSections.removeAll { $0 == section } }
                    if let place {
                        IconButton("arrow.up", "Move up", size: 16, box: 42) { withAnimation(.easeOut(duration: 0.2)) { preferences.settings.move(section, by: -1) } }.opacity(place > 0 ? 1 : 0.3).disabled(place == 0)
                        IconButton("arrow.down", "Move down", size: 16, box: 42) { withAnimation(.easeOut(duration: 0.2)) { preferences.settings.move(section, by: 1) } }.opacity(place < shown.count - 1 ? 1 : 0.3).disabled(place == shown.count - 1)
                    }
                }
            }
        }
        SettingsBlock("Next up") {
            choice("Forget shows after", [("A month", 30), ("3 months", 90), ("A year", 365), ("Never", 36500)], \.nextUpDays)
            toggle("Include shows you're rewatching", \.nextUpRewatching)
        }
        SettingsBlock("Libraries") {
            ForEach(model.allLibraries.isEmpty ? model.libraries : model.allLibraries) { library in
                SettingsLine(library.title, field: .library(library.id, account: model.accounts.current?.id ?? "")) {
                    let hidden = model.isHidden(library)
                    TextOption(title: "Show", isOn: !hidden) { model.hide(library, false) }
                    TextOption(title: "Hide", isOn: hidden) { model.hide(library, true) }
                }
            }
            UserToggle(title: "Show missing episodes", path: \.displayMissingEpisodes)
        }
    }

    // MARK: Pieces

    private func choice<Value: Equatable>(_ title: String, _ options: [(String, Value)], _ path: WritableKeyPath<Settings, Value>) -> some View {
        let selected = options.firstIndex { preferences.settings[keyPath: path] == $0.1 }
        return SettingsLine(title, field: .field(path), selected: selected) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                TextOption(title: option.0, isOn: selected == index) { preferences.settings[keyPath: path] = option.1 }.id(index)
            }
        }
    }

    private func toggle(_ title: String, _ path: WritableKeyPath<Settings, Bool>) -> some View { choice(title, [("On", true), ("Off", false)], path) }
}

struct SettingsBlock<Content: View>: View {
    @Environment(\.metrics) private var metrics
    let title: String
    let content: Content
    let field: Setting?
    init(_ title: String, field: Setting? = nil, @ViewBuilder content: () -> Content) { self.title = title; self.field = field; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let field {
                HStack(spacing: 8) {
                    RowTitle(title)
                    Spacer(minLength: 0)
                    ScopeMenu(title: title, field: field)
                }
                .frame(width: metrics.isCompact ? nil : min(330, metrics.width * 0.23))
            } else { RowTitle(title).padding(.bottom, 4) }
            content
        }
        .padding(.bottom, 12)
    }
}

struct SettingsLine<Content: View>: View {
    @Environment(\.metrics) private var metrics
    let title: String
    let content: Content
    let field: Setting?
    let selected: Int?

    init(_ title: String, field: Setting? = nil, selected: Int? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.field = field
        self.selected = selected
        self.content = content()
    }

    // Move only the options. A reader outside the row can also move the whole page on iOS.
    private var choices: some View {
        FadingLine(selected: selected) { HStack(spacing: 0) { content } }
    }

    var body: some View {
        if metrics.isCompact {
            VStack(alignment: .leading, spacing: 0) {
                if !title.isEmpty { label }
                choices.padding(.leading, -11).padding(.trailing, -metrics.margin)
            }
            .padding(.bottom, 6)
        } else { HStack(spacing: 14) {
            label.frame(width: min(330, metrics.width * 0.23), alignment: .leading)
            choices
        }
        .frame(minHeight: 42) }
    }

    private var label: some View {
        HStack(spacing: 4) {
            Text(title).font(.ui(metrics.isCompact ? metrics.body : metrics.menu, 550)).foregroundStyle(Theme.soft)
                .fixedSize(horizontal: false, vertical: true)
            if let field {
                Spacer(minLength: 0)
                ScopeMenu(title: title, field: field)
            }
        }
    }
}

private struct ScopeMenu: View {
    @Environment(AppModel.self) private var model
    let title: String
    let field: Setting

    var body: some View {
        let prefs = model.preferences, local = prefs.isLocal(field)
        let device = Platform.thisDevice
        let scope = local ? device : "All devices"
        Menu {
            Picker(title, selection: Binding(get: { local }, set: { prefs.setScope($0 ? .local : .shared, for: field) })) {
                Text("All devices").tag(false)
                Text(device).tag(true)
            }.pickerStyle(.inline)
            if local {
                Divider()
                Button("Use this value everywhere") { prefs.setScope(.publish, for: field) }
            }
        } label: {
            Image(systemName: local ? (Platform.isMac ? "desktopcomputer" : Platform.isPhone ? "iphone" : "ipad") : "cloud")
                .font(.system(size: 16)).foregroundStyle(local ? Theme.ink : Theme.soft)
                .frame(width: 40, height: 40).contentShape(Rectangle())
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("\(title), \(scope)")
        .help("\(title), \(scope)")
    }
}

/// Settings that live on the server and follow the person to every device.
private struct UserToggle: View {
    @Environment(AppModel.self) private var model
    let title: String
    let path: WritableKeyPath<UserConfiguration, Bool?>
    var body: some View {
        SettingsLine(title) {
            let isOn = model.user?.configuration?[keyPath: path] ?? false
            TextOption(title: "On", isOn: isOn) { model.editConfiguration { $0[keyPath: path] = true } }
            TextOption(title: "Off", isOn: !isOn) { model.editConfiguration { $0[keyPath: path] = false } }
        }
    }
}

private struct LanguageLine: View {
    @Environment(AppModel.self) private var model
    let title: String
    let path: WritableKeyPath<UserConfiguration, String?>
    static let codes = ["", "eng", "spa", "fre", "ger", "ita", "por", "dut", "pol", "swe", "dan", "nor", "fin", "tur", "ara", "hin", "jpn", "kor", "chi", "rus", "ukr"]
    var body: some View {
        SettingsLine(title) {
            let current = model.user?.configuration?[keyPath: path] ?? ""
            ForEach(Self.codes.contains(current) ? Self.codes : Self.codes + [current], id: \.self) { code in
                TextOption(title: code.isEmpty ? "Any" : Locale.current.localizedString(forLanguageCode: code) ?? code, isOn: current == code) { model.editConfiguration { $0[keyPath: path] = code.isEmpty ? nil : code } }
            }
        }
    }
}

extension AppModel {
    func editConfiguration(_ change: (inout UserConfiguration) -> Void) {
        guard var configuration = user?.configuration, let client else { return }
        let before = configuration
        change(&configuration)
        user?.configuration = configuration
        Task { do { try await client.save(configuration) } catch { user?.configuration = before; show("The server didn't save that.") } }
    }
}

private struct AccountSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics

    var body: some View {
        if let account = model.accounts.current {
            SettingsBlock("Server") {
                line("Name", account.serverName)
                line("Version", account.serverVersion)
                SettingsLine("Address") {
                    TextOption(title: account.serverURL.absoluteString, isOn: true) {}
                    ForEach(account.otherURLs ?? [], id: \.self) { url in
                        Text(url.absoluteString).font(.ui(metrics.menu, 550)).foregroundStyle(Theme.ink.opacity(0.68)).lineLimit(1).fixedSize().padding(.leading, 11)
                        IconButton("xmark", "Remove \(url.absoluteString)", size: 13, box: 34) { var changed = account; changed.otherURLs?.removeAll { $0 == url }; model.accounts.update(changed); model.show("Removed \(url.host() ?? "that address")") }.opacity(0.68).padding(.trailing, 8)
                    }
                    TextOption(title: "Add another…") { addAddress(account) }
                }
                SettingsLine("Seerr") {
                    if model.requests.isOn, let url = model.requests.client?.base {
                        TextOption(title: url.absoluteString, isOn: true) { model.open(.requests) }
                        TextOption(title: "Disconnect") { model.requests.disconnect(); model.show("Seerr disconnected") }
                    } else { TextOption(title: "Connect…") { model.connectSeerr() } }
                }
            }
            SettingsBlock("You") {
                line("Signed in as", account.userName)
                SettingsLine("Passcode") {
                    if account.hasPasscode == true { TextOption(title: "Remove the passcode") { model.accounts.setPasscode(nil); model.show("Passcode removed") } }
                    TextOption(title: account.hasPasscode == true ? "Change it…" : "Set a passcode…") {
                        model.ask("Passcode for \(account.userName)", placeholder: "Passcode", secret: true) { code in model.accounts.setPasscode(code); model.show("Passcode set") }
                    }
                }
                SettingsLine("Quick Connect") {
                    TextOption(title: "Sign in another device…") {
                        model.ask("Code shown on the other device", placeholder: "000000") { code in
                            Task { do { try await model.client?.approveQuickConnect(code: code.filter(\.isNumber)); model.show("The other device is signed in") } catch { model.show("That code didn't work.") } }
                        }
                    }
                }
                SettingsLine("") { TextOption(title: "Sign out") { model.accounts.signOut(account) } }
            }
        }
        SettingsBlock(Platform.thisDevice) {
            SettingsLine("Downloads") {
                TextOption(title: Downloads.shared.entries.isEmpty ? "None" : "\(Downloads.shared.entries.count) items, \(Format.bytes(Downloads.shared.totalBytes))", isOn: true) { model.open(.downloads) }
                #if os(macOS)
                TextOption(title: "Show in Finder") { Platform.open(Downloads.shared.folder) }
                #endif
            }
            SettingsLine("Saved artwork") { TextOption(title: "Clear") { ImageLoader.clear(); Task { await DiskCache.shared.clear(); model.show("Cleared") } } }
            #if os(iOS)
            if let new = Updates.shared.ready {
                SettingsLine("Bloom") { TextOption(title: "Install \(new.version)", isOn: true) { Updates.shared.install() } }
            } else {
                line("Bloom", Device.version)
            }
            #else
            line("Bloom", Device.version)
            #endif
        }
    }

    private func line(_ title: String, _ value: String) -> some View {
        SettingsLine(title) { Text(value).font(.ui(metrics.menu, 600)).foregroundStyle(Theme.ink).padding(.horizontal, 11).textSelection(.enabled) }
    }

    private func addAddress(_ account: Account) {
        model.ask("Another address for \(account.serverName)", placeholder: "Address") { text in
            Task {
                let found: (info: PublicInfo, url: URL)
                do { found = try await Discovery.reach(Discovery.candidates(for: text)) } catch { return model.show((error as? JellyfinError) == .blocked ? error.localizedDescription : "There's no server at that address.") }
                let (info, url) = found
                guard info.id == account.serverID else { return model.show("That's a different server.") }
                let isKnown = await JellyfinClient(base: url, token: model.client?.token, userID: account.userID, version: info.version ?? account.serverVersion).isSignedIn()
                guard isKnown == true else { return model.show(isKnown == false ? "That's a different copy of your server, and you aren't signed in there." : "The server at that address isn't answering properly.") }
                guard var changed = model.accounts.current, changed.id == account.id else { return }
                changed.otherURLs = Array(Set((changed.otherURLs ?? []) + [url])).filter { $0 != changed.serverURL }
                model.accounts.update(changed)
                await model.refreshAddress()
                model.show(model.accounts.current?.serverURL == url ? "Added. It's faster, so it's in use now." : "Added. The other one is faster from here.")
            }
        }
    }
}

struct DownloadsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics

    var body: some View {
        let downloads = Downloads.shared
        PageScroll {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    PlaceTitle("Downloads")
                    if downloads.totalBytes > 0 { Text(Format.bytes(downloads.totalBytes)).font(.ui(metrics.nav)).foregroundStyle(Theme.soft) }
                }
                if downloads.entries.isEmpty { EmptyMessage(text: "Movies, episodes and music you download play here without a connection.") }
                LazyVStack(spacing: 0) { ForEach(downloads.entries) { DownloadRow(entry: $0) } }
            }
            .padding(.horizontal, metrics.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct DownloadRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let entry: Downloads.Entry
    @State private var hovering = false

    var body: some View {
        let progress = Downloads.shared.progress(for: entry.item.id), item = entry.item
        HStack(spacing: metrics.isCompact ? 0 : 20) {
            Button { if entry.isComplete { play(item) } } label: {
                HStack(spacing: metrics.isCompact ? 14 : 20) {
                    ZStack {
                        Cover(item: item, url: Downloads.shared.picture(for: item.id) ?? model.client.flatMap { client in item.isAudio ? Artwork.poster(item, client: client, width: 400) : Artwork.wide(item, client: client, width: 400) }, hash: Artwork.hash(item, .wide))
                        if entry.isComplete, hovering { Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(.white).artShadow(0.8) }
                    }
                    .frame(width: item.isAudio ? 72 : metrics.isCompact ? 112 : 128, height: metrics.isCompact && !item.isAudio ? 63 : 72).clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.ui(metrics.body * 1.05, 600)).foregroundStyle(Theme.ink).lineLimit(1)
                        if let progress, entry.failed == nil, !waits, progress > 0 { TimelineView(.periodic(from: .now, by: 1)) { time in coming(progress, at: time.date) } } else { line(status(progress)) }
                        if let progress { ProgressLine(value: progress).frame(maxWidth: 320).padding(.top, 5).accessibilityHidden(true) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainPress(scale: 1) { if entry.isComplete { model.prefetcher.press(item) } })
            if entry.failed != nil, let client = model.client { if metrics.isCompact { IconButton("arrow.clockwise", "Try again", size: 17, box: 44) { Downloads.shared.retry(entry, client: client) } } else { TextOption(title: "Try again", size: metrics.body) { Downloads.shared.retry(entry, client: client) } } }
            if metrics.isCompact { IconButton(entry.isComplete ? "trash" : "xmark", entry.isComplete ? "Remove" : "Cancel", size: 17, box: 44) { Downloads.shared.remove(entry) }.padding(.trailing, -12) }
            else { TextOption(title: entry.isComplete ? "Remove" : "Cancel", size: metrics.body) { Downloads.shared.remove(entry) } }
        }
        .frame(height: 92)
        .onHover { hovering = $0; if entry.isComplete { model.prefetcher.hoverPlay(item, $0) } }
    }

    /// The rest of the show or album follows, as far as it's downloaded.
    private func play(_ item: Item) {
        let all = Downloads.shared.companions(of: item)
        model.playback.play(all, at: all.firstIndex { $0.id == item.id } ?? 0)
    }

    private var waits: Bool { entry.size != nil && Downloads.shared.pauses.contains(.playing) }

    private func line(_ text: String) -> some View { Text(text).font(.ui(metrics.body)).monospacedDigit().foregroundStyle(Theme.soft).lineLimit(1) }

    /// How far it is and how fast it's going. A phone has room for them only one under the other.
    @ViewBuilder private func coming(_ progress: Double, at date: Date) -> some View {
        let share = DownloadWords.share(progress, of: entry.bytes, isAbout: entry.size != nil)
        let speed = Downloads.shared.speed(of: entry, at: date).map { [Format.speed($0.bytes), $0.left.map(Format.left)].compactMap { $0 } } ?? []
        if metrics.isCompact {
            VStack(alignment: .leading, spacing: 1) { line(share); line(speed.isEmpty ? " " : speed.joined(separator: " · ")) }
        } else { line(([share] + speed).joined(separator: " · ")) }
    }

    private func status(_ progress: Double?) -> String {
        if let failed = entry.failed { return failed }
        if progress != nil { return waits ? DownloadWords.afterVideo : DownloadWords.waiting }
        return [entry.item.subtitle, entry.size == nil ? "" : entry.conversion?.name ?? "", Format.bytes(entry.bytes)].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
