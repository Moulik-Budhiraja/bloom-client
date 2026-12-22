import SwiftUI

/// How far a page has scrolled under its own bar.
@MainActor @Observable
final class PageGlass { var amount = 0.0 }

/// A page with the bar that belongs to it, so that both move together.
struct PhonePage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    let page: Page
    @State private var glass = PageGlass()

    init(page: Page, isRoot: Bool) { self.page = page; _isRoot = State(initialValue: isRoot) }

    /// Where it's opened from doesn't change while the page lives, so it's worked out once and holds while the page slides away.
    @State private var isRoot: Bool
    private var isImmersive: Bool { switch page.route { case .detail, .nowPlaying: true; default: false } }
    private var isTop: Bool { model.page.id == page.id }

    private var title: String? {
        switch page.route {
        case .home: "Home"
        case .downloads: "Downloads"
        case .settings: "Settings"
        default: nil
        }
    }
    private var isPlace: Bool { if isRoot { switch page.route { case .library, .liveTV, .favorites: true; default: false } } else { false } }

    var body: some View {
        let isSelecting = isTop && !model.selection.isEmpty
        ZStack(alignment: .top) {
            PageView(page: page).environment(\.pageGlass, glass).environment(\.barHasTitle, isPlace || title != nil)
            ClockShade(isOn: isImmersive && isTop && model.hasBrightArt)
            BarGlass().opacity(isSelecting && isImmersive ? 1 : isImmersive ? 0 : glass.amount)
            HStack(spacing: 6) {
                if isSelecting { SelectionLine() }
                else {
                    if !isRoot {
                        IconButton("chevron.left", "Back", size: 20, box: 44) { model.back() }.padding(.leading, -13)
                    }
                    if isPlace { places }
                    else if page.route == .home, let menu = isTop ? model.barMenu : nil {
                        FadingLine { BarMenuLine(menu: menu) }.padding(.leading, menu == .account ? -11 : 0).transition(.opacity.combined(with: .offset(x: 14)))
                        Spacer(minLength: 0)
                        IconButton("xmark", "Close", size: 17, box: 40) { model.closeBarMenu() }.padding(.trailing, -10)
                    } else {
                        if let title { Text(title).font(.ui(isRoot ? 28 : 24, 650)).tracking(-0.4).foregroundStyle(Theme.ink).transition(.opacity).accessibilityAddTraits(.isHeader) }
                        Spacer(minLength: 0)
                        if page.route == .home { BarIcons(showsSearch: false).transition(.opacity) }
                    }
                }
            }
            .padding(.horizontal, metrics.margin)
            .frame(height: Theme.barHeight).touchRow().padding(.top, metrics.safe.top)
            .accessibilityHidden(!isTop)
        }
    }

    private var places: some View {
        ScrollViewReader { reader in
            FadingLine {
                HStack(spacing: 0) {
                    ForEach(model.visibleLibraries) { library in place(library.title, AppModel.place(library)) }
                    place("Favorites", .favorites)
                }
            }
            .padding(.leading, -11).padding(.trailing, -metrics.margin)
            .onAppear { reader.scrollTo(Self.name(page.route), anchor: .center) }
            .onChange(of: metrics.width) { _, _ in reader.scrollTo(Self.name(page.route), anchor: .center) }
        }
    }

    private func place(_ title: String, _ route: Route) -> some View {
        TextOption(title: title, isOn: model.tab == .library && model.isAt(route), size: 25, dim: 0.42) { model.jump(to: route) }.id(Self.name(route))
    }

    private static func name(_ route: Route) -> String { switch route { case let .library(item), let .liveTV(item): item.id; default: "favorites" } }
}

/// The clock and the battery are always white, so bright art gets a little shade behind them.
struct ClockShade: View {
    @Environment(\.metrics) private var metrics
    let isOn: Bool
    var body: some View {
        LinearGradient(gradient: .eased(.black, from: 0.7, to: 0), startPoint: .top, endPoint: .bottom).frame(height: metrics.bar + 50)
            .opacity(isOn ? 1 : 0).animation(.easeOut(duration: 0.25), value: isOn).allowsHitTesting(false)
    }
}

