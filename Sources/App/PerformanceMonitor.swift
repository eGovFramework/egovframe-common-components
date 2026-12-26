import AppKit
import Combine
import Darwin
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

private func milliseconds(_ seconds: Double) -> String {
    String(format: "%.1f ms", seconds * 1000)
}

// 중앙값·최악값·올림 순위 p95. 같은 조건의 반복 표본에서만 의미가 있으므로 조건이 다르면 비교하지 않는다.
enum SampleStatistics {
    static let p95MinimumCount = 20

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    static func worst(_ values: [Double]) -> Double? { values.max() }

    /// 올림 순위(nearest-rank) p95. 표본이 20개 미만이면 순위가 의미 없으므로 nil.
    static func p95(_ values: [Double]) -> Double? {
        guard values.count >= p95MinimumCount else { return nil }
        let sorted = values.sorted()
        // ceil(count × 0.95)를 정수로만 계산해 부동소수점 오차를 피한다.
        let rank = (sorted.count * 95 + 99) / 100
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }
}

private struct Timings {
    static let sampleLimit = 200
    var count = 0
    var last = 0.0
    var total = 0.0
    var longest = 0.0
    private(set) var samples = [Double]()

    mutating func add(_ seconds: Double) {
        count += 1
        last = seconds
        total += seconds
        longest = max(longest, seconds)
        if samples.count == Self.sampleLimit { samples.removeFirst() }
        samples.append(seconds)
    }

    var summary: String {
        var text = "\(count)회 · 최근 \(milliseconds(last)) · 평균 \(milliseconds(total / Double(count))) · 최대 \(milliseconds(longest))"
        if samples.count > 1, let median = SampleStatistics.median(samples) { text += " · 중앙 \(milliseconds(median))" }
        if let p95 = SampleStatistics.p95(samples) { text += " · p95 \(milliseconds(p95))" }
        return text
    }
}

private struct Measurements {
    var launch: Double?
    var running = 0
    var screens = [String: Timings]()
    var commands = [String: Timings]()
    var slow = [String]()
    var benchmark: Timings?
    var search = Timings()

    mutating func record(_ name: String, seconds: Double, screen: Bool) {
        if screen { screens[name, default: Timings()].add(seconds) }
        else { commands[name, default: Timings()].add(seconds) }
        if seconds >= (screen ? 0.1 : 1) {
            if slow.count == 20 { slow.removeFirst() }
            let kind = screen ? "화면" : "명령"
            slow.append("\(Date.now.formatted(date: .omitted, time: .standard)) · \(kind) · \(name) · \(milliseconds(seconds))")
        }
    }
}

// The run loop owns the display link, which retains this target for just one tick.
@MainActor private final class DisplayTick: NSObject {
    let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
        super.init()
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { action(); return }
        let link = screen.displayLink(target: self, selector: #selector(fire(_:)))
        link.add(to: .main, forMode: .common)
    }

    @objc private func fire(_ link: CADisplayLink) {
        link.invalidate()
        action()
    }
}

final class PerformanceMonitor: @unchecked Sendable {
    static let shared = PerformanceMonitor()
    static let changed = Notification.Name("MaruPerformanceChanged")
    private var active = [String: Int]()
    var activeCommands: [String: Int] { lock.withLock { active } }
    private let lock = NSLock()
    private var startTime: Double?
    private var measurements = Measurements()

    // Only fixed application identifiers may enter the history or a saved report.
    private static let commands: Set<String> = [
        "agent-hub", "ai", "assistants", "av", "baseline", "configure", "deliverables", "doc-export",
        "essential", "git-accounts", "git-clone", "github", "integrity", "models", "network", "office",
        "open", "ops", "package-catalog", "packages", "project-check", "project-overview", "project-tasks",
        "project-trees", "readiness", "relay", "remote-browser", "report", "runtime", "security",
        "service-center", "session-permissions", "spaces", "ssh", "start", "studio", "tasks", "tools"
    ]

    fileprivate var snapshot: Measurements { lock.withLock { measurements } }
    var launchMilliseconds: Int? { lock.withLock { measurements.launch.map { Int(($0 * 1000).rounded()) } } }

