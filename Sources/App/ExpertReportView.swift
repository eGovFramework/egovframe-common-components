import SwiftUI

extension ExpertVerdict {
    var style: (String, Color) {
        switch self {
        case .ready, .satisfied: return ("checkmark.seal.fill", .green)
        case .blocked: return ("xmark.octagon.fill", .red)
        case .insufficient: return ("questionmark.diamond.fill", .orange)
        }
    }
}

extension ExpertState {
    var style: (String, Color) {
        switch self {
        case .pass: return ("checkmark.circle", .green)
        case .fail: return ("xmark.circle", .red)
        case .unknown: return ("questionmark.circle", .orange)
        }
    }
}

struct ExpertReportView: View {
    let report: ExpertReport
    let archive: ExpertArchive
    let open: (ExpertReference) -> Void
    @ViewState private var expanded: Set<String> = []
    private var previous: ExpertReport? { archive.reports.last { $0.id == report.previous } }

    var body: some View {
        Section {
            HStack(spacing: 12) {
                WBIcon(report.verdict.style.0, tint: report.verdict.style.1, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(report.verdict.rawValue + (report.target.domain.trial ? " · 시범" : "")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("\(report.target.project) · \(report.target.environment) · 규칙 v\(report.rules.version)").font(.callout)
                    Text(report.date.formatted(date: .abbreviated, time: .standard) + " 기준 · 실행 승인 아님").foregroundStyle(.secondary).font(.caption)
                }
            }
            if archive.expired(report) {
                WBNotice("정정으로 만료된 과거 판정입니다. 새 근거로 다시 검사하세요.", symbol: "clock", tint: .orange)
            }
            if let before = previous {
                let changed = report.findings.filter { current in before.findings.first { $0.id == current.id }?.state != current.state }
                Text("직전 판정 \(before.verdict.rawValue) → \(report.verdict.rawValue) · \(changed.isEmpty ? "상태 변경 없음" : changed.map { $0.rule.title }.joined(separator: ", ") + " 변경")").font(.callout)
            }
            if let first = report.findings.first(where: { $0.rule.required && $0.state == .fail }) ?? report.findings.first(where: { $0.rule.required && $0.state == .unknown }) {
                WBNotice(first.rule.title + " · " + first.rule.action, symbol: "arrow.right.circle", tint: .orange)
            }
            ForEach(report.findings) { finding in
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        if !expanded.insert(finding.id).inserted { expanded.remove(finding.id) }
                    } label: {
                        HStack {
                            Image(systemName: expanded.contains(finding.id) ? "chevron.down" : "chevron.right").frame(width: 14)
                            Text(finding.rule.title).fontWeight(.medium)
                            Text(finding.rule.required ? "필수" : "권고").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if let prior = previous?.findings.first(where: { $0.id == finding.id }), prior.state != finding.state {
                                Text(prior.state.rawValue + " →").font(.caption)
                            }
                            WBBadge(finding.state.rawValue, symbol: finding.state.style.0, tint: finding.state.style.1)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityValue(expanded.contains(finding.id) ? "펼침" : "접힘")
                    if expanded.contains(finding.id) {
                        Text("기준 · " + finding.rule.expected).fontWeight(.medium)
                        Text("\(finding.reason) · 유효 \(finding.rule.hours)시간").foregroundStyle(.secondary)
                        ForEach(finding.facts.indices, id: \.self) { i in
                            let fact = finding.facts[i]
                            Text(fact.observed + " · " + fact.date.formatted(date: .abbreviated, time: .standard)).textSelection(.enabled)
                            if let ref = fact.reference {
                                Button("원문 확인 · \(ref.location) · \(ref.revision.prefix(12))") { open(ref) }
                            } else { Text("출처 · 이 Mac의 검사 기록").foregroundStyle(.secondary) }
                        }
                        WBNotice(finding.rule.action, symbol: "arrow.clockwise")
                    }
                }.font(.callout)
            }
        } header: { WBSectionTitle("판정 결과", symbol: "checklist") }
    }
}

struct ExpertHistoryPanel: View {
    @ObservedObject var session: ExpertSession
    let projects: [Inventory.Project]
    let navigate: (Int) -> Void
    let open: (ExpertReference) -> Void
    @ViewState private var domain: ExpertDomain?
    @EnvironmentObject private var sprint: SprintStore
    private var selected: UUID? { session.historySelection }
    @ViewState private var status = ""
    @ViewState private var search = ""
    @ViewState private var limit = 20
    @ObservedObject private var library = KnowledgeStore.shared

