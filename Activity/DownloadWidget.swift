import ActivityKit
import ImageIO
import SwiftUI
import WidgetKit

@main
struct DownloadWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadStatus.self) { context in
            Card(state: context.state, isOld: context.isStale)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(ink)
                .widgetURL(DownloadStatus.link)
        } dynamicIsland: { context in
            let state = context.state, isLate = state.isLate(isOld: context.isStale)
            // The system cuts off what's in the round corners.
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Thumbnail(state: state, width: 92, height: 52, radius: 8).padding(.leading, 8).padding(.top, 2) }
                DynamicIslandExpandedRegion(.trailing) { TimeLeft(state: state, isLate: isLate).frame(height: 52).padding(.trailing, 8).padding(.top, 2) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(state.title).font(text(17, .semibold)).foregroundStyle(ink)
                        Text(state.detail(isOld: context.isStale)).font(text(15, .medium)).foregroundStyle(ink.opacity(0.7))
                        if !isLate { Bar(state: state).padding(.top, 10) }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                    .accessibilityElement(children: .combine)
                }
            } compactLeading: {
                Thumbnail(state: state, width: 40, height: 23, radius: 6)
            } compactTrailing: {
                Ring(state: state, isLate: isLate)
            } minimal: {
                Ring(state: state, isLate: isLate, symbol: "arrow.down")
            }
            .keylineTint(ink)
            .widgetURL(DownloadStatus.link)
        }
    }
}

private let ink = Color(red: 236 / 255, green: 234 / 255, blue: 230 / 255)

private func text(_ size: CGFloat, _ weight: Font.Weight) -> Font { .custom("Instrument Sans", fixedSize: size).weight(weight) }

/// One of the title's pictures, no bigger than it's shown: this wide, and only as much from its top as there's room for.
/// The system leaves out any with many more pixels than its place on the screen has.
private func picture(_ name: String?, _ width: CGFloat, _ height: CGFloat? = nil, scale: CGFloat) -> Image? {
    guard let data = name.flatMap(DownloadPictures.read), let source = CGImageSourceCreateWithData(data as CFData, nil),
          let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let wide = size[kCGImagePropertyPixelWidth] as? CGFloat, let high = size[kCGImagePropertyPixelHeight] as? CGFloat,
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: width * scale * max(1, high / wide)] as CFDictionary) else { return nil }
    let shown = height.flatMap { image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: Int(CGFloat(image.width) * $0 / width))) }
    return Image(decorative: shown ?? image, scale: scale)
}

/// On the Lock Screen, and in StandBy, where it fills the whole screen: the title over its own picture, and how far it is.
private struct Card: View {
    @Environment(\.isActivityFullscreen) private var isWhole
    @Environment(\.isLuminanceReduced) private var isDim
    @Environment(\.displayScale) private var scale
    let state: DownloadStatus.ContentState
    let isOld: Bool

    var body: some View {
        let art = picture(state.art, 424, isWhole ? 190 : 148, scale: scale), isLate = state.isLate(isOld: isOld)
        VStack(alignment: .leading, spacing: 0) {
            if art != nil { Spacer(minLength: 0) }
            name
            if state.share != nil, !isLate { Bar(state: state).padding(.top, 12) }
            HStack(spacing: 12) {
                Text(state.detail(isOld: isOld)).font(text(15, .medium)).foregroundStyle(ink.opacity(0.8)).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                TimeLeft(state: state, isLate: isLate).layoutPriority(1)
            }
            .lineLimit(1)
            .padding(.top, 8)
        }
        .padding(isWhole ? 28 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: art == nil || isWhole ? nil : 148)
        .background {
            if let art {
                Color.black.overlay(alignment: .top) { art.resizable().aspectRatio(contentMode: .fill) }
                    .opacity(isDim ? 0.5 : 1)
                    .overlay { LinearGradient(stops: shade, startPoint: .top, endPoint: .bottom) }
                    .clipped()
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Dark enough for the words on any picture, and gone at the top.
    private var shade: [Gradient.Stop] { [(0, 0.08), (0.22, 0.14), (0.5, 0.46), (0.76, 0.8), (1, 0.9)].map { .init(color: .black.opacity($0.1), location: $0.0) } }

    @ViewBuilder private var name: some View {
        if let logo = picture(state.logo, 190, scale: scale) { logo.resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 190, maxHeight: 44, alignment: .bottomLeading).accessibilityLabel(state.title) }
        else { Text(state.title).font(text(26, .semibold)).tracking(-0.8).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.7) }
    }
}

/// Goes down by itself while the app is asleep.
private struct TimeLeft: View {
    @Environment(\.isLuminanceReduced) private var isDim
    let state: DownloadStatus.ContentState
    let isLate: Bool

    var body: some View {
        if let ends = state.ends, !isLate {
            Group {
                // The dimmed screen has dashes for any time that goes down.
                if isDim { Text("Done at \(ends.formatted(date: .omitted, time: .shortened))") }
                else {
                    // A time that goes down takes all the room there is, so it gets what it needs at most.
                    Text(widest(ends)).hidden().overlay {
                        // The last minute counts as one. Some kinds of English have "12 mins", and the app says "12 min".
                        Text("\(Text(.dateRange(endingAt: ends + 59), format: .components(style: .abbreviated, fields: [.hour, .minute]))) left")
                            .environment(\.locale, Locale(identifier: "en"))
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.leading, -4)
                    }
                }
            }
            .font(text(15, .semibold)).monospacedDigit().foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func widest(_ ends: Date) -> String {
        let minutes = Int(max(0, ends.timeIntervalSinceNow) + 59) / 60
        return minutes < 60 ? "\(minutes) min left" : "\(minutes / 60) hr, 59 min left"
    }
}

private struct Bar: View {
    let state: DownloadStatus.ContentState

    var body: some View {
        if let began = state.began, let ends = state.ends, began < ends {
            ProgressView(timerInterval: began ... ends, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() }).progressViewStyle(.linear).tint(ink)
        } else if let share = state.share { ProgressView(value: share).progressViewStyle(.linear).tint(ink) }
    }
}

private struct Thumbnail: View {
    @Environment(\.displayScale) private var scale
    let state: DownloadStatus.ContentState
    let width: CGFloat, height: CGFloat, radius: CGFloat

    var body: some View {
        if let art = picture(state.art, width, height, scale: scale) {
            Color.black.overlay(alignment: .top) { art.resizable().aspectRatio(contentMode: .fill) }
                .frame(width: width, height: height).clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else { Image("Mark").resizable().frame(width: height, height: height).clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous)) }
    }
}

private struct Ring: View {
    let state: DownloadStatus.ContentState
    let isLate: Bool
    /// What it's about, where nothing else says so.
    var symbol: String?

    var body: some View {
        Group {
            switch state.phase {
            case .over: sign("checkmark")
            case .failed: sign("exclamationmark")
            case .waiting: sign("pause.fill")
            case .coming:
                if isLate { sign("arrow.down") }
                else if let began = state.began, let ends = state.ends, began < ends {
                    ProgressView(timerInterval: began ... ends, countsDown: false, label: { EmptyView() }, currentValueLabel: { mark }).progressViewStyle(.circular).tint(ink)
                } else { ProgressView(value: state.share ?? 0, label: { EmptyView() }, currentValueLabel: { mark }).progressViewStyle(.circular).tint(ink) }
            }
        }
        .frame(width: 22, height: 22)
    }

    @ViewBuilder private var mark: some View { if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(ink) } }
    private func sign(_ name: String) -> some View { Image(systemName: name).font(.system(size: 15, weight: .bold)).foregroundStyle(ink) }
}
