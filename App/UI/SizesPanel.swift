import SwiftUI

/// The sizes a download comes in, along the foot of the window. A phone has them under each other.
struct SizesPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics

    var body: some View {
        ZStack(alignment: .bottom) {
            if let choice = model.sizes {
                // A tap anywhere else closes it.
                Color.black.opacity(0.35).contentShape(Rectangle()).onTapGesture { model.closeSizes() }.accessibilityHidden(true).transition(.opacity)
                VStack(alignment: .leading, spacing: metrics.isCompact ? 0 : 18) { if metrics.isCompact { list(choice) } else { line(choice) } }
                    .padding(.horizontal, metrics.margin)
                    .padding(.top, 120).padding(.bottom, max(metrics.safe.bottom + 6, metrics.isCompact ? 20 : 40))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        VStack(spacing: 0) {
                            LinearGradient(gradient: .eased(Theme.background, from: 0, to: 1), startPoint: .top, endPoint: .bottom).frame(height: 112)
                            Theme.background
                        }
                    }
                    #if os(iOS)
                    .modifier(PulledDown(behind: .nothing) { model.closeSizes() })
                    #endif
                    .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                    .transition(.opacity.combined(with: .offset(y: 14)))
                    .id(choice.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func title(_ choice: SizeChoice) -> some View { Text("Download \(choice.title)").font(.ui(metrics.heading * 1.1, 620)).foregroundStyle(Theme.ink).lineLimit(2) }
    @ViewBuilder private func room(_ choice: SizeChoice) -> some View {
        if let free = choice.free, free > 0 { Text("\(Format.bytes(free)) free").font(.ui(metrics.menu)).foregroundStyle(Theme.soft).lineLimit(1) }
    }

    @ViewBuilder private func list(_ choice: SizeChoice) -> some View {
        title(choice)
        room(choice).padding(.top, 4).padding(.bottom, 12)
        ForEach(choice.options) { option in
            Button { model.choose(option, of: choice) } label: {
                HStack(spacing: 12) {
                    Text(option.name).font(.ui(metrics.menu * 1.15, 600)).foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                    Text(option.amount).font(.ui(metrics.menu)).monospacedDigit().foregroundStyle(Theme.soft)
                }
                .lineLimit(1).frame(height: 52).contentShape(Rectangle())
            }
            .buttonStyle(PlainPress(scale: 1)).opacity(option.fits ? 1 : 0.35).disabled(!option.fits)
        }
        TextOption(title: "Cancel", size: metrics.menu * 1.1, dim: 0.78, padding: 0) { model.closeSizes() }.frame(height: 56)
    }

    @ViewBuilder private func line(_ choice: SizeChoice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            title(choice)
            room(choice)
            Spacer(minLength: 0)
            TextOption(title: "Cancel", dim: 0.78, padding: 0) { model.closeSizes() }
        }
        FadingLine { HStack(spacing: metrics.gap * 2) { ForEach(choice.options) { SizeOption(option: $0, choice: choice) } } }
    }
}

private struct SizeOption: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let option: SizeChoice.Option
    let choice: SizeChoice
    @State private var isHovered = false

    var body: some View {
        Button { model.choose(option, of: choice) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(option.name).font(.ui(metrics.menu * 1.12, 600)).foregroundStyle(Theme.ink.opacity(isHovered ? 1 : 0.88))
                Text(option.amount).font(.ui(metrics.menu)).monospacedDigit().foregroundStyle(isHovered ? Theme.softOnArt : Theme.soft)
            }
            .lineLimit(1).fixedSize().padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(PlainPress()).opacity(option.fits ? 1 : 0.35).disabled(!option.fits)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovered)
    }
}
