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

// MARK: - 표준·조밀 밀도

/// 같은 자료를 두 밀도로 보여 준다. 기본은 표준이며 사용자가 고른 값만 이 Mac에 저장한다.
enum WBDensity: String, CaseIterable, Identifiable {
    case standard, dense
    static let storageKey = "workbenchDensity"
    var id: String { rawValue }

    /// 저장값이 없거나 알 수 없는 값(손상·구판)이면 표준으로 돌아간다.
    init(stored: String?) {
        if let stored, let value = WBDensity(rawValue: stored) { self = value } else { self = .standard }
    }

    var title: String { self == .dense ? "조밀" : "표준" }
    var symbol: String { self == .dense ? "rectangle.compress.vertical" : "rectangle.expand.vertical" }
    var sidebarRow: CGFloat { self == .dense ? 24 : 30 }
    var pinnedRow: CGFloat { self == .dense ? 22 : 28 }
    var projectRow: CGFloat { self == .dense ? 22 : 26 }
    var resultRow: CGFloat { self == .dense ? 36 : 44 }
    var resultInset: CGFloat { self == .dense ? 1 : 3 }
    var disclosureRow: CGFloat { self == .dense ? 28 : 34 }
    var iconSize: CGFloat { self == .dense ? 26 : 32 }
    var rowFont: Font { self == .dense ? .callout : .body }
}

private struct WBDensityKey: EnvironmentKey {
    static let defaultValue = WBDensity.standard
}

extension EnvironmentValues {
    var wbDensity: WBDensity {
        get { self[WBDensityKey.self] }
        set { self[WBDensityKey.self] = newValue }
    }
}

private struct WBDensityRow: ViewModifier {
    @Environment(\.wbDensity) private var density
    let standard: CGFloat
    let dense: CGFloat
    func body(content: Content) -> some View {
        content.frame(minHeight: density == .dense ? dense : standard)
    }
}

private struct WBDensityScope: ViewModifier {
    @AppStorage(WBDensity.storageKey) private var stored = WBDensity.standard.rawValue
    func body(content: Content) -> some View {
        content.environment(\.wbDensity, WBDensity(stored: stored))
    }
}

extension View {
    /// 밀도에 따라 최소 높이만 바꾼다. 글자가 커지면 높이는 자라므로 잘리지 않는다.
    func wbRowHeight(_ standard: CGFloat, dense: CGFloat) -> some View {
        modifier(WBDensityRow(standard: standard, dense: dense))
    }

    /// 저장된 밀도 선택을 하위 화면 전체의 환경값으로 넣는다. 창의 루트에 한 번 적용한다.
    func wbDensityFromSettings() -> some View { modifier(WBDensityScope()) }
}

/// 표준·조밀 전환 메뉴. 선택은 즉시 모든 화면에 적용되고 다시 실행해도 유지된다.
struct WBDensityMenu: View {
    @AppStorage(WBDensity.storageKey) private var stored = WBDensity.standard.rawValue

    var body: some View {
        let current = WBDensity(stored: stored)
        Menu {
            Picker("화면 밀도", selection: $stored) {
                ForEach(WBDensity.allCases) { item in Text(item.title).tag(item.rawValue) }
            }.pickerStyle(.inline)
        } label: {
            Label("화면 밀도 · \(current.title)", systemImage: current.symbol)
                .labelStyle(.iconOnly).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("화면 밀도: \(current.title) · 눌러서 표준/조밀 전환")
        .accessibilityLabel("화면 밀도").accessibilityValue(current.title)
        .onAppear { if WBDensity(rawValue: stored) == nil { stored = WBDensity.standard.rawValue } }
    }
}

// MARK: - 조회 상태와 늦은 응답

/// 읽는 중·빈 결과·권한 거절·오프라인·일부 성공·실패를 서로 다른 문구와 아이콘으로 구별한다.
/// 실패를 빈 목록이나 다른 대상의 이전 결과로 바꿔 보이지 않는 것이 목적이다.
enum WBReadState: Equatable {
    case loading(String)
    case empty(String)
    case denied(String)
    case offline(Date?)
    case partial(String)
    case failed(String)

