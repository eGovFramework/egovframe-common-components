import AppKit
import CoreServices
import Network
import CryptoKit
import os

@MainActor final class KnowledgeStore: ObservableObject {
    static let shared = KnowledgeStore()
    private let file: KnowledgeCatalogFile
    private let budget: EnergyBudget
    private var scheduled: [UUID: UUID] = [:]
    private var indexing: [UUID: UUID] = [:]
    @Published private(set) var catalog = KnowledgeCatalog()
    @Published private(set) var connected: [UUID: String] = [:]
    @Published private(set) var status: [UUID: String] = [:]
    @Published private(set) var progress: [UUID: KnowledgeProgress] = [:]
    @Published private(set) var busy: Set<UUID> = []
    @Published private(set) var evidence: [KnowledgeEvidence] = []
    @Published private(set) var results: [UUID: [KnowledgeHit]] = [:]
    @Published private(set) var searching: Set<UUID> = []
    @Published private(set) var retrievalStatus: [UUID: String] = [:]
    @Published private(set) var evaluations: [UUID: RetrievalEvaluation] = [:]
    private var measuring: [UUID: Task<Void, Never>] = [:]
    @Published private(set) var more: Set<UUID> = []
    @Published var searchFilter = KnowledgeFilter()
    @Published var collectionFilter = KnowledgeFilter()
    @Published var error = ""
    @Published var preview: KnowledgeHit?
    @Published var focus: UUID?
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var queries: [UUID: Task<Void, Never>] = [:]
    private var monitors: [UUID: KnowledgeMonitor] = [:]
    private var checks: [UUID: Task<Void, Never>] = [:]
    private var attempts: [UUID: Date] = [:]
    private var timer: Timer?
    private let pathMonitor = NWPathMonitor()
    @Published private(set) var offline = false
    @Published private(set) var reconnecting: Set<UUID> = []
    private var interrupted: Set<UUID> = []
    private var events: [NSObjectProtocol] = []
    @Published private(set) var searched: KnowledgeFilter?
    var enabled: Bool { catalog.enabled }
    var sources: [KnowledgeSource] { catalog.sources }

    init(directory: URL = KnowledgePaths.root, budget: EnergyBudget? = nil) {
        self.budget = budget ?? .shared
        file = KnowledgeCatalogFile(directory: directory)
        do { catalog = try file.read() } catch { self.error = "카탈로그를 열 수 없습니다. \(error.localizedDescription)" }
    }

