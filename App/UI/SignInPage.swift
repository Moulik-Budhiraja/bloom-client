import SwiftUI

struct SignInPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    private struct Server: Equatable { var info: PublicInfo; var url: URL; var others: [URL] }
    @State private var address = ""
    @State private var found: [FoundServer] = []
    @State private var server: Server?
    @State private var users: [User] = []
    @State private var disclaimer: String?
    @State private var name = ""
    @State private var password = ""
    @State private var chosen: User?
    @State private var code: String?
    @State private var canQuickConnect = false
    @State private var isBusy = false
    @State private var failure: String?
    @State private var isBlocked = false
    @State private var quickTask: Task<Void, Never>?
    @State private var permissionTask: Task<Void, Never>?
    @FocusState private var focus: Field?
    @Environment(\.keyboard) private var keyboard

    /// A field that's still fading in can't take the keyboard yet, so this asks until it can.
    private func aim(_ field: Field) {
        Task {
            for _ in 0 ..< 6 where focus != field {
                focus = field
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }
    private enum Field { case address, name, password }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Theme.background
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let server { signIn(server) } else { chooseServer }
                    if let failure { Text(failure).font(.ui(metrics.reading * 0.86, 520)).foregroundStyle(Theme.ink).padding(.top, 24).transition(.opacity) }
                    if failure != nil, isBlocked {
                        TextOption(title: "Open \(Platform.settingsName)", isOn: true) { Platform.open(Platform.networkSettings) }.padding(.leading, -11)
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, minHeight: metrics.height - 120 - keyboard, alignment: keyboard > 0 ? .bottom : .center)
                .padding(.horizontal, metrics.margin).padding(.top, metrics.bar).padding(.bottom, (keyboard > 0 ? 20 : 60) + keyboard)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            #if os(iOS)
            .modifier(SwipedBack(isOn: server != nil || model.accounts.canReturn) { goBack() })
            #endif
            WindowHandle().frame(height: Theme.barHeight)
            if server != nil || model.accounts.canReturn {
                IconButton("chevron.left", "Back", size: 20) { goBack() }.barInsets(metrics, isFullScreen: model.isFullScreen)
            }
        }
        .task { for await item in Discovery.search(for: 6) { withAnimation(.easeOut(duration: 0.2)) { if !found.contains(where: { $0.id == item.id }) { found.append(item) } } } }
        .onAppear { if model.accounts.expired != nil { signInAgain() } else if model.accounts.all.isEmpty || Platform.isMac { aim(.address) } }
        .onChange(of: model.accounts.expired) { signInAgain() }
        .onDisappear { quickTask?.cancel(); permissionTask?.cancel() }
    }

    private func goBack() {
        quickTask?.cancel()
        failure = nil
        if code != nil { withAnimation(.easeOut(duration: 0.2)) { code = nil }; return }
        if chosen != nil { withAnimation(.easeOut(duration: 0.2)) { chosen = nil }; return }
        model.accounts.expired = nil
        if server != nil { withAnimation(.easeOut(duration: 0.2)) { server = nil; users = []; aim(.address) }; return }
        model.accounts.returnToLast()
    }

    // MARK: Choosing a server

    @ViewBuilder private var chooseServer: some View {
        if !model.accounts.all.isEmpty {
            RowTitle("Accounts").padding(.bottom, 10)
            ForEach(model.accounts.all) { account in
                bigLine(account.userName, account.serverName) { model.accounts.open(account) }.contextMenu { Button("Remove") { model.accounts.signOut(account) } }
            }
            Color.clear.frame(height: 44)
        }
        PageTitle(model.accounts.all.isEmpty ? "Connect to your server" : "Add another server").padding(.bottom, 20)
        field("Address", text: $address, focus: .address) { connect(address) }
        HStack(spacing: 16) {
            SolidButton(title: "Connect", isEnabled: !address.trimmingCharacters(in: .whitespaces).isEmpty && !isBusy) { connect(address) }
            if isBusy { Spinner() }
        }
        .padding(.top, 26)
        if !found.isEmpty {
            RowTitle("On your network").padding(.top, 50).padding(.bottom, 10)
            ForEach(found) { item in bigLine(item.name, URL(string: item.address)?.host() ?? item.address) { connect(item.urls, all: true) } }
        }
    }

    private func bigLine(_ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View { SignInLine(title: title, detail: detail, action: action) }

    private func field(_ prompt: String, text: Binding<String>, isSecret: Bool = false, focus target: Field, submit: @escaping () -> Void) -> some View {
        Group {
            if isSecret { SecureField("", text: text, prompt: Text(prompt).foregroundStyle(Theme.ink.opacity(0.32))) } else { TextField("", text: text, prompt: Text(prompt).foregroundStyle(Theme.ink.opacity(0.32))) }
        }
        .textFieldStyle(.plain).font(.ui(min(40, max(28, metrics.width * 0.024)), 600)).foregroundStyle(Theme.ink).tint(Theme.ink).autocorrectionDisabled()
        .focused($focus, equals: target).onSubmit(submit).frame(height: 56).accessibilityLabel(prompt)
        #if os(iOS)
        .textInputAutocapitalization(.never).keyboardType(target == .address ? .URL : .default)
        .textContentType(target == .name ? .username : target == .password ? .password : nil).submitLabel(target == .name ? .next : .go)
        #endif
    }

    /// Goes straight to the password of an account that has to sign in again.
    private func signInAgain() {
        guard let account = model.accounts.expired else { return }
        name = account.userName
        connect([account.serverURL] + (account.otherURLs ?? []), all: true)
    }

    private func connect(_ text: String) { connect(Discovery.candidates(for: text)) }

    /// - Parameter all: Whether every address is known to be this server's, and worth keeping for other networks.
    private func connect(_ candidates: [URL], all: Bool = false) {
        guard !isBusy else { return }
        failure = nil
        isBlocked = false
        isBusy = true
        Task {
            defer { isBusy = false }
            guard !candidates.isEmpty else { return failure = "That isn't an address." }
            do {
                let (info, url) = try await Discovery.reach(candidates)
                let client = JellyfinClient(base: url, version: info.version ?? "10.8.0")
                async let people = try? client.publicUsers()
                async let quick = client.quickConnectEnabled()
                async let brand = try? client.branding()
                users = await people ?? []
                canQuickConnect = await quick
                disclaimer = await brand?.loginDisclaimer
                withAnimation(.easeOut(duration: 0.25)) { server = Server(info: info, url: url, others: all ? candidates.filter { $0 != url } : []) }
                if let account = model.accounts.expired { chosen = users.first { $0.id == account.userID } }
                aim(model.accounts.expired == nil ? .name : .password)
            } catch {
                failure = error.localizedDescription
                isBlocked = (error as? JellyfinError) == .blocked
                if isBlocked { waitForPermission(candidates, all: all) }
            }
        }
    }

    /// Carries on by itself once the system's question has been answered.
    private func waitForPermission(_ candidates: [URL], all: Bool) {
        permissionTask?.cancel()
        permissionTask = Task {
            for _ in 0 ..< 300 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, isBlocked, server == nil else { return }
                do { _ = try await Discovery.reach(candidates) } catch { if (error as? JellyfinError) == .blocked { continue } }
                guard !Task.isCancelled, isBlocked, server == nil else { return }
                return connect(candidates, all: all)
            }
        }
    }

    // MARK: Signing in

    @ViewBuilder private func signIn(_ server: Server) -> some View {
        if let code {
            PageTitle("Quick Connect").padding(.bottom, 14)
            Text("Enter this code in Jellyfin on a device where you're already signed in.").font(.ui(metrics.reading * 0.86, 480)).foregroundStyle(Theme.soft)
            Text(code).font(.ui(metrics.isCompact ? 68 : 84, 660)).monospacedDigit().tracking(metrics.isCompact ? 5 : 8).foregroundStyle(Theme.ink).textSelection(.enabled).padding(.vertical, 26)
            Spinner()
        } else {
            PageTitle(server.info.serverName ?? "Sign in").padding(.bottom, 26)
            if !users.isEmpty, chosen == nil {
                Flow(spacing: 26) { ForEach(users) { user in UserTile(user: user, client: JellyfinClient(base: server.url, version: server.info.version ?? "10.8.0")) { choose(user, server) } } }.padding(.bottom, 40)
            }
            if chosen == nil { field("Name", text: $name, focus: .name) { focus = .password } } else { Text(chosen?.name ?? "").font(.ui(min(40, max(28, metrics.width * 0.024)), 600)).foregroundStyle(Theme.ink).frame(height: 56) }
            field("Password", text: $password, isSecret: true, focus: .password) { signIn(server, name: chosen?.name ?? name, password: password) }
            HStack(spacing: 16) {
                SolidButton(title: "Sign in", isEnabled: !(chosen?.name ?? name).isEmpty && !isBusy) { signIn(server, name: chosen?.name ?? name, password: password) }
                if canQuickConnect { TextOption(title: "Use Quick Connect") { quickConnect(server) } }
                if isBusy { Spinner() }
            }
            .padding(.top, 26)
            if let disclaimer, !disclaimer.isEmpty { Text(disclaimer).font(.ui(metrics.body)).foregroundStyle(Theme.soft).padding(.top, 34) }
        }
    }

    private func choose(_ user: User, _ server: Server) {
        failure = nil
        if user.hasPassword == false { return signIn(server, name: user.name ?? "", password: "") }
        withAnimation(.easeOut(duration: 0.2)) { chosen = user }
        password = ""
        aim(.password)
    }

    private func signIn(_ server: Server, name: String, password: String) {
        guard !name.isEmpty, !isBusy else { return }
        failure = nil
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let result = try await JellyfinClient(base: server.url, version: server.info.version ?? "10.8.0").signIn(name: name, password: password)
                await finish(result, server)
            } catch JellyfinError.unauthorized { failure = "That name and password don't match." } catch { failure = error.localizedDescription }
        }
    }

    private func finish(_ result: AuthResult, _ server: Server) async {
        focus = nil
        model.accounts.add(result, info: server.info, url: server.url, others: server.others)
    }

    private func quickConnect(_ server: Server) {
        failure = nil
        quickTask = Task {
            let client = JellyfinClient(base: server.url, version: server.info.version ?? "10.8.0")
            do {
                let start = try await client.startQuickConnect()
                guard let secret = start.secret, let shown = start.code else { throw JellyfinError.badResponse }
                withAnimation(.easeOut(duration: 0.2)) { code = shown }
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(2))
                    if try await client.quickConnectState(secret: secret).authenticated == true {
                        await finish(try await client.signIn(quickConnectSecret: secret), server)
                        return
                    }
                }
            } catch is CancellationError {
            } catch {
                withAnimation(.easeOut(duration: 0.2)) { code = nil }
                failure = "Quick Connect didn't finish. Try again."
            }
        }
    }
}

