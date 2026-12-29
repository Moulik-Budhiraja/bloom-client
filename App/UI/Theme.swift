import SwiftUI

enum Theme {
    static let background = Color(red: 0.052, green: 0.053, blue: 0.057)
    static let ink = Color(red: 236 / 255, green: 234 / 255, blue: 230 / 255)
    static let soft = ink.opacity(0.64)
    /// Secondary text over artwork, which needs a little more contrast.
    static let softOnArt = ink.opacity(0.78)
    static let darkInk = Color(red: 0.07, green: 0.07, blue: 0.07)
    static let recording = Color(red: 0.86, green: 0.25, blue: 0.22)
    static let barHeight: CGFloat = 52
    static let radius: CGFloat = 7
}

/// Sizes that grow with the window, so a page reads the same on a laptop and on a large display.
struct Metrics: Equatable {
    var width: CGFloat = 1440
    var height: CGFloat = 900
    /// What the camera, the clock and the home indicator take from the screen. Nothing on a Mac, whose window we fill.
    var safe = EdgeInsets()
    /// What people chose in the settings, where 1 is the usual size.
    var cards: CGFloat = 1
    var text: CGFloat = 1

    /// A phone, or an iPad app squeezed to a phone's width.
    var isCompact: Bool {
        #if os(macOS)
        false
        #else
        width < 640
        #endif
    }

    private func scaled(_ low: CGFloat, _ share: CGFloat, _ high: CGFloat) -> CGFloat { min(high, max(low, (width * share).rounded())) }
    /// Taller than wide, where a film's art fills the top and the text goes under it.
    var isTall: Bool { height > width * 1.05 && !Platform.isMac }
    /// The height of the bar at the top of a page, with whatever the system shows above it.
    var bar: CGFloat { Theme.barHeight + safe.top }
    /// Where the first thing on a page starts.
    var top: CGFloat { bar + (isCompact ? 14 : 34) }
    var margin: CGFloat { isCompact ? 20 : max(scaled(32, 0.036, 88), safe.leading, safe.trailing) }
    var gap: CGFloat { isCompact ? 14 : scaled(16, 0.015, 30) }
    var poster: CGFloat { ((isCompact ? 124 : scaled(148, 0.126, 270)) * cards).rounded() }
    var square: CGFloat { ((isCompact ? 160 : scaled(148, 0.126, 270)) * cards).rounded() }
    var wide: CGFloat { min(width - 2 * margin, (isCompact ? min(320, width * 0.73) : scaled(300, 0.28, 560)) * cards).rounded() }
    var still: CGFloat { min(width - 2 * margin, (isCompact ? 216 : scaled(236, 0.204, 420)) * cards).rounded() }
    var person: CGFloat { isCompact ? 112 : (poster * 0.8).rounded() }
    var rowSpacing: CGFloat { scaled(30, 0.031, 58) }
    #if os(macOS)
    private var smallest: CGFloat { 15 }
    #else
    private var smallest: CGFloat { 16 }
    #endif
    var body: CGFloat { text * min(19, max(smallest, width * 0.0108)) }
    var heading: CGFloat { text * min(29, max(smallest + 5, width * 0.016)) }
    var title: CGFloat { text * min(48, max(30, width * 0.026)) }
    var nav: CGFloat { text * min(20, max(smallest + 1, width * 0.0102)) }
    var menu: CGFloat { text * min(22, max(17, width * 0.0112)) }
    var reading: CGFloat { text * (isCompact ? 18 : min(31, max(20, width * 0.0165))) }
}

extension EnvironmentValues {
    @Entry var metrics = Metrics()
    /// The second colour for text, which is stronger over artwork.
    @Entry var softInk = Theme.soft
    /// How much of the screen the keyboard covers.
    @Entry var keyboard: CGFloat = 0
    /// Whether the bar over the page already says what the page is.
    @Entry var barHasTitle = false
}

extension Font {
    private nonisolated(unsafe) static let cache = NSCache<NSString, PlatformFont>()

    /// Instrument Sans at any weight between 400 and 700.
    static func ui(_ size: CGFloat, _ weight: CGFloat = 500) -> Font { Font(platformUI(size, weight) as CTFont) }

