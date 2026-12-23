import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DownloadWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadStatus.self) { context in
            LockScreenStatus(state: context.state, isLate: context.isStale)
                .padding(16)
                .activityBackgroundTint(Color(white: 0.07).opacity(0.9))
                .activitySystemActionForegroundColor(ink)
                .widgetURL(DownloadStatus.link)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { LockScreenStatus(state: context.state, isLate: context.isStale).padding(.horizontal, 6).padding(.bottom, 6) }
            } compactLeading: {
                Mark(state: context.state)
            } compactTrailing: {
                Ring(state: context.state, isLate: context.isStale)
            } minimal: {
                Ring(state: context.state, isLate: context.isStale)
            }
            .keylineTint(ink)
            .widgetURL(DownloadStatus.link)
        }
    }
}

private let ink = Color(red: 236 / 255, green: 234 / 255, blue: 230 / 255)

private func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .custom("Instrument Sans", fixedSize: size).weight(weight) }

/// The title with how much of it is in, the time that's left and the bar.
private struct LockScreenStatus: View {
    let state: DownloadStatus.ContentState
    /// It's taking longer than it looked like when the app was last awake.
    let isLate: Bool

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Image("Mark").resizable().frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.title).font(text(17, .semibold)).foregroundStyle(ink)
                    Text(isLate && !state.isOver ? "Still downloading" : state.detail).font(text(15)).foregroundStyle(ink.opacity(0.68))
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if let ends = state.ends, !state.isOver, !isLate {
                    // It takes all the room there is unless it's told how much it needs.
                    Text(timerInterval: Date.now ... max(.now, ends), countsDown: true).font(text(20, .semibold)).monospacedDigit().foregroundStyle(ink)
                        .multilineTextAlignment(.trailing).frame(width: ends.timeIntervalSinceNow >= 3600 ? 84 : 62)
                }
            }
            if !state.isOver, !isLate { bar }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var bar: some View {
        Group {
            if let began = state.began, let ends = state.ends, began < ends {
                ProgressView(timerInterval: began ... ends, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
            } else { ProgressView(value: state.share) }
        }
        .progressViewStyle(.linear).tint(ink)
    }
}

private struct Mark: View {
    let state: DownloadStatus.ContentState
    var body: some View {
        Image(systemName: !state.isOver ? "arrow.down.to.line" : state.failed > 0 ? "exclamationmark" : "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(ink)
    }
}

private struct Ring: View {
    let state: DownloadStatus.ContentState
    let isLate: Bool

    var body: some View {
        Group {
            if state.isOver { Mark(state: state) }
            else if let began = state.began, let ends = state.ends, began < ends, !isLate {
                ProgressView(timerInterval: began ... ends, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() }).progressViewStyle(.circular).tint(ink)
            } else if isLate { Mark(state: state) } else { ProgressView(value: state.share).progressViewStyle(.circular).tint(ink) }
        }
        .frame(width: 22, height: 22)
    }
}