    var body: some View {
        let matches = session.archive.reports.reversed().filter { row in
            (domain == nil || row.target.domain == domain) && (search.isEmpty ||
                [row.target.project, row.target.commit, row.target.build, row.verdict.rawValue, row.target.environment].contains { $0.localizedStandardContains(search) })
        }
        Section {
            HStack {
                TextField("프로젝트, 커밋, 빌드, 판정 검색", text: $search).textFieldStyle(.roundedBorder)
                Picker("분야", selection: $domain) {
                    Text("모든 분야").tag(ExpertDomain?.none)
                    ForEach(ExpertDomain.allCases, id: \.self) { Text($0.displayTitle).tag(Optional($0)) }
                }.fixedSize()
            }
            if matches.isEmpty {
                WBNotice("일치하는 판정이 없습니다. 진단에서 대상을 선택하고 검사하세요.")
                Button("진단 열기") { navigate(WorkPage.expert.rawValue) }
            }
            ForEach(matches.prefix(limit)) { report in
                Button { session.historySelection = report.id; status = "" } label: {
                    HStack {
                        WBIcon(report.target.domain.symbol, tint: .indigo)
                        VStack(alignment: .leading) {
                            Text(report.target.domain.displayTitle + " · " + report.target.project).lineLimit(1)
                            Text(report.date.formatted(date: .abbreviated, time: .standard) + " · v\(report.rules.version) · " + report.target.environment).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if session.archive.expired(report) {
                            WBBadge("정정 만료", symbol: "clock", tint: .orange)
                        } else {
                            WBBadge(report.verdict.rawValue, symbol: report.verdict.style.0, tint: report.verdict.style.1)
                        }
                        Image(systemName: selected == report.id ? "checkmark" : "chevron.right")
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if matches.count > limit { Button("기록 더 보기") { limit += 20 } }
        } header: { WBSectionTitle("이 Mac의 판정 \(matches.count)건", symbol: "clock.arrow.circlepath") }
        if let report = matches.first(where: { $0.id == selected }) ?? matches.first {
            Section {
                if !report.target.commit.isEmpty { LabeledContent(report.target.artifact == "edition" ? "자료 판본" : "커밋", value: report.target.commit).textSelection(.enabled) }
                if !report.target.build.isEmpty { LabeledContent("빌드", value: report.target.build) }
                LabeledContent("대상 ID", value: String(report.target.fingerprint.prefix(16))).textSelection(.enabled)
                WBNotice("과거 판정입니다. 현재 배포 판단이나 작업 승인에는 새 검사가 필요합니다.")
                HStack {
                    Button("근거 다시 확인") {
                        session.perform {
                            let facts = await ExpertReference.revalidated(report.findings.flatMap(\.facts), in: library)
                            try Task.checkCancellation()
                            let current = ExpertEngine.evaluate(target: report.target, rules: session.archive.current(report.target.domain), facts: facts, at: Date())
                            session.historySelection = report.id
                            status = "기록된 관측값과 현재 근거 기준 · " + current.verdict.rawValue + " (실시간 검사는 미실행)"
                        }
                    }.disabled(session.loading || session.archive.expired(report))
                    Button("재검사 준비") { restore(report) }.disabled(session.loading)
                }
                if selected == report.id && !status.isEmpty && !session.archive.expired(report) { Text(status) }
                ForEach(report.findings) { finding in
                    if let id = sprint.data.expertTaskID(reportID: report.id, ruleID: finding.id),
                       let task = sprint.data.tasks.first(where: { $0.id == id }) {
                        Button("연결 작업 열기 · \(task.title) · \(task.status)") {
                            sprint.selectedSprint = task.sprintID; sprint.selectedTask = id; sprint.section = .schedule
                            navigate(WorkPage.sprint.rawValue)
                        }
                    }
                }
            }
            ExpertReportView(report: report, archive: session.archive, open: open).id(report.id)
            ExpertCorrectionPanel(report: report, session: session, library: library, open: open).id(report.id)
            if session.archive.expired(report) {
                ExpertWork(report: session.archive.recheckTasks(report), store: sprint, projects: projects,
                           validate: { try session.validateCorrection(report) }, navigate: navigate)
            }
        }
    }

    private func restore(_ report: ExpertReport) {
        let target = report.target
        var next = ExpertInput()
        next.domain = target.domain; next.environment = target.environment
        if !target.projectID.isEmpty {
            guard let project = projects.first(where: { ExpertTarget.digest($0.path) == target.projectID }) else {
                session.message = "기존 프로젝트를 찾을 수 없습니다. 프로젝트 목록을 확인하세요."; return
            }
            next.path = project.path
        }
        if target.artifact == "edition" {
            next.subject = target.project; next.edition = target.commit
        } else { next.commit = target.commit }
        if target.domain == .release { next.build = target.build }
        if target.domain == .model { next.endpoint = session.endpoints.first { ExpertTarget.digest($0.base) == target.artifact }?.base ?? "" }
        session.input = next
        let refs = report.findings.flatMap(\.facts).compactMap(\.reference)
        session.restoreEvidence(refs, from: library.evidence)
        session.message = "검사할 앱·서버와 근거를 다시 확인하세요. 바구니에 없는 기록은 지식 검색에서 다시 담아야 합니다."
        navigate(WorkPage.expert.rawValue)
    }
}