/// The places of the phone app, under the thumb.
struct TabBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    static let height: CGFloat = 52

    var body: some View {
        let isHidden = model.isImmersive
        HStack(spacing: 0) {
            item(.home, "Home", "house.fill")
            item(.library, "Library", "square.stack.fill")
            item(.search, "Search", "magnifyingglass")
            item(.downloads, "Downloads", "arrow.down.circle.fill")
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height).touchRow().padding(.bottom, metrics.safe.bottom)
        .background(alignment: .bottom) {
            Rectangle().fill(Material.ultraThin).overlay(.black.opacity(0.28))
                .mask(LinearGradient(gradient: .eased(.black, from: 0, to: 1), startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.42)))
                .frame(height: Self.height + metrics.safe.bottom + 40).allowsHitTesting(false)
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .opacity(isHidden ? 0 : 1).allowsHitTesting(!isHidden)
        .animation(.easeOut(duration: 0.22), value: isHidden)
    }

    private func item(_ tab: Tab, _ title: String, _ symbol: String) -> some View {
        let isOn = model.tab == tab
        return Button { model.select(tab) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 20, weight: .medium)).frame(height: 24).accessibilityHidden(true)
                    .overlay(alignment: .topTrailing) { if tab == .downloads, Downloads.shared.isBusy { Circle().fill(Theme.ink).frame(width: 8, height: 8).offset(x: 6, y: -2) } }
                Text(title).font(.ui(12, 600))
            }
            .foregroundStyle(Theme.ink.opacity(isOn ? 1 : 0.6))
            .frame(maxWidth: .infinity).frame(height: Self.height)
        }
        .buttonStyle(PlainPress(scale: 0.94))
        .accessibilityLabel(title).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Dragging from the left edge pulls the page away.
struct EdgeSwipe: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let move: (CGFloat) -> Void
    let finish: (Bool) -> Void

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let gesture = UIScreenEdgePanGestureRecognizer()
        gesture.edges = .left
        gesture.delegate = context.coordinator
        return gesture
    }

    func updateUIGestureRecognizer(_ gesture: UIScreenEdgePanGestureRecognizer, context _: Context) { gesture.isEnabled = isEnabled || gesture.state == .changed }

    func handleUIGestureRecognizerAction(_ gesture: UIScreenEdgePanGestureRecognizer, context _: Context) {
        let x = max(0, gesture.translation(in: gesture.view).x), width = gesture.view?.bounds.width ?? 400
        switch gesture.state {
        case .changed: move(x)
        case .ended: finish(x + gesture.velocity(in: gesture.view).x * 0.2 > width * 0.45)
        case .cancelled, .failed: finish(false)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }
    }
}

// MARK: - The keyboard

extension View {
    /// Tells everything inside how much of the screen the keyboard covers.
    func readsKeyboard() -> some View { modifier(KeyboardReader()) }
}

private struct KeyboardReader: ViewModifier {
    @State private var height: CGFloat = 0
    func body(content: Content) -> some View {
        content.environment(\.keyboard, height)
            // The second one is for a hardware keyboard's bar growing into the whole keyboard, which starts by hiding the bar.
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification).merge(with: NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification))) { note in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let covered = Self.covered(by: frame)
                if covered != height { withAnimation(.easeOut(duration: 0.25)) { height = covered } }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in withAnimation(.easeOut(duration: 0.25)) { height = 0 } }
    }

    /// How much of the app's own window that is, which may be smaller than the screen on an iPad.
    private static func covered(by keyboard: CGRect) -> CGFloat {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return 0 }
        let bottom = window.convert(window.bounds, to: window.screen.coordinateSpace).maxY
        return keyboard.minY >= window.screen.bounds.height || keyboard.height == 0 ? 0 : max(0, bottom - keyboard.minY)
    }
}

extension EnvironmentValues { @Entry var pageGlass: PageGlass? }
