import SwiftUI

@MainActor struct ManagementOverview: View {
    @ObservedObject var ops: Operations
    @ObservedObject var store: SprintStore
    @ObservedObject var office: OfficeModel
    let navigate: (Int) -> Void
    @EnvironmentObject private var model: Model
    @ObservedObject private var mac = MacPreferencesStore.shared
    @ObservedObject private var remote = ManagementRemoteStatus.shared
    @AppStorage("sprintRemindersEnabled") private var reminders = false
    @AppStorage("management.skipSetup") private var skipSetup = false
    @ViewState private var expanded = false
    @ViewState private var proposal: ManagementCheck?
    @ViewState private var notice = ""
    @ViewState private var report: ManagementDiagnostics?
    @Environment(\.scenePhase) private var phase

    private var plan: InstallPlan? { ops.plan?.profile == ops.profile ? ops.plan : nil }
    private var assessment: ManagementAssessment {
        ManagementAssessment(plan: plan, stale: !ops.error.isEmpty, accounts: .init(office), notifications: mac.observations[.notifications], reminders: reminders,
                             remoteFailures: remote.rows.filter(\.needsAttention).count,
                             remoteUnchecked: remote.rows.isEmpty ? 1 : remote.rows.filter { !$0.verified }.count,
                             backupsKnown: ops.appBackups != nil)
    }

    var body: some View {
        if plan == nil && ops.busy { WBLoading("이 Mac의 환경 확인 중…") }
        else {
            let assessment = assessment
            let history = ManagementEvent.recent(plan: plan, apps: ops.appBackups, settings: mac.history, observations: mac.observations)
            header
                .onChange(of: ops.checkedAt, initial: true) { _, _ in
                    mac.refresh()
                    remote.reload()
                }
                .task(id: phase == .active && plan?.changing == true && !ops.busy) {
                    if phase == .active && plan?.changing == true && !ops.busy { await ops.watchChanges() }
                }
                .sheet(item: $proposal) { check in sprintPreview(check) }
                .sheet(item: $report) { ManagementDiagnosticsSheet(report: $0) }
            if let plan, plan.repos.isEmpty && !skipSetup && ops.error.isEmpty {
                Section("이 Mac에서 시작하기") {
                    Text("기존 폴더와 연결 주소를 확인하고, 설치할 도구와 권한을 검토하세요. 승인한 항목만 적용한 뒤 다시 점검합니다.")
                    HStack {
                        Button("초기 설정 마법사") { navigate(WorkPage.setup.rawValue) }.buttonStyle(.borderedProminent)
                        Button("나중에 설정") { skipSetup = true }
                    }
                }
            }
            attention(assessment)
            PeerOverview(sync:PeerSync.shared,navigate:navigate)
            composition
            targets
            recent(history)
            ManagementTransferPanel(ops: ops, navigate: navigate)
            Section("진단 자료") {
                Button("전문가 진단 열기", systemImage: "checkmark.seal") { navigate(WorkPage.expert.rawValue) }
                Button("범위와 가린 내용 검토…", systemImage: "doc.text.magnifyingglass") {
                    report = ManagementDiagnostics(assessment: assessment, events: history, inspected: ops.error.isEmpty ? ops.checkedAt : nil,
                                                   launch: PerformanceMonitor.shared.launchMilliseconds, generated: Date())
                }
            }
        }
    }

