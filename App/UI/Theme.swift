import AppKit
import SwiftUI

enum Theme {
    static let background = Color(red: 0.052, green: 0.053, blue: 0.057)
    static let ink = Color(red: 236 / 255, green: 234 / 255, blue: 230 / 255)
    static let soft = ink.opacity(0.64)
    /// Secondary text over artwork, which needs a little more contrast.
    static let softOnArt = ink.opacity(0.78)
    static let darkInk = Color(red: 0.07, green: 0.07, blue: 0.07)
    static let barHeight: CGFloat = 52
    static let radius: CGFloat = 7
}

/// Sizes that grow with the window, so a page reads the same on a laptop and on a large display.
struct Metrics: Equatable {
    var width: CGFloat = 1440
    var height: CGFloat = 900

    private func scaled(_ low: CGFloat, _ share: CGFloat, _ high: CGFloat) -> CGFloat { min(high, max(low, (width * share).rounded())) }
    var margin: CGFloat { scaled(32, 0.036, 88) }
    var gap: CGFloat { scaled(16, 0.015, 30) }
    var poster: CGFloat { scaled(148, 0.126, 270) }
    var square: CGFloat { scaled(148, 0.126, 270) }
    var wide: CGFloat { scaled(300, 0.28, 560) }
    var still: CGFloat { scaled(236, 0.204, 420) }
    var person: CGFloat { (poster * 0.8).rounded() }
    var rowSpacing: CGFloat { scaled(30, 0.031, 58) }
    var body: CGFloat { min(19, max(15, width * 0.0108)) }
    var heading: CGFloat { min(29, max(20, width * 0.016)) }
    var title: CGFloat { min(48, max(30, width * 0.026)) }
    var nav: CGFloat { min(20, max(16, width * 0.0102)) }
    var menu: CGFloat { min(22, max(17, width * 0.0112)) }
    var reading: CGFloat { min(31, max(20, width * 0.0165)) }
}

extension EnvironmentValues {
    @Entry var metrics = Metrics()
    /// The second colour for text, which is stronger over artwork.
    @Entry var softInk = Theme.soft
}

extension Font {
    private nonisolated(unsafe) static let cache = NSCache<NSString, NSFont>()

    /// Instrument Sans at any weight between 400 and 700.
    static func ui(_ size: CGFloat, _ weight: CGFloat = 500) -> Font { Font(nsUI(size, weight) as CTFont) }

    static func nsUI(_ size: CGFloat, _ weight: CGFloat = 500) -> NSFont {
        let key = "\(size)/\(weight)" as NSString
        if let font = cache.object(forKey: key) { return font }
        let weightAxis = 0x7767_6874 // 'wght'
        let descriptor = NSFontDescriptor(fontAttributes: [
            .family: "Instrument Sans",
            NSFontDescriptor.AttributeName(kCTFontVariationAttribute as String): [weightAxis: weight],
        ])
        let font = NSFont(descriptor: descriptor, size: size) ?? .systemFont(ofSize: size, weight: weight >= 600 ? .semibold : .medium)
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
}

extension View {
    /// Keeps a line of text readable over any picture without putting a box behind it.
    func artShadow(_ strength: Double = 0.45) -> some View { shadow(color: .black.opacity(strength), radius: 6, y: 1) }
}

// MARK: - Buttons

struct PlainPress: ButtonStyle {
    var scale: CGFloat = 0.97
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 19
    var box: CGFloat = 40
    var isOn = false
    var weight = Font.Weight.medium
    let action: () -> Void
    @State private var hovering = false

    init(_ symbol: String, _ label: String, size: CGFloat = 19, box: CGFloat = 40, isOn: Bool = false, weight: Font.Weight = .medium, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.size = size
        self.box = box
        self.isOn = isOn
        self.weight = weight
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
                .contentTransition(.symbolEffect(.replace.offUp.byLayer, options: .speed(2)))
                .foregroundStyle(Theme.ink)
                .opacity(hovering || isOn ? 1 : 0.8)
                .artShadow(0.5)
                .frame(width: box, height: box)
        }
        .buttonStyle(PlainPress(scale: 0.93))
        // The checkmark symbol calls itself selected whether it's on or not.
        .accessibilityRemoveTraits(isOn ? [] : .isSelected)
        .onHover { hovering = $0 }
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
            .frame(height: height)
            .background(hovering ? Color.white : Theme.ink, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PlainPress())
        .opacity(isEnabled ? 1 : 0.4)
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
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
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.metrics) private var metrics

    var body: some View {
        Button(action: action) {
            // The heavier copy holds the width, so choosing something doesn't move its neighbours.
            Text(title).font(.ui(size ?? metrics.menu, 660)).opacity(0)
                .overlay { Text(title).font(.ui(size ?? metrics.menu, isOn ? 660 : 550)) }
                .lineLimit(1).fixedSize()
                .foregroundStyle(Theme.ink.opacity(isOn || hovering ? 1 : dim))
                .padding(.horizontal, padding).padding(.vertical, 9)
        }
        .buttonStyle(PlainPress())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// One line that scrolls sideways when it's too long, and fades at whichever end has more.
struct FadingLine<Content: View>: View {
    /// For lines that always overflow, such as thousands of tags, so nothing has to measure them.
    var isLong = false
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

    private var scroller: some View {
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
