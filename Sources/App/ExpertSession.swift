import SwiftUI
import Security

struct ExpertInput: Equatable {
    var domain = ExpertDomain.release
    var path = ""
    var commit = ""
    var app = Bundle.main.bundleURL
    var build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    var environment = "개발환경"
    var endpoint = ""
    var subject = ""
    var edition = ""

    var standalone: Bool { domain.fieldReview && path.isEmpty }

    var project: URL { URL(fileURLWithPath: path.isEmpty ? "/" : path, isDirectory: true) }
    var needsProject: Bool { domain == .development || domain.usesEvidence }
    var ready: Bool {
        switch domain {
        case .network: return true
        case .model: return !endpoint.isEmpty
        case .development, .video, .image, .embedded, .reversing, .legal, .publicData:
            if standalone {
                return [subject, edition].allSatisfy {
                    !$0.isEmpty && $0.utf8.count <= 128 && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) &&
                    $0.rangeOfCharacter(from: .controlCharacters) == nil && !$0.contains("/")
                }
            }
            return !path.isEmpty && !commit.isEmpty
        case .release:
            return !build.isEmpty && build.utf8.count <= 64 && build.allSatisfy { $0.isNumber || $0 == "." } &&
                [40,64].contains(commit.count) && commit.allSatisfy(\.isHexDigit)
        }
    }

    func target() throws -> ExpertTarget {
        guard ready else { throw KnowledgeIssue("진단 대상과 빌드·커밋을 확인하세요.") }
        if standalone {
            return ExpertTarget(domain: domain, project: subject, projectID: "", commit: edition, build: "",
                                environment: environment, artifact: "edition")
        }
        let name = needsProject ? (path.isEmpty ? app.deletingPathExtension().lastPathComponent : project.lastPathComponent) : "이 Mac"
        let identity: String
        switch domain {
        case .release:
            var code: SecStaticCode?
            var info: CFDictionary?
            if SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
               SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
               let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data {
                identity = hash.base64EncodedString()
            } else { identity = "unsigned" }
        case .model: identity = ExpertTarget.digest(endpoint)
        default: identity = ""
        }
        return ExpertTarget(domain: domain, project: name, projectID: needsProject && !path.isEmpty ? ExpertTarget.digest(path) : "",
                            commit: needsProject ? commit.lowercased() : "", build: domain == .release ? build : "",
                            environment: environment, artifact: identity)
    }
}