    func start() {
        guard timer == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.willUnmountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didMountNotification, NSWorkspace.didWakeNotification, NSWorkspace.willSleepNotification] {
            events.append(center.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                let path = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
                Task { @MainActor in self?.volumeChanged(event, path: path) }
            })
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(available: available) }
        }
        pathMonitor.start(queue: .main)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    private func networkChanged(available: Bool) {
        let nextOffline = !available
        guard offline != nextOffline else { return }
        offline = nextOffline
        guard enabled else { return }
        for source in sources where source.folder.network && !source.paused {
            if available { reconnect(source) }
            else { disconnect(source.id, message: "네트워크가 복구되면 자동으로 다시 연결합니다.") }
        }
    }

    private func volumeChanged(_ event: Notification.Name, path: String?) {
        if event == NSWorkspace.didWakeNotification || event == NSWorkspace.didMountNotification { refresh(); return }
        for source in sources {
            let current = connected[source.id] ?? source.folder.path
            if let path, !current.hasPrefix(path + "/"), current != path { continue }
            disconnect(source.id, message: "연결 대기 중")
        }
    }

    @discardableResult private func save(_ change: (inout KnowledgeCatalog) throws -> Void) -> Bool {
        do {
            var next = catalog
            try change(&next)
            if next != catalog { try file.write(next, replacing: catalog); catalog = next }
            error = ""
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    func reload() {
        guard busy.isEmpty else { error = "진행 중인 색인 작업이 끝난 뒤 다시 시도하세요."; return }
        do {
            let next = try file.read()
            for source in sources { disconnect(source.id, message: "") }
            catalog = next
            error = ""
            refresh()
        } catch { self.error = error.localizedDescription }
    }

    func enable(_ value: Bool) {
        guard save({ $0.enabled = value }) else { return }
        if value { refresh() }
        else { for source in sources { disconnect(source.id, message: "사용 안 함") } }
    }

    private func stopQuery(_ id: UUID) {
        queries.removeValue(forKey: id)?.cancel()
        searching.remove(id)
        results[id] = nil
        retrievalStatus[id] = nil
        measuring.removeValue(forKey: id)?.cancel()
        more.remove(id)
    }
    private func invalidate(_ id: UUID) {
        stopQuery(id)
        evaluations[id] = nil
        if evidence.contains(where: { $0.hit.sourceID == id }) {
            error = "저장소 연결·권한 또는 판본 변경으로 기존 인용을 해제했습니다. 원문을 다시 확인하세요."
            evidence.removeAll { $0.hit.sourceID == id }
        }
        if preview?.sourceID == id { preview = nil }
    }
    private func disconnect(_ id: UUID, message: String) {
        cancelScheduled(id)
        checks.removeValue(forKey: id)?.cancel()
        reconnecting.remove(id)
        if connected[id] != nil, enabled, sources.contains(where: { $0.id == id && !$0.paused }) {
            interrupted.insert(id)
        }
        jobs[id]?.cancel()
        monitors[id] = nil
        connected[id] = nil
        status[id] = message
        invalidate(id)
    }

    func refresh() {
        guard enabled else { return }
        for source in sources where !source.paused && checks[source.id] == nil { reconnect(source) }
    }
    func reconnect(_ source: KnowledgeSource) {
        let id = source.id
        guard enabled, !source.paused, !source.folder.network || !offline else { return }
        checks[id]?.cancel()
        if connected[id] == nil {
            reconnecting.insert(id)
            status[id] = nil
        }
        checks[id] = Task { [self] in
            defer {
                if !Task.isCancelled {
                    checks[id] = nil
                    reconnecting.remove(id)
                }
            }
            do {
                try authorize(source)
                let root = try await KnowledgeVolume.resolve(source.folder)
                guard !Task.isCancelled, enabled, sources.contains(source) else { return }
                if connected[id] != root.path {
                    connected[id] = root.path
                    reconnecting.remove(id)
                    let recovered = interrupted.remove(id) != nil
                    status[id] = recovered ? "재연결 완료 · 저장소 접근을 확인했습니다." : "연결됨"
                    if let searched, !busy.contains(id) { search(source, matching: searched) }
                    if !source.folder.network {
                        monitors[id] = KnowledgeMonitor(path: root.path) { [weak self] in
                            Task { @MainActor in self?.changed(id) }
                        }
                    }
                }
                await reconcileEvidence(in: source)
                guard !Task.isCancelled else { return }
                if let last = catalog.records[id]?.completed, source.intervalMinutes > 0,
                   Date().timeIntervalSince(attempts[id] ?? last) >= Double(source.intervalMinutes) * 60 {
                    scheduleIndex(source)
                }
            } catch {
                if !Task.isCancelled {
                    disconnect(id, message: error.localizedDescription + (source.folder.network ? " 30초 간격으로 연결을 확인합니다." : ""))
                }
            }
        }
    }

    private func changed(_ id: UUID) {
        guard let source = sources.first(where: { $0.id == id }), connected[id] != nil else { return }
        invalidate(id)
        if !busy.contains(id), scheduled[id] == nil { status[id] = "변경 감지 · 갱신 필요" }
        scheduleIndex(source)
    }

    func pause(_ source: KnowledgeSource) {
        var next = source
        next.paused.toggle()
        guard save({ try $0.put(next) }) else { return }
        if next.paused { disconnect(next.id, message: "일시 정지") }
        else { reconnect(next) }
    }

    func register(_ source: KnowledgeSource) async throws {
        guard enabled, !busy.contains(source.id) else { throw KnowledgeIssue("색인 작업을 먼저 종료하세요.") }
        if let duplicate = sources.first(where: { $0.id != source.id && KnowledgeVolume.overlaps($0.folder, source.folder) }) {
            focus = duplicate.id
            throw KnowledgeIssue("‘\(duplicate.name)’와 겹치는 폴더입니다. 취소하면 기존 저장소로 이동합니다.")
        }
        let root = try await KnowledgeVolume.resolve(source.folder)
        let storage = file.directory.standardizedFileURL.path
        guard storage != root.path, !storage.hasPrefix(root.path + "/"), !root.path.hasPrefix(storage + "/") else {
            throw KnowledgeIssue("앱 데이터가 포함되지 않은 문서 폴더를 선택하세요.")
        }
        try Task.checkCancellation()
        if let old = sources.first(where: { $0.id == source.id }), old != source {
            guard !busy.contains(old.id) else { throw KnowledgeIssue("색인 작업이 진행 중입니다.") }
            disconnect(old.id, message: "설정 변경 중")
            if source.needsRebuild(from: old) {
                busy.insert(old.id)
                defer { busy.remove(old.id) }
                try await KnowledgeIndex.clear(old)
                guard save({ $0.records[old.id] = nil }) else { throw KnowledgeIssue(error) }
            }
        }
        guard save({ try $0.put(source) }) else { throw KnowledgeIssue(error) }
        focus = source.id
        reconnect(source)
        if !source.paused { update(source) }
    }

    func clear(_ source: KnowledgeSource, remove: Bool) {
        let id = source.id
        guard !busy.contains(id) else { return }
        disconnect(id, message: "정리 중")
        busy.insert(id)
        jobs[id] = Task { [self] in
            defer { busy.remove(id); jobs[id] = nil }
            do {
                try await KnowledgeIndex.clear(source)
                guard save({ catalog in
                    catalog.records[id] = nil
                    if remove { catalog.forget(id) }
                }) else { return }
                attempts[id] = nil
                interrupted.remove(id)
                if remove {
                    if searchFilter.source == id { searchFilter.source = nil }
                    if collectionFilter.source == id { collectionFilter.source = nil }
                }
                status[id] = remove ? nil : "색인 비움"
                if !remove { reconnect(source) }
            } catch { status[id] = error.localizedDescription }
        }
    }

    private func canIndex(_ source: KnowledgeSource) -> Bool {
        enabled && !source.paused && sources.contains(source) && !busy.contains(source.id) &&
            (!source.folder.network || !offline)
    }

    private func cancelScheduled(_ id: UUID) {
        if scheduled.removeValue(forKey: id) != nil { budget.cancel(.index(id)) }
    }

    private func scheduleIndex(_ source: KnowledgeSource) {
        let id = source.id
        guard source.intervalMinutes > 0, let completed = catalog.records[id]?.completed,
              scheduled[id] == nil, connected[id] != nil, canIndex(source) else { return }
        let generation = UUID()
        scheduled[id] = generation
        status[id] = "자동 색인 대기 · 지금 갱신하려면 변경분 갱신을 누르세요."
        Task { [weak self, budget] in
            guard self?.scheduled[id] == generation else { return }
            let work = EnergyBudget.Work.index(id)
            let admitted = await budget.admit(work, title: "자동 색인 · " + source.name)
            guard let self, scheduled[id] == generation else {
                if admitted { budget.finish(work) }
                return
            }
            scheduled[id] = nil
            guard admitted else {
                attempts[id] = Date()
                status[id] = "자동 색인 대기 종료 · 변경분 갱신으로 다시 시작하세요."
                return
            }
            guard connected[id] != nil, canIndex(source), catalog.records[id]?.completed == completed else {
                budget.finish(work)
                return
            }
            startIndex(source, automaticRevision: completed)
        }
    }

    func update(_ source: KnowledgeSource) {
        guard canIndex(source) else { return }
        cancelScheduled(source.id)
        startIndex(source, automaticRevision: nil)
    }

    private func startIndex(_ source: KnowledgeSource, automaticRevision: Date?) {
        let id = source.id
        let automatic = automaticRevision != nil
        let generation = UUID()
        indexing[id] = generation
        if !automatic { budget.beginInteraction() }
        attempts[id] = Date()
        busy.insert(id)
        progress[id] = KnowledgeProgress()
        status[id] = "색인 중"
        jobs[id] = Task(priority: automatic ? budget.automaticPriority : nil) { [self] in
            var resume = false
            defer {
                indexing[id] = nil
                busy.remove(id); jobs[id] = nil; progress[id] = nil
                if automatic { budget.finish(.index(id)) } else { budget.endInteraction() }
                if resume { scheduleIndex(source) }
            }
            do {
                try Task.checkCancellation()
                try authorize(source, completed: automaticRevision)
                let checkpoint = automatic ? budget.checkpoint(for: .index(id)) : nil
                let report = try await KnowledgeIndex.update(source, checkpoint: checkpoint) { [weak self] value in
                    Task { @MainActor in if self?.indexing[id] == generation { self?.progress[id] = value } }
                }
                try Task.checkCancellation()
                try authorize(source, completed: automaticRevision)
                await reconcileEvidence(in: source)
                try Task.checkCancellation()
                let date = Date()
                attempts[id] = date
                if save({ $0.records[id] = KnowledgeRecord(completed: date, progress: report) }) {
                    status[id] = "갱신 완료"
                    if connected[id] == nil { reconnect(source) }
                    if let searched { search(source, matching: searched) }
                }
            } catch is EnergyBudget.Paused {
                resume = !Task.isCancelled
                if !resume && connected[id] != nil { status[id] = "중단됨 · 다시 시작 가능" }
            } catch {
                if Task.isCancelled {
                    if connected[id] != nil { status[id] = "중단됨 · 다시 시작 가능" }
                } else { handleFailure(error, source: source) }
            }
        }
    }
    private func handleFailure(_ error: Error, source: KnowledgeSource) {
        let id = source.id
        if source.folder.network, (error as? KnowledgeIssue)?.timedOut == true {
            disconnect(id, message: "저장소 응답 시간 초과 · 30초 간격으로 다시 연결합니다.")
        } else {
            status[id] = error.localizedDescription
            invalidate(id)
        }
    }

    func cancel(_ id: UUID) {
        if scheduled[id] != nil {
            cancelScheduled(id)
            attempts[id] = Date()
            status[id] = "자동 색인 취소 · 다시 시작 가능"
        }
        jobs[id]?.cancel()
    }

    func authorize(_ source: KnowledgeSource, filter: KnowledgeFilter? = nil, completed: Date? = nil) throws {
        let saved = try file.read()
        guard enabled, saved.enabled, !source.paused, sources.contains(source), saved.sources.contains(source),
              completed == nil || saved.records[source.id]?.completed == completed,
              filter?.selection(in: saved, for: source) == filter?.selection(in: catalog, for: source) else {
            throw KnowledgeIssue("저장소·프로젝트 권한이 변경되었습니다. 설정을 다시 불러오세요.")
        }
    }

    func feedback(_ item: KnowledgeEvidence, question: String, correct: Bool) async throws {
        try await validate([item])
        let key = SHA256.hash(data: Data((item.id + ":" + question).utf8)).map { String(format: "%02x", $0) }.joined()
        guard save({ next in
            if next.retrievalFeedback == nil { next.retrievalFeedback = [:] }
            next.retrievalFeedback?[item.hit.sourceID, default: [:]][key] = correct
        }) else { throw KnowledgeIssue(error) }
    }

    func evaluate(_ source: KnowledgeSource, expected: KnowledgeHit?) {
        let id = source.id
        guard let filter = searched, connected[id] != nil, source.usesHybrid, results[id] != nil,
              expected.map({ results[id]?.contains($0) == true }) ?? true else { return }
        measuring[id]?.cancel()
        let ids = filter.selection(in: catalog, for: source)
        let since = filter.days == 0 ? nil : Calendar.current.date(byAdding: .day, value: -filter.days, to: Date())
        budget.beginInteraction()
        measuring[id] = Task {
            defer {
                budget.endInteraction()
                if !Task.isCancelled { measuring[id] = nil }
            }
            do {
                try authorize(source, filter: filter)
                let result = try await RetrievalEvaluation.measure(source, query: filter.query, expected: expected,
                                                                   since: since, format: filter.format, ids: ids)
                try Task.checkCancellation()
                try authorize(source, filter: filter)
                evaluations[id, default: RetrievalEvaluation()].record(result)
            } catch {
                if !Task.isCancelled { handleFailure(error, source: source) }
            }
        }
    }

    func search(_ filter: KnowledgeFilter) {
        searched = filter
        for source in sources { search(source, matching: filter) }
    }
    func repeatSearch() {
        if let searched { search(searched) }
    }
    func loadMore(_ source: KnowledgeSource) {
        if let searched { search(source, matching: searched, append: true) }
    }
    private func search(_ source: KnowledgeSource, matching filter: KnowledgeFilter, append: Bool = false) {
        let id = source.id
        if !append { stopQuery(id) }
        guard enabled, connected[id] != nil, !source.paused, catalog.records[id] != nil,
              filter.source == nil || filter.source == id, !searching.contains(id) else { return }
        if let scope = filter.modelScope {
            guard !source.metadataOnly, source.policy != .blocked, scope == .local || source.policy == .any else { return }
        }
        let ids = filter.selection(in: catalog, for: source)
        if ids?.isEmpty == true { return }
        let start = results[id]?.count ?? 0
        let since = filter.days == 0 ? nil : Calendar.current.date(byAdding: .day, value: -filter.days, to: Date())
        searching.insert(id)
        queries[id] = Task {
            defer { if !Task.isCancelled { searching.remove(id); queries[id] = nil } }
            do {
                try authorize(source, filter: filter)
                let fallback = OSAllocatedUnfairLock(initialState: false)
                let began = ContinuousClock.now
                let rows = try await KnowledgeIndex.search(source, query: filter.query, limit: 21, offset: start,
                    since: since, format: filter.format, documentIDs: ids, fallback: { fallback.withLock { $0 = true } })
                guard !Task.isCancelled, connected[id] != nil else { return }
                try authorize(source, filter: filter)
                let method = source.usesHybrid && !filter.query.allSatisfy(\.isWhitespace) && !RetrievalRanking.requiresLiteral(filter.query)
                    ? (fallback.withLock { $0 } ? "임베딩 확인 필요 · 키워드 검색만 사용" : "혼합 검색 · 로컬 재정렬")
                    : "기존 키워드"
                retrievalStatus[id] = "\(method) · \(began.duration(to: .now).formatted(.units(allowed: [.milliseconds])))"
                results[id, default: []].append(contentsOf: rows.prefix(20))
                if rows.count > 20 { more.insert(id) } else { more.remove(id) }
            } catch {
                if !Task.isCancelled { handleFailure(error, source: source) }
            }
        }
    }

    func mark(_ hit: KnowledgeHit) -> KnowledgeMark { catalog.marks[hit.documentID] ?? KnowledgeMark(sourceID: hit.sourceID) }
    @discardableResult func setMark(_ hit: KnowledgeHit, _ mark: KnowledgeMark) -> Bool {
        guard connected[hit.sourceID] != nil else { return false }
        return save { $0.marks[hit.documentID] = mark.isEmpty ? nil : mark }
    }
    func link(_ items: [KnowledgeEvidence], task: UUID) {
        save { next in
            for item in items where connected[item.hit.sourceID] != nil {
                next.marks[item.hit.documentID, default: mark(item.hit)].tasks.insert(task)
                next.marks[item.hit.documentID]?.references[task] = item.hit.revision
            }
        }
    }
    // A changed passage is not a disconnected volume. Keep other documents
    // available, even when one of them was open in a preview during refresh.
    private func reconcileEvidence(in source: KnowledgeSource) async {
        let id = source.id
        var hits = evidence.filter { $0.hit.sourceID == id }.map(\.hit)
        if let preview, preview.sourceID == id, !hits.contains(preview) { hits.append(preview) }
        for hit in hits {
            do { _ = try await KnowledgeIndex.validate(hit, source: source) }
            catch {
                guard !Task.isCancelled, sources.contains(source) else { return }
                if source.folder.network, (error as? KnowledgeIssue)?.timedOut == true {
                    handleFailure(error, source: source)
                    return
                }
                self.error = "판본 또는 원문을 확인하지 못해 기존 인용을 해제했습니다. 갱신 후 다시 선택하세요."
                evidence.removeAll { $0.hit == hit }
                if preview == hit { preview = nil }
            }
        }
    }

    func removeEvidence(_ id: String) { evidence.removeAll { $0.id == id } }
    func addEvidence(_ hit: KnowledgeHit) async throws {
        _ = try await validatedURL(hit)
        guard let source = sources.first(where: { $0.id == hit.sourceID }), !source.metadataOnly,
              !hit.text.isEmpty, !evidence.contains(where: { $0.id == hit.id }) else { return }
        evidence.removeAll {
            $0.hit.sourceID == hit.sourceID && $0.hit.documentID == hit.documentID && $0.hit.revision != hit.revision
        }
        evidence.append(KnowledgeEvidence(hit: hit, sourceName: source.name, policy: source.policy))
    }
    func validatedURL(_ hit: KnowledgeHit) async throws -> URL {
        guard enabled, let source = sources.first(where: { $0.id == hit.sourceID }), !source.paused, connected[source.id] != nil else {
            throw KnowledgeIssue("저장소를 다시 연결하세요.")
        }
        try authorize(source)
        let url: URL
        do { url = try await KnowledgeIndex.validate(hit, source: source) }
        catch let issue as KnowledgeIssue where issue.timedOut && source.folder.network {
            if !Task.isCancelled, sources.contains(source) { handleFailure(issue, source: source) }
            throw issue
        }
        guard enabled, connected[source.id] != nil, sources.contains(source) else { throw KnowledgeIssue("저장소 설정이 변경되었습니다.") }
        try authorize(source)
        return url
    }
    // Historical references are independent of the basket. A policy change in
    // another window must also invalidate the in-memory registration.
    func evidenceSources() throws -> [KnowledgeSource] {
        guard enabled else { return [] }
        let saved = try file.read()
        guard saved.enabled else { return [] }
        return sources.filter { !$0.paused && !$0.metadataOnly && saved.sources.contains($0) }
    }

    func validate(_ items: [KnowledgeEvidence]) async throws {
        func current(_ item: KnowledgeEvidence) -> Bool {
            evidence.contains(item) && sources.contains {
                $0.id == item.hit.sourceID && !$0.metadataOnly && !$0.paused && $0.policy == item.policy
            }
        }
        for item in items {
            guard current(item) else { throw KnowledgeIssue("선택한 근거가 변경되었습니다.") }
            do { _ = try await validatedURL(item.hit) }
            catch {
                try Task.checkCancellation()
                evidence.removeAll { $0 == item }
                throw error
            }
        }
        let saved = try evidenceSources()
        guard items.allSatisfy({ item in current(item) && saved.contains { $0.id == item.hit.sourceID } }) else {
            throw KnowledgeIssue("근거를 다시 확인하세요.")
        }
    }
}

private final class KnowledgeMonitor {
    private final class Sink {
        let change: @Sendable () -> Void
        init(_ change: @escaping @Sendable () -> Void) { self.change = change }
    }
    private let stream: FSEventStreamRef
    init?(path: String, change: @escaping @Sendable () -> Void) {
        let sink = Sink(change)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(sink).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<Sink>.fromOpaque($0!).retain().toOpaque()) },
            release: { Unmanaged<Sink>.fromOpaque($0!).release() }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            if let info { Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue().change() }
        }
        guard let stream = withExtendedLifetime(sink, {
            FSEventStreamCreate(nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                1, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        }) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else { return nil }
    }
    deinit { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
}