private struct SignInLine: View {
    @Environment(\.metrics) private var metrics
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(title).font(.ui(metrics.reading * 0.95, 600)).foregroundStyle(Theme.ink.opacity(hovering ? 1 : 0.86))
                Text(detail).font(.ui(metrics.body)).foregroundStyle(Theme.soft)
                Spacer(minLength: 0)
            }
            .frame(height: 46)
        }
        .buttonStyle(PlainPress(scale: 0.99)).onHover { hovering = $0 }
    }
}

private struct UserTile: View {
    let user: User
    let client: JellyfinClient
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Avatar(name: user.name ?? "", url: client.userImageURL(user), size: 92).scaleEffect(hovering ? 1.05 : 1).animation(.spring(response: 0.3, dampingFraction: 0.8), value: hovering)
                Text(user.name ?? "").font(.ui(17, 580)).foregroundStyle(Theme.ink).lineLimit(1)
            }
            .frame(width: 104)
        }
        .buttonStyle(PlainPress()).onHover { hovering = $0 }
    }
}

struct Avatar: View {
    let name: String
    let url: URL?
    let size: CGFloat
    var body: some View {
        ZStack {
            Self.color(name)
            Text(name.prefix(1).uppercased()).font(.ui(size * 0.46, 650)).foregroundStyle(.white)
            if let url { Picture(url: url) }
        }
        .frame(width: size, height: size).clipShape(Circle())
    }