    private func notify() {
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func start() {
        lock.withLock { if startTime == nil { startTime = ProcessInfo.processInfo.systemUptime } }
    }

    func firstFrame() {
        guard let start = lock.withLock({ let time = startTime; startTime = nil; return time }) else { return }
        DispatchQueue.main.async {
            _ = DisplayTick {
                self.lock.withLock { self.measurements.launch = ProcessInfo.processInfo.systemUptime - start }
                self.notify()
            }
        }
    }

    func beginScreen(_ name: String) {
        let start = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async {
            let label = pages.contains(name) ? name : "기타 화면"
            _ = DisplayTick {
                let seconds = ProcessInfo.processInfo.systemUptime - start
                self.lock.withLock { self.measurements.record(label, seconds: seconds, screen: true) }
                self.notify()
            }
        }
    }

    /// ⌘K 검색 한 번의 계산 시간을 잰다. 화면 갱신 알림은 보내지 않아 입력 중 추가 렌더링을 만들지 않는다.
    func timedSearch<T>(_ work: () -> T) -> T {
        let start = ProcessInfo.processInfo.systemUptime
        let result = work()
        let seconds = ProcessInfo.processInfo.systemUptime - start
        lock.withLock { measurements.search.add(seconds) }
        return result
    }

    func started(_ command: String, projectRun: Bool) {
        let key = Self.commands.contains(command) ? command : "기타 명령"
        lock.withLock {
            measurements.running += 1
            if !projectRun { active[key, default: 0] += 1 }
        }
        notify()
    }

    func finished(_ command: String, projectRun: Bool, seconds: Double) {
        let name = Self.commands.contains(command) ? command : "기타 명령"
        lock.withLock {
            measurements.running -= 1
            if !projectRun {
                if active[name] == 1 { active.removeValue(forKey: name) }
                else { active[name]? -= 1 }
            }
            measurements.record(name, seconds: seconds, screen: false)
        }
        notify()
    }

    fileprivate func benchmark() throws {
        var result = Timings()
        for _ in 0..<3 {
            let start = ProcessInfo.processInfo.systemUptime
            _ = try queryData("tools")
            result.add(ProcessInfo.processInfo.systemUptime - start)
        }
        lock.withLock { measurements.benchmark = result }
        notify()
    }
}

private struct ProcessSample {
    let date: Date
    let cpu: Double
    let memory: UInt64?

    static func sample() async throws -> Self {
        let start = ProcessInfo.processInfo.systemUptime
        let before = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        try await Task.sleep(for: .milliseconds(300))
        let used = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - before
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let read = proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size)
        return Self(date: .now, cpu: Double(used) / 1e7 / elapsed,
                    memory: read == size ? info.pti_resident_size : nil)
    }
}

private struct PerformanceReport {
    struct Row: Identifiable {
        let id: String
        let value: String
        init(_ label: String, _ value: String) { id = label; self.value = value }
    }
    let summary: [Row]
    let screens: [Row]
    let commands: [Row]
    let slow: [String]

    init(sample: ProcessSample?) {
        let data = PerformanceMonitor.shared.snapshot
        let cache = WorkbenchCache.shared.stats
        let lookups = cache.hits + cache.misses
        let rate = lookups == 0 ? "—" : String(format: "%.1f%%", Double(cache.hits) * 100 / Double(lookups))
        let memory = sample?.memory.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) }
        let cpu = sample.map { String(format: "%.1f%%", $0.cpu) }
        var rows = [
            Row("앱 시작 → 첫 화면", data.launch.map(milliseconds) ?? "—"),
            Row("앱 메모리 (상주)", memory ?? "—"),
            Row("앱 CPU (코어 1개 = 100%)", cpu ?? "—"),
            Row("자원 측정 시각", sample?.date.formatted(date: .omitted, time: .standard) ?? "측정 중…"),
            Row("진행 중인 백그라운드 명령", "\(data.running)개"),
            Row("메모리 캐시", "\(cache.entries)개 · \(cache.bytes) 바이트"),
            Row("캐시 적중률", "\(rate) · 적중 \(cache.hits) · 미스 \(cache.misses) · 중복 병합 \(cache.joined)"),
            Row("외부 명령 완료", "\(data.commands.values.reduce(0) { $0 + $1.count })회"),
            Row("저전력 모드", ProcessInfo.processInfo.isLowPowerModeEnabled ? "켬" : "끔"),
            Row("화면 밀도", WBDensity(stored: UserDefaults.standard.string(forKey: WBDensity.storageKey)).title)
        ]
        let late = WorkbenchCache.shared.diagnostics
        rows.append(Row("캐시 무효화 · 늦은 응답 폐기", "무효화 \(late.invalidations)회 · 폐기 \(late.discarded)건"))
        if data.search.count > 0 { rows.append(Row("⌘K 검색 응답", data.search.summary)) }
        if let benchmark = data.benchmark { rows.append(Row("최근 성능 측정 (tools)", benchmark.summary)) }
        summary = rows
        screens = data.screens.map { Row($0.key, $0.value.summary) }.sorted { $0.id < $1.id }
        commands = data.commands.map { Row($0.key, $0.value.summary) }.sorted { $0.id < $1.id }
        slow = data.slow.reversed()
    }

    var text: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        var lines = ["MARU WorkBench \(version) · 성능 진단 · \(Date.now.formatted())"]
        for (title, rows) in [("세션 요약", summary), ("화면별 응답 시간 (다음 화면 갱신까지)", screens), ("외부 명령 실행 통계", commands)] {
            lines.append("\n\(title)")
            lines += rows.map { "\($0.id): \($0.value)" }
        }
        lines.append("\n느린 작업 기록 (화면 100 ms 이상 · 명령 1초 이상 · 최근 20건)")
        lines += slow
        return lines.joined(separator: "\n") + "\n"
    }
}

