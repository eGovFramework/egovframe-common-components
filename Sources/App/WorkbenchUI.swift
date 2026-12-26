import SwiftUI

// Bubble initial reads to the viewport, not the first row of a scrolling Form.
private struct WBLoadingMessage: PreferenceKey {
    static let defaultValue: String? = nil
    static func reduce(value: inout String?, nextValue: () -> String?) {
        if value == nil { value = nextValue() }
    }
}

private struct WBLoadingHost: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var hostsLoading: Bool {
        get { self[WBLoadingHost.self] }
        set { self[WBLoadingHost.self] = newValue }
    }
}

// A native button supports AXPress even when a disclosure triangle is nested in a form row.
struct WBDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                    .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 16).accessibilityHidden(true)
                configuration.label
            }
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isExpanded ? "펼쳐짐" : "접힘")
        .accessibilityHint(configuration.isExpanded ? "내용 접기" : "내용 펼치기")
        if configuration.isExpanded { configuration.content }
    }
}

// Updates to a subsection must not cover other controls or an existing result.
struct WBInlineProgress: View {
    let message: String
    init(_ message: String) { self.message = message }
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(verbatim: message).font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
}

struct WBLoading: View {
    let message: String
    @Environment(\.hostsLoading) private var hosted
    init(_ message: String) { self.message = message }

    var body: some View {
        if hosted {
            Color.clear.frame(width: 1, height: 1)
                .preference(key: WBLoadingMessage.self, value: message)
        } else {
            VStack(spacing: 12) {
                ProgressView().controlSize(.regular).accessibilityHidden(true)
                Text(verbatim: message).font(.body.weight(.medium))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
        }
    }
}

extension View {
    func centeredLoading() -> some View {
        environment(\.hostsLoading, true)
            .overlayPreferenceValue(WBLoadingMessage.self) { message in
                if let message {
                    WBLoading(message)
                        .environment(\.hostsLoading, false)
                        .background(Color(nsColor: .windowBackgroundColor))
                }
            }
    }
}

// A symbol is never the only description of a state or an action.
struct WBIcon: View {
    let symbol: String
    let tint: Color
    let size: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    init(_ symbol: String, tint: Color = .indigo, size: CGFloat = 32) {
        self.symbol = symbol; self.tint = tint; self.size = size
    }
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(contrast == .increased ? Color.primary : tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct WBBadge: View {
    let text: String
    let symbol: String?
    let tint: Color
    init(_ text: String, symbol: String? = nil, tint: Color = .secondary) {
        self.text = text; self.symbol = symbol; self.tint = tint
    }
    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true) }
            Text(verbatim: text).lineLimit(1).truncationMode(.middle)
        }.font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(.primary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(tint.opacity(0.11), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.22), lineWidth: 0.75).allowsHitTesting(false))
            .help(text).accessibilityElement(children: .combine)
    }
}

struct WBNotice: View {
    let text, symbol: String
    let tint: Color
    init(_ text: String, symbol: String = "info.circle", tint: Color = .secondary) {
        self.text = text; self.symbol = symbol; self.tint = tint
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }.font(.callout).foregroundStyle(.primary).lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Retry a read only. A failed edit, send or install must never be replayed here.
struct WBRecovery: View {
    let title: String
    let detail: String
    let reload: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            WBIcon("exclamationmark.triangle", tint: .orange)
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack { heading; Spacer(); retry }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: title).font(.headline).fixedSize(horizontal: false, vertical: true)
                        retry
                    }
                }
                Text(verbatim: detail).font(.callout).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 5)
    }
    private var heading: some View { Text(verbatim: title).font(.headline).fixedSize() }
    private var retry: some View {
        Button("다시 조회", systemImage: "arrow.clockwise", action: reload)
            .fixedSize().accessibilityLabel(title + " · 다시 조회")
    }
}

struct WBMetric: View {
    let title, value, symbol: String
    let tint: Color
    init(_ title: String, value: String, symbol: String, tint: Color = .indigo) {
        self.title = title; self.value = value; self.symbol = symbol; self.tint = tint
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) { WBIcon(symbol, tint: tint); labels }.fixedSize(horizontal: true, vertical: false)
            labels
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
    private var labels: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: value).font(.title3.weight(.semibold).monospacedDigit())
                .lineLimit(2).truncationMode(.middle).help(value)
        }
    }
}

struct WBSectionTitle: View {
    let title, symbol: String
    let tint: Color
    init(_ title: String, symbol: String, tint: Color = .indigo) {
        self.title = title; self.symbol = symbol; self.tint = tint
    }
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            Text(verbatim: title).font(.headline).textCase(nil).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func wbSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return padding(14).background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(.separator, lineWidth: 1).allowsHitTesting(false))
    }
}