    /// The same muted colour for the same name every time.
    static func color(_ name: String) -> Color {
        let colors = [Color(red: 0.71, green: 0.4, blue: 0.29), Color(red: 0.33, green: 0.48, blue: 0.42), Color(red: 0.35, green: 0.42, blue: 0.6), Color(red: 0.55, green: 0.38, blue: 0.52), Color(red: 0.6, green: 0.5, blue: 0.28)]
        return colors[name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % colors.count]
    }
}

/// Stands between a locked account and its library.
struct PasscodePage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let account: Account
    @State private var text = ""
    @State private var failed = false
    @FocusState private var focused: Bool
    @Environment(\.keyboard) private var keyboard

    var body: some View {
        ZStack {
            Theme.background
            VStack(spacing: 20) {
                Avatar(name: account.userName, url: nil, size: 104)
                Text(account.userName).font(.ui(metrics.heading, 640)).foregroundStyle(Theme.ink)
                SecureField("", text: $text, prompt: Text("Passcode").foregroundStyle(Theme.ink.opacity(0.32)))
                    .textFieldStyle(.plain).multilineTextAlignment(.center).font(.ui(30, 600)).foregroundStyle(Theme.ink).tint(Theme.ink).frame(width: 340).focused($focused)
                    .onSubmit { failed = !model.accounts.unlock(text); if failed { text = ""; Task { focused = true } } }
                Text(failed ? "That isn't the passcode." : " ").font(.ui(metrics.body)).foregroundStyle(Theme.softOnArt)
                TextOption(title: "Use another account") { model.accounts.showSignIn() }
            }
            .padding(.bottom, keyboard)
            WindowHandle().frame(height: Theme.barHeight).frame(maxHeight: .infinity, alignment: .top)
        }
        .focusesOnArrival($focused)
    }
}