    var title: String {
        switch self {
        case .loading: return "읽는 중"
        case .empty: return "결과 없음"
        case .denied: return "권한이 없어 읽지 못했습니다"
        case .offline: return "오프라인"
        case .partial: return "일부만 읽었습니다"
        case .failed: return "조회하지 못했습니다"
        }
    }

    var detail: String {
        switch self {
        case .loading(let text), .empty(let text), .denied(let text), .partial(let text), .failed(let text): return text
        case .offline(let checked):
            guard let checked else { return "마지막으로 확인한 시각이 없습니다." }
            return "마지막 확인 " + checked.formatted(date: .abbreviated, time: .shortened)
        }
    }

    var symbol: String {
        switch self {
        case .loading: return "hourglass"
        case .empty: return "tray"
        case .denied: return "lock"
        case .offline: return "wifi.slash"
        case .partial: return "exclamationmark.circle"
        case .failed: return "exclamationmark.triangle"
        }
    }

    var tint: Color {
        switch self {
        case .loading, .empty: return .secondary
        case .denied, .partial: return .orange
        case .offline, .failed: return .red
        }
    }

    /// 읽기만 다시 한다. 권한 거절은 다시 조회해도 달라지지 않으므로 버튼을 주지 않는다.
    var retryable: Bool {
        switch self {
        case .offline, .partial, .failed: return true
        case .loading, .empty, .denied: return false
        }
    }

    static func classify(_ error: Error, fallback: String) -> WBReadState {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain,
           [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(ns.code) { return .denied(fallback) }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(EACCES) || ns.code == Int(EPERM) { return .denied(fallback) }
        if ns.domain == NSURLErrorDomain,
           [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
            NSURLErrorCannotConnectToHost, NSURLErrorTimedOut].contains(ns.code) { return .offline(nil) }
        return .failed(fallback)
    }
}

struct WBStateNotice: View {
    let state: WBReadState
    let reload: (() -> Void)?
    init(_ state: WBReadState, reload: (() -> Void)? = nil) {
        self.state = state
        self.reload = reload
    }

    var body: some View {
        if case .loading(let message) = state {
            WBInlineProgress(message)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: state.symbol).foregroundStyle(state.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: state.title).font(.callout.weight(.semibold))
                    Text(verbatim: state.detail).font(.callout).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if let reload, state.retryable {
                        Button("다시 조회", systemImage: "arrow.clockwise", action: reload)
                            .accessibilityLabel(state.title + " · 다시 조회")
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .contain)
        }
    }
}

/// 제목 아래 한 줄: 프로젝트·기기·판본과 최근 확인 시각을 같은 순서로 보여 준다.
struct WBContextLine: View {
    let items: [String]
    let checked: Date?
    init(_ items: [String], checked: Date? = nil) {
        self.items = items.filter { !$0.isEmpty }
        self.checked = checked
    }
    var text: String {
        var parts = items
        parts.append(checked.map { "최근 확인 " + $0.formatted(date: .omitted, time: .shortened) } ?? "확인 전")
        return parts.joined(separator: " · ")
    }
    var body: some View {
        Text(verbatim: text).font(.callout).foregroundStyle(.secondary)
            .lineLimit(2).truncationMode(.middle).help(text)
    }
}

/// 요청마다 표를 발급해, 더 새 요청이 시작됐거나 화면 대상이 바뀌었으면 이전 응답을 버린다.
/// 응답을 적용하기 직전에 반드시 accepts로 확인하고, 거절되면 어떤 상태도 바꾸지 않는다.
final class WBLatestGuard: @unchecked Sendable {
    struct Ticket {
        fileprivate let generation: Int
        let target: String
    }
    private let lock = NSLock()
    private var generation = 0
    private var target = ""

    func begin(target: String) -> Ticket {
        lock.withLock {
            generation += 1
            self.target = target
            return Ticket(generation: generation, target: target)
        }
    }

    func accepts(_ ticket: Ticket) -> Bool {
        lock.withLock { ticket.generation == generation && ticket.target == target }
    }

    /// 화면을 떠나거나 프로젝트를 바꿀 때 진행 중이던 모든 요청을 무효로 만든다.
    func cancelAll() {
        lock.withLock {
            generation += 1
            target = ""
        }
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .wbRowHeight(34, dense: 28)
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