    static func platformUI(_ size: CGFloat, _ weight: CGFloat = 500) -> PlatformFont {
        let key = "\(size)/\(weight)" as NSString
        if let font = cache.object(forKey: key) { return font }
        let weightAxis = 0x7767_6874 // 'wght'
        let descriptor = PlatformFontDescriptor(fontAttributes: [
            .family: "Instrument Sans",
            PlatformFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [weightAxis: weight],
        ])
        #if os(macOS)
        let made = NSFont(descriptor: descriptor, size: size)
        #else
        let made: UIFont? = UIFont(descriptor: descriptor, size: size)
        #endif
        let font = made ?? .systemFont(ofSize: size, weight: weight >= 600 ? .semibold : .medium)
        cache.setObject(font, forKey: key)
        return font
    }
}

/// A gradient that eases at both ends, so that no edge shows where it starts or stops.
extension Gradient {
    static func eased(_ color: Color, from start: Double, to end: Double, steps: Int = 12) -> Gradient {
        Gradient(stops: (0 ... steps).map { step in
            let t = Double(step) / Double(steps)
            let eased = t * t * t * (t * (t * 6 - 15) + 10)
            return Stop(color: color.opacity(start + (end - start) * eased), location: t)
        })
    }

    /// Comes up to a colour over the first part, and goes away again over the last.
    static func band(_ color: Color, rising: Double, falling: Double) -> Gradient {
        let up = eased(color, from: 0, to: 1).stops.map { Stop(color: $0.color, location: $0.location * rising) }
        guard falling > 0 else { return Gradient(stops: up) }
        return Gradient(stops: up + eased(color, from: 1, to: 0).stops.map { Stop(color: $0.color, location: 1 - falling + $0.location * falling) })
    }
}

extension View {
    /// Places the bar of a page that fills the window: beside the window's buttons on a Mac, below the clock on a phone.
    func barInsets(_ metrics: Metrics, isFullScreen: Bool) -> some View {
        #if os(macOS)
        padding(.leading, isFullScreen ? 24 : 84).padding(.trailing, 24).frame(height: Theme.barHeight).background(WindowHandle())
        #else
        padding(.leading, metrics.margin - 12).padding(.trailing, metrics.margin - 10).frame(height: Theme.barHeight).touchRow().padding(.top, metrics.safe.top)
        #endif
    }

    /// For a row of buttons that lies over scrolling pages or video. Under a finger, a row without a shape of its own lets go of
    /// its last button, and the tap goes to what's behind. On the Mac the empty part of a row has to stay free for moving the window.
    @ViewBuilder func touchRow() -> some View {
        #if os(iOS)
        accessibilityElement(children: .contain).contentShape(Rectangle())
        #else
        self
        #endif
    }

    /// Keeps a line of text readable over any picture without putting a box behind it.
    func artShadow(_ strength: Double = 0.45) -> some View { shadow(color: .black.opacity(strength), radius: 6, y: 1) }
}

// MARK: - Buttons

struct PlainPress: ButtonStyle {
    var scale: CGFloat = 0.97
    var pressed: (() -> Void)?
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, isPressed in if isPressed { pressed?() } }
    }
}

/// An icon the way every button shows it.
struct IconFace: View {
    let symbol: String
    var size: CGFloat = 19
    var box: CGFloat = 40
    var weight = Font.Weight.medium
    let isBright: Bool

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: weight))
            .contentTransition(.symbolEffect(.replace.offUp.byLayer, options: .speed(2)))
            .foregroundStyle(Theme.ink)
            .opacity(isBright ? 1 : 0.8)
            .artShadow(0.5)
            .frame(width: box, height: box)
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 19
    var box: CGFloat = 40
    var isOn = false
    var weight = Font.Weight.medium
    var hovered: ((Bool) -> Void)?
    var pressed: (() -> Void)?
    let action: () -> Void
    @State private var hovering = false

    init(_ symbol: String, _ label: String, size: CGFloat = 19, box: CGFloat = 40, isOn: Bool = false, weight: Font.Weight = .medium, hovered: ((Bool) -> Void)? = nil, pressed: (() -> Void)? = nil, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.size = size
        self.box = box
        self.isOn = isOn
        self.weight = weight
        self.hovered = hovered
        self.pressed = pressed
        self.action = action
    }

    var body: some View {
        Button(action: action) { IconFace(symbol: symbol, size: size, box: box, weight: weight, isBright: hovering || isOn) }
            .buttonStyle(PlainPress(scale: 0.93, pressed: pressed))
            // The checkmark symbol calls itself selected whether it's on or not.
            .accessibilityRemoveTraits(isOn ? [] : .isSelected)
            .onHover { hovering = $0; hovered?($0) }
            .animation(.easeOut(duration: 0.18), value: hovering)
            .help(label)
            .accessibilityLabel(label)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The one solid button: the main thing to do on a page.
struct SolidButton: View {
    let title: String
    var symbol: String?
    var isEnabled = true
    /// Runs from one margin to the other.
    var isWide = false
    var hovered: ((Bool) -> Void)?
    var pressed: (() -> Void)?
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.metrics) private var metrics

    var body: some View {
        let height = min(66, max(50, metrics.width * 0.033)), text = min(23, max(17, metrics.width * 0.012))
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol { Image(systemName: symbol).font(.system(size: text * 0.95, weight: .semibold)) }
                Text(title).font(.ui(text, 640)).lineLimit(1)
            }
            .foregroundStyle(Theme.darkInk)
            .padding(.leading, symbol == nil ? 26 : 22).padding(.trailing, 26)
            .frame(maxWidth: isWide ? .infinity : nil).frame(height: isWide ? 54 : height)
            .background(hovering ? Color.white : Theme.ink, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PlainPress(pressed: pressed))
        .opacity(isEnabled ? 1 : 0.4)
        .disabled(!isEnabled)
        .onHover { hovering = $0; hovered?($0) }
        .animation(.easeOut(duration: 0.18), value: hovering)
    }
}