@MainActor final class ExpertSession: ObservableObject {
    @Published var input = ExpertInput() {
        didSet {
            if input != oldValue { active = nil; message = "" }
            if input.domain != oldValue.domain { clearEvidence() }
        }
    }
    @Published var endpoints: [LLMEndpoint] = []
    @Published var historySelection: UUID?
    @Published private(set) var archive = ExpertArchive()
    @Published private(set) var active: ExpertReport?
    @Published var message = ""
    @Published private(set) var loading = false
    @Published private(set) var readError = ""
    @Published private(set) var selectedEvidence: Set<ExpertReference> = [] {
        didSet { if selectedEvidence != oldValue, active?.target.domain.usesEvidence == true { active = nil } }
    }
    @Published private(set) var unavailableEvidence: Set<ExpertReference> = []
    private let file: ExpertArchiveFile
    private var job: Task<Void,Never>?
    private var generation = UUID()

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MARU WorkBench/expert", isDirectory: true)) {
        file = ExpertArchiveFile(directory: directory)
    }

    func restoreEvidence(_ references: [ExpertReference], from basket: [KnowledgeEvidence]) {
        selectedEvidence = Set(references)
        unavailableEvidence = []
        reconcileEvidence(basket)
    }

    func reconcileEvidence(_ basket: [KnowledgeEvidence]) {
        guard !selectedEvidence.isEmpty else { return }
        let missing = selectedEvidence.subtracting(basket.map(ExpertReference.init))
        guard !missing.isEmpty else { return }
        selectedEvidence.subtract(missing)
        unavailableEvidence.formUnion(missing)
    }

    func replacement(for item: KnowledgeEvidence) -> ExpertReference? {
        unavailableEvidence.first {
            $0.sourceID == item.hit.sourceID && $0.documentID == item.hit.documentID &&
                $0.offset == item.hit.offset && $0.revision != item.hit.revision
        }
    }

    func select(_ item: KnowledgeEvidence, enabled: Bool) {
        let reference = ExpertReference(item)
        if enabled {
            unavailableEvidence.remove(reference)
            if let old = replacement(for: item) { unavailableEvidence.remove(old) }
            selectedEvidence.insert(reference)
        } else {
            selectedEvidence.remove(reference)
        }
    }

    func clearEvidence() {
        selectedEvidence.removeAll()
        unavailableEvidence.removeAll()
    }

    func matchesSelection(_ items: [KnowledgeEvidence], in basket: [KnowledgeEvidence]) -> Bool {
        selectedEvidence == Set(items.map(ExpertReference.init)) && items.allSatisfy(basket.contains)
    }

    func reload() {
        do {
            let current = try file.read()
            if current != archive { archive = current; active = nil }
            readError = ""
        } catch { readError = error.localizedDescription; active = nil }
    }

    func publish(_ proposal: ExpertRules) throws {
        var next = archive
        try next.publish(proposal)
        try file.save(next, replacing: archive)
        archive = next
        if active?.target.domain == proposal.domain { active = nil }
    }

    func approveCorrection(report: ExpertReport, old: ExpertReference, replacement: KnowledgeEvidence,
                           reviewer: String, reason: String, library: KnowledgeStore) async throws {
        let reference = ExpertReference(replacement)
        let resolved = try await reference.resolve(in: library)
        try Task.checkCancellation()
        guard resolved == replacement, library.evidence.contains(resolved) else {
            throw KnowledgeIssue("정정 근거가 변경되었습니다. 새 판본을 다시 검토하세요.")
        }
        var next = archive
        try next.correct(report: report, old: old, replacement: resolved, reviewer: reviewer, reason: reason, at: Date())
        try file.save(next, replacing: archive)
        archive = next
        if let active, next.expired(active) { self.active = nil }
        if selectedEvidence.remove(old) != nil { unavailableEvidence.insert(old) }
        message = "정정 판본을 승인했습니다. 관련 판정만 만료됐습니다. 재검사에서 새 근거를 선택하세요."
    }

    func validateCorrection(_ report: ExpertReport) throws {
        guard archive.expired(report), try file.read() == archive else {
            throw KnowledgeIssue("정정 이력이 변경되었습니다. 다시 불러오세요.")
        }
    }

    func cancel() {
        generation = UUID(); job?.cancel(); job = nil; loading = false
    }

    func perform(_ body: @escaping @MainActor () async throws -> Void) {
        guard !loading else { return }
        let token = UUID()
        generation = token; loading = true; message = ""
        job = Task {
            defer { if generation == token { loading = false; job = nil } }
            do { try await body() }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    func evaluate(_ snapshot: ExpertInput, items: [KnowledgeEvidence], library: KnowledgeStore) async throws {
        let target = try snapshot.target()
        let rules = archive.current(target.domain)
        let previous = archive.reports.last { $0.target == target }
        let endpoint = endpoints.first { $0.base == snapshot.endpoint }
        if target.domain == .model && endpoint == nil { throw KnowledgeIssue("등록된 서버를 다시 선택하세요.") }
        if target.domain.usesEvidence && target.domain != .development && !snapshot.path.isEmpty {
            guard try await ExpertProbe.head(snapshot.project).lowercased() == target.commit else { throw KnowledgeIssue("프로젝트 커밋이 바뀌었습니다. HEAD를 다시 확인하세요.") }
        }
        var facts = try await ExpertProbe.run(target: target, project: snapshot.project, app: snapshot.app, endpoint: endpoint)
        if target.domain.usesEvidence {
            let stamp = Date()
            for item in items {
                let resolved = try await ExpertReference(item).resolve(in: library)
                guard resolved == item else { throw KnowledgeIssue("근거가 변경되었습니다. 바구니에서 다시 선택하세요.") }
                let imported = ExpertReceipt.facts(resolved, target: target, at: stamp)
                guard !imported.isEmpty else { throw KnowledgeIssue("대상·판본·시각에 맞는 WB1 검사 기록이 없는 구절입니다. 근거 선택을 확인하세요.") }
                facts += imported
            }
        }
        try Task.checkCancellation()
        guard input == snapshot, try input.target() == target,
              !target.domain.usesEvidence || matchesSelection(items, in: library.evidence) else {
            throw KnowledgeIssue("검사 중 대상 또는 선택 근거가 바뀌었습니다.")
        }
        let report = ExpertEngine.evaluate(target: target, rules: rules, facts: facts, at: Date(), previous: previous?.id)
        if items.contains(where: { archive.correction(ExpertReference($0)) != nil }) {
            throw KnowledgeIssue("정정된 근거입니다. 승인된 새 판본을 선택하세요.")
        }
        var next = archive
        try next.append(report)
        try file.save(next, replacing: archive)
        archive = next; active = report; historySelection = report.id
    }

    func validate(_ report: ExpertReport, library: KnowledgeStore) async throws {
        let changed = KnowledgeIssue("대상·규칙·근거가 변경되었거나 만료됐습니다. 다시 검사한 뒤 승인하세요.")
        if report.target.domain.usesEvidence && !input.path.isEmpty {
            guard try await ExpertProbe.head(input.project).lowercased() == report.target.commit else { throw changed }
        }
        if report.target.domain == .model {
            guard let endpoint = endpoints.first(where: { $0.base == input.endpoint }),
                  try await ExpertProbe.endpoints().contains(where: { $0.id == endpoint.id && $0.models == endpoint.models && $0.transport == endpoint.transport }) else { throw changed }
        }
        let facts = report.findings.flatMap(\.facts)
        let checked = await ExpertReference.revalidated(facts, in: library)
        let current = ExpertEngine.evaluate(target: report.target, rules: report.rules, facts: checked, at: Date(), previous: report.previous)
        try Task.checkCancellation()
        guard active?.id == report.id, !archive.expired(report), try input.target() == report.target, checked == facts,
              current.findings == report.findings, try file.read() == archive else { throw changed }
    }
}