    private var header: some View {
        Section {
            HStack(spacing: 12) {
                WBIcon("desktopcomputer", size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text("환경 개요").font(.title2.bold())
                    Text("로컬 · 이 Mac · " + (ops.checkedAt?.formatted(date: .abbreviated, time: .standard) ?? "아직 확인하지 않음"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if ops.busy { WBInlineProgress("확인 중…") }
                else {
                    Button("다시 확인", systemImage: "arrow.clockwise") {
                        WorkbenchCache.shared.invalidate()
                        ops.load()
                    }.help("로컬 구성만 다시 조회합니다. 원격에 접속하지 않습니다.")
                }
            }
            if !ops.error.isEmpty {
                WBNotice(plan == nil ? "로컬 환경 확인 실패 · 개발 환경의 점검 결과를 확인하세요." : "새로 확인하지 못했습니다. 아래는 마지막으로 확인한 결과입니다.", symbol: "exclamationmark.triangle", tint: .orange)
                Button("개발 환경 열기") { navigate(10) }
            }
            if plan?.changing == true || ops.total > 0 {
                Button("진행 중인 작업 보기 · 개발 환경") { navigate(10) }
            }
            ForEach(remote.rows, id: \.id) { row in
                Button {
                    navigate(28)
                } label: {
                    HStack {
                        Image(systemName: "server.rack").foregroundStyle(.secondary)
                        Text(row.alias.hasPrefix("원격") ? row.alias : "원격 · " + row.alias).fontWeight(.medium)
                        Spacer()
                        Text(row.status + (row.checked.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))
                            .font(.callout).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if remote.rows.isEmpty { Button("원격 · 등록 상태 미확인") { navigate(28) } }
        }
    }

    @ViewBuilder private func attention(_ assessment: ManagementAssessment) -> some View {
        let items = assessment.findings
        Section {
            if items.isEmpty {
                if !assessment.checked.isEmpty { Label("확인한 항목에 문제가 없습니다", systemImage: "checkmark.circle") }
                else { Text("판단할 수 있는 점검 결과가 없습니다.") }
            }
            ForEach(items.prefix(expanded ? items.count : 3)) { finding in
                Button { open(finding) } label: {
                    HStack(spacing: 12) {
                        priorityIcon(finding.priority)
                        VStack(alignment: .leading, spacing: 4) {
                            Text((finding.id == .remote ? "원격" : "로컬") + " · " + finding.id.title).fontWeight(.semibold)
                            Text(finding.evidence).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        Text(finding.action).foregroundStyle(.tint)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.padding(.vertical, 3).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if items.count > 3 { Button(expanded ? "세 건만 보기" : "모두 보기 · \(items.count)건") { expanded.toggle() } }
            let failures = items.filter { $0.priority != .optional }
            if !failures.isEmpty {
                Menu("점검을 스프린트로 보내기…") {
                    ForEach(failures) { item in Button(item.id.title) { proposal = item.id } }
                }.fixedSize().disabled(ops.busy || plan?.changing == true)
            }
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
            let tasks = store.data.tasks.filter { ManagementCheck.resolve($0.externalID ?? "") != nil }
            if !tasks.isEmpty {
                DisclosureGroup("연결된 점검 작업 · \(tasks.count)건") {
                    ForEach(tasks) { task in
                        if let check = ManagementCheck.resolve(task.externalID ?? "") {
                            Button { openTask(task) } label: {
                                HStack {
                                    Text(check.title)
                                    Spacer()
                                    Text("작업 \(task.status) · \(assessment.result(check))").foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                    Text("점검 결과는 작업 상태를 변경하지 않습니다. 원격은 원격 도구에서 직접 다시 확인하세요.").font(.caption)
                }
            }
        } header: { WBSectionTitle("먼저 해결할 일", symbol: "checklist") }
        footer: {
            if !assessment.unchecked.isEmpty { Text("미확인 · " + assessment.unchecked.joined(separator: " / ")) }
        }
    }

    private func priorityIcon(_ priority: ManagementFinding.Priority) -> some View {
        switch priority {
        case .blocked: return WBIcon("exclamationmark.triangle", tint: .orange)
        case .interrupted: return WBIcon("arrow.counterclockwise.circle", tint: .purple)
        case .optional: return WBIcon("arrow.down.circle", tint: .blue)
        }
    }
    private func open(_ item: ManagementFinding) {
        if let name = item.target ?? item.id.repository { model.navigate(5, repository: name); return }
        if item.id == .notification { mac.focus(.notifications) }
        if item.id.route == 10 { ops.focus = item.focus }
        navigate(item.id.route)
    }

    private var composition: some View {
        Section {
            if let plan, let saved = plan.selections.first, !plan.rows.isEmpty {
                let diff = plan.comparison(with: saved)
                HStack {
                    WBMetric("누락", value: "\(diff.missing.count)개", symbol: "minus.circle", tint: .orange)
                    WBMetric("버전 다름", value: "\(diff.changed.count)개", symbol: "arrow.left.arrow.right")
                    WBMetric("추가됨", value: "\(diff.added.count)개", symbol: "plus.circle", tint: .teal)
                    WBMetric("확인 불가", value: "\(diff.unknown.count)개", symbol: "questionmark.circle", tint: .secondary)
                }
                Button("저장 기준과 비교 · " + (ManagementEvent.date(saved.id)?.formatted() ?? "최근 기록")) {
                    ops.focus = .selection(saved.id)
                    navigate(10)
                }
            } else {
                Text(plan?.rows.isEmpty != false ? "도구 목록을 확인할 수 없습니다." : "이 프로필에 저장한 기준이 없습니다. 현재 구성을 검토한 후 기준을 저장하세요.").foregroundStyle(.secondary)
                Button("현재 구성 검토") { navigate(10) }
            }
        } header: { WBSectionTitle(plan.map { "환경 구성 · " + $0.profileName } ?? "환경 구성", symbol: "shippingbox") }
    }

    private var targets: some View {
        Section("권한과 정책") {
            LabeledContent("알림 · 시스템", value: mac.observations[.notifications]?.value ?? "미확인")
            Button("스프린트 알림 · " + (reminders ? "켬" : "끔")) { store.section = .today; navigate(WorkPage.sprint.rawValue) }
            Button("업무 계정 · " + ManagementAssessment.AccountState(office).label) { navigate(9) }
            ForEach(MacSetting.allCases.filter { mac.observations[$0]?.state == .managed }) { item in
                Label(item.descriptor.title + " · 관리자 제한", systemImage: "lock")
            }
            Button("정책 확인") { navigate(25) }
        }
    }

    @ViewBuilder private func recent(_ history: [ManagementEvent]) -> some View {
        Section {
            if history.isEmpty { Text("확인된 변경 기록이 없습니다.").foregroundStyle(.secondary) }
            if ops.backupFailure { Text("이전 설치본을 조회하지 못했습니다. 앱 업데이트·복구에서 다시 확인하세요.") }
            ForEach(history.prefix(5)) { event in
                VStack(alignment: .leading, spacing: 5) {
                    Text("이 Mac · \(event.source.rawValue) · \(event.result)").fontWeight(.medium)
                    Text(event.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                    Text(event.explanation).font(.callout).foregroundStyle(.secondary)
                    Button("변경 내용 보기") {
                        if event.source == .setting {
                            mac.requestedHistory = UUID(uuidString: event.reference)
                            navigate(WorkPage.macPreferences.rawValue)
                        } else {
                            ops.focus = event.focus
                            navigate(event.source == .app ? WorkPage.app.rawValue : 10)
                        }
                    }.accessibilityLabel(event.source.rawValue + " " + event.date.formatted() + " 변경 내용 보기")
                }
            }
        } header: { WBSectionTitle("최근 변경과 복구", symbol: "clock.arrow.circlepath") }
    }

    private func openTask(_ task: SprintTask) {
        store.section = .schedule
        store.selectedSprint = task.sprintID
        store.selectedTask = task.id
        navigate(WorkPage.sprint.rawValue)
    }
    private func sprintPreview(_ check: ManagementCheck) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("스프린트 작업 미리보기").font(.title2.bold())
            Text(check.title).font(.headline)
            Text(check.link).font(.body.monospaced()).textSelection(.enabled)
            Text("개인 수신함에 제목과 환경 개요 링크만 저장합니다. 작업을 예약해도 변경을 실행하지 않습니다.").fixedSize(horizontal: false, vertical: true)
            if let existing = store.data.tasks.first(where: { $0.externalID == check.link }) {
                Text("이미 등록된 점검입니다 · " + existing.status)
                Button("기존 작업 보기") { proposal = nil; openTask(existing) }
            } else {
                Button("승인하고 작업 1건 만들기") {
                    if store.update({ _ = try check.register(in: &$0) }) { notice = "개인 수신함에 점검 작업 1건을 만들었습니다." }
                    else { notice = store.error }
                    proposal = nil
                }.disabled(ops.busy || !assessment.findings.contains { $0.id == check })
            }
            Button("취소") { proposal = nil }.keyboardShortcut(.cancelAction)
        }.padding(24).frame(width: 430)
    }
}