/// Leads back out of a line of options that opened from another.
struct BackOption: View {
    let title: String
    let size: CGFloat
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) { Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)); Text(title) }
                .font(.ui(size, 550)).foregroundStyle(Theme.softOnArt).padding(.horizontal, 11).padding(.vertical, 9).fixedSize()
        }
        .buttonStyle(PlainPress())
    }
}

/// A choice written as text. Chosen ones are brighter and heavier; nothing is boxed.
struct TextOption: View {
    let title: String
    var isOn = false
    var size: CGFloat?
    var dim = 0.68
    var padding: CGFloat = 11
    var hovered: ((Bool) -> Void)?
    var pressed: (() -> Void)?
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.metrics) private var metrics

    var body: some View {
        Button(action: action) {
            // The heavier copy holds the width, so choosing something doesn't move its neighbours.
            Text(title).font(.ui(size ?? metrics.menu, 660)).opacity(0)
                .overlay { Text(title).font(.ui(size ?? metrics.menu, isOn ? 660 : 550)) }
                .lineLimit(1).fixedSize()
                .foregroundStyle(Theme.ink)
                // Only the brightness. Anything more would have the word fly along when what's around it moves.
                .animation(.easeOut(duration: 0.15)) { $0.opacity(isOn || hovering ? 1 : dim) }
                .padding(.horizontal, padding).padding(.vertical, 9)
        }
        .buttonStyle(PlainPress(pressed: pressed))
        .onHover { hovering = $0; hovered?($0) }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A number between a minus and a plus. Reset is always there, so that the plus doesn't move from under the pointer after its first click.
struct StepperLine: View {
    @Environment(\.metrics) private var metrics
    let name: String
    let text: String
    var less = "smaller", more = "larger"
    var canLess = true, canMore = true
    let isUsual: Bool
    let step: (Double) -> Void
    let reset: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            IconButton("minus", "\(name) \(less)", size: 17, box: 42) { step(-1) }.opacity(canLess ? 1 : 0.3).disabled(!canLess)
            Text(text).font(.ui(metrics.menu, 620)).monospacedDigit().foregroundStyle(Theme.ink).frame(width: 92 * metrics.text).accessibilityLabel("\(name) \(text)")
            IconButton("plus", "\(name) \(more)", size: 17, box: 42) { step(1) }.opacity(canMore ? 1 : 0.3).disabled(!canMore)
            TextOption(title: "Reset", action: reset).opacity(isUsual ? 0 : 1).disabled(isUsual).accessibilityHidden(isUsual)
        }
        .buttonRepeatBehavior(.enabled)
    }
}

/// Steps through the percentages of a setting.
struct PercentStepper: View {
    @Environment(AppModel.self) private var model
    let name: String
    let path: WritableKeyPath<Settings, Double>
    let range: ClosedRange<Double>
    let by: Double
    var less = "smaller", more = "larger"

    var body: some View {
        let value = model.preferences.settings[keyPath: path], usual = Settings()[keyPath: path]
        StepperLine(name: name, text: "\(Int(value.rounded()))%", less: less, more: more, canLess: value > range.lowerBound, canMore: value < range.upperBound, isUsual: value == usual) { direction in
            // Lands on whole steps, wherever an older choice left it.
            let next = direction > 0 ? (floor(value / by) + 1) * by : (ceil(value / by) - 1) * by
            model.preferences.settings[keyPath: path] = min(range.upperBound, max(range.lowerBound, next))
        } reset: { model.preferences.settings[keyPath: path] = usual }
    }
}