struct PerformanceDiagnostics: View {
    @ViewState private var sample: ProcessSample?
    @ViewState private var current: PerformanceReport?
    @ViewState private var busy = false
    @ViewState private var notice = ""

    var body: some View {
        Section("성능 진단") {
            let report = current ?? PerformanceReport(sample: sample)
            rows(report.summary)
            DisclosureGroup("화면별 응답 시간") {
                Text("화면 선택부터 다음 화면 갱신까지 측정합니다. 데이터 로딩 완료 시간은 제외합니다.")
                rows(report.screens)
            }
            DisclosureGroup("외부 명령 실행 통계") { rows(report.commands) }
            DisclosureGroup("느린 작업 기록") {
                Text("화면 100 ms 이상 · 명령 1초 이상 · 최근 20건")
                if report.slow.isEmpty { Text("기록 없음") }
                ForEach(report.slow.indices, id: \.self) { index in Text(report.slow[index]) }
            }
            Text("성능 측정은 로컬 도구 조회를 3회 실행합니다. CPU와 메모리는 화면을 열거나 측정·저장할 때만 확인합니다.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("성능 측정") { measure() }
                Button("캐시 비우기") { clear() }
                Button("보고서 저장…") { export() }
                if busy { ProgressView().controlSize(.small) }
            }.disabled(busy)
            if !notice.isEmpty { Text(notice) }
        }
        .task { await refresh() }
        // 명령이 몰려 시작·종료해도 보고서는 0.5초에 한 번만 다시 만든다.
        .onReceive(NotificationCenter.default.publisher(for: PerformanceMonitor.changed)
            .throttle(for: .milliseconds(500), scheduler: RunLoop.main, latest: true)) { _ in
            current = PerformanceReport(sample: sample)
        }
    }

    @ViewBuilder private func rows(_ entries: [PerformanceReport.Row]) -> some View {
        if entries.isEmpty { Text("기록 없음") }
        ForEach(entries) { row in LabeledContent(row.id, value: row.value).monospacedDigit() }
    }

    private func refresh() async {
        guard let result = try? await ProcessSample.sample() else { return }
        sample = result
        current = PerformanceReport(sample: result)
    }

    private func measure() {
        busy = true
        notice = "측정 중…"
        Task {
            defer { busy = false }
            do {
                try await Task.detached { try PerformanceMonitor.shared.benchmark() }.value
                await refresh()
                notice = "도구 조회 3회 측정을 마쳤습니다."
            } catch { notice = "도구 조회에 실패했습니다. 이전 측정 결과는 유지됩니다." }
        }
    }

    private func clear() {
        busy = true
        notice = "캐시 정리 중…"
        Task {
            defer { busy = false; current = PerformanceReport(sample: sample) }
            do {
                try await purgePerformanceCaches()
                notice = "캐시를 비웠습니다."
            } catch { notice = "일부 캐시를 비우지 못했습니다." }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "MARU-성능-진단.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        notice = "보고서 저장 중…"
        Task {
            defer { busy = false }
            await refresh()
            let text = PerformanceReport(sample: sample).text
            do {
                try await Task.detached { try text.write(to: url, atomically: true, encoding: .utf8) }.value
                notice = "성능 보고서를 저장했습니다."
            } catch { notice = "성능 보고서를 저장하지 못했습니다." }
        }
    }
}