/// The parts of a page. On a narrow screen the chosen one is brought into view.
struct TabLine<Tab: RawRepresentable<String> & CaseIterable & Hashable>: View where Tab.AllCases: RandomAccessCollection {
    @Environment(\.metrics) private var metrics
    @Binding var tab: Tab
    var body: some View {
        ScrollViewReader { reader in
            FadingLine {
                HStack(spacing: 0) {
                    ForEach(Tab.allCases, id: \.self) { item in TextOption(title: item.rawValue, isOn: tab == item, size: metrics.nav) { withAnimation(Motion.arrive) { tab = item } }.id(item) }
                }
            }
            .onAppear { reader.scrollTo(tab, anchor: .center) }
            .onChange(of: tab) { _, new in withAnimation(.easeOut(duration: 0.25)) { reader.scrollTo(new, anchor: .center) } }
        }
    }
}

#if os(iOS)
/// Rows that scroll when there are too many, fading where they go on.
struct FadingColumn<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var edges = Edges(above: false, below: true)

    private struct Edges: Equatable { var above: Bool, below: Bool }

    var body: some View {
        ScrollView(.vertical) { content }
            .scrollIndicators(.never)
            .onScrollGeometryChange(for: Edges.self) { geometry in
                Edges(above: geometry.contentOffset.y > 2, below: geometry.contentOffset.y + geometry.containerSize.height < geometry.contentSize.height - 2)
            } action: { _, new in edges = new }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [edges.above ? .clear : .black, .black], startPoint: .top, endPoint: .bottom).frame(height: 36)
                    Color.black
                    LinearGradient(colors: [.black, edges.below ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: 36)
                }
            }
    }
}
#endif

/// One line that scrolls sideways when it's too long, and fades at whichever end has more.
struct FadingLine<Content: View>: View {
    /// For lines that always overflow, such as thousands of tags, so nothing has to measure them.
    var isLong = false
    var selected: Int? = nil
    @ViewBuilder var content: Content
    @State private var edges = (left: false, right: false)

    private struct Edges: Equatable { var left: Bool, right: Bool }

    var body: some View {
        if isLong { scroller } else {
            ViewThatFits(in: .horizontal) {
                content
                scroller
            }
        }
    }

    @ViewBuilder private var scroller: some View {
        if let selected {
            ScrollViewReader { reader in
                line.onAppear { reader.scrollTo(selected, anchor: .center) }
                    .onChange(of: selected) { _, new in reader.scrollTo(new, anchor: .center) }
            }
        } else { line }
    }

    private var line: some View {
        ScrollView(.horizontal) { content }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Edges.self) { geometry in
                Edges(left: geometry.contentOffset.x > 2, right: geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 2)
            } action: { _, new in edges = (new.left, new.right) }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [edges.left ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing).frame(width: 40)
                    Color.black
                    LinearGradient(colors: [.black, edges.right ? .clear : .black], startPoint: .leading, endPoint: .trailing).frame(width: 40)
                }
            }
    }
}

/// Labels beside their lines of options. On a phone each label goes above its line, which then has the whole width.
struct Lines<Content: View>: View {
    @Environment(\.metrics) private var metrics
    var spacing: CGFloat = 2
    @ViewBuilder var content: Content
    var body: some View {
        if metrics.isCompact { VStack(alignment: .leading, spacing: 8) { content } } else { Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: spacing) { content } }
    }
}

struct LabelledRow<Content: View>: View {
    @Environment(\.metrics) private var metrics
    let title: String
    let tint: Color
    @ViewBuilder var content: Content
    var body: some View {
        if metrics.isCompact {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.ui(metrics.body, 550)).foregroundStyle(tint)
                content.padding(.leading, -11).padding(.trailing, -metrics.margin)
            }
        } else {
            GridRow {
                Text(title).font(.ui(metrics.menu, 550)).foregroundStyle(tint).fixedSize()
                content
            }
        }
    }
}

struct Spinner: View {
    var size: CGFloat = 26
    @State private var turning = false
    var body: some View {
        Circle().trim(from: 0, to: 0.72)
            .stroke(Theme.ink.opacity(0.85), style: StrokeStyle(lineWidth: max(2, size / 11), lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
            .accessibilityLabel("Loading")
    }
}
