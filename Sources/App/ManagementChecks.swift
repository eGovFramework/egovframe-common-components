import Foundation

// References contain only stable, allow-listed destinations. Never persist a host, path or CLI reply.
enum ManagementCheck: String, CaseIterable, Identifiable {
    case dotfiles, agents, workbench, packages, notification, accounts, installation, configuration, remote, update
    var id: String { rawValue }
    var link: String { "maru://management/" + rawValue }
    static func resolve(_ link: String) -> Self? { allCases.first { $0.link == link } }
    var repository: String? {
        switch self {
        case .dotfiles: return "chezmoi-dotfiles"
        case .agents: return "agent-workbench"
        case .workbench: return "maru-workbench"
        default: return nil
        }
    }
    var title: String {
        switch self {
        case .dotfiles, .agents, .workbench: return (repository ?? "구성 저장소") + " 연결 확인"
        case .packages: return "개발 도구 설치 상태 확인"
        case .notification: return "스프린트 알림 권한 확인"
        case .accounts: return "업무 계정 접근 확인"
        case .installation: return "중단된 설치 작업 검토"
        case .configuration: return "저장한 구성의 누락 항목 확인"
        case .remote: return "원격 도구 상태 재점검"
        case .update: return "구성 저장소 업데이트 검토"
        }
    }
    var route: Int {
        switch self {
        case .dotfiles, .agents, .workbench, .update: return 5
        case .packages, .installation, .configuration: return 10
        case .notification: return WorkPage.macPreferences.rawValue
        case .accounts: return 9
        case .remote: return 28
        }
    }
    func register(in data: inout SprintData) throws -> UUID {
        guard !data.tasks.contains(where: { $0.externalID == link }) else {
            throw SprintIssue("이미 등록된 점검입니다. 기존 작업을 확인하세요.")
        }
        guard !data.trash.contains(where: { $0.tasks.contains { $0.externalID == link } }) else {
            throw SprintIssue("휴지통에 같은 점검이 있습니다. 복원하거나 영구 삭제한 뒤 다시 시도하세요.")
        }
        let task = SprintTask(project: "", title: title, externalID: link)
        try SprintSchedule.saveTask(task, replacing: nil, in: &data)
        return task.id
    }
}

struct ManagementFinding: Identifiable {
    enum Priority: Int { case blocked, interrupted, optional }
    let id: ManagementCheck
    let priority: Priority
    let evidence, action: String
    var focus: Operations.Focus?
    var target: String? = nil
}

struct ManagementAssessment {
    enum AccountState: Equatable {
        case denied, failed, unknown, checked(Int)
        var label: String {
            switch self {
            case .denied: return "전체 디스크 접근 확인 필요"
            case .failed: return "조회 실패 · 마지막 결과와 다를 수 있음"
            case .unknown: return "접근 미확인 · 계정 수 판단 보류"
            case .checked(let count): return "최근 조회 \(count)개"
            }
        }
        @MainActor init(_ model: OfficeModel) {
            if model.requiresFullDiskAccess { self = .denied }
            else if model.stale || !model.error.isEmpty { self = .failed }
            else if let data = model.data, !data.accounts.isEmpty { self = .checked(data.accounts.count) }
            else { self = .unknown }
        }
    }
    private(set) var findings = [ManagementFinding]()
    private(set) var unchecked = [String]()
    private(set) var checked = Set<ManagementCheck>()

    init(plan: InstallPlan?, stale: Bool, accounts: AccountState, notifications: SettingObservation?,
         reminders: Bool, remoteFailures: Int, remoteUnchecked: Int, backupsKnown: Bool) {
        if let plan, !stale {
            for check in [ManagementCheck.dotfiles, .agents, .workbench] {
                guard let name = check.repository else { continue }
                if let repo = plan.repos.first(where: { $0.id == name }) {
                    checked.insert(check)
                    if repo.status.contains("확인 필요") {
                        findings.append(.init(id: check, priority: .blocked, evidence: "main이 아니거나 로컬 변경이 있어 동기화할 수 없습니다.", action: "변경 확인"))
                    }
                } else {
                    let reason = plan.errors.first { $0.contains(name) } ?? ""
                    let hint: String
                    if plan.unlinked?.contains(name) == true { hint = "미연결 · 기존 폴더를 선택하거나 새로 복제하세요." }
                    else if reason.contains("origin") { hint = "origin 불일치 · 기존 폴더를 덮어쓰지 않습니다." }
                    else if reason.contains("Git 작업 실패") { hint = "Git 조회 실패 · 인증과 main 브랜치, 네트워크를 확인하세요." }
                    else if reason.contains("경로") || reason.contains("폴더") || reason.contains("저장소가 없") { hint = "저장한 위치에 연결할 수 없습니다. 기존 폴더를 확인하세요." }
                    else { hint = "경로 또는 Git 상태 미확인 · 로컬 연결을 확인하세요." }
                    findings.append(.init(id: check, priority: .blocked, evidence: hint, action: "연결 검토"))
                }
            }
            if plan.rows.isEmpty { unchecked.append("도구 구성") }
            else {
                let required = plan.rows.filter { $0.suggested == true && $0.presence == "missing" }
                let unknown = plan.rows.filter { $0.presence == "unknown" || $0.presence == nil }.count
                if unknown > 0 { unchecked.append("도구 \(unknown)개") }
                else { checked.insert(.packages) }
                if !required.isEmpty {
                    findings.append(.init(id: .packages, priority: .blocked, evidence: "권장 도구 \(required.count)개 미설치 · " + required.prefix(3).map(\.id).joined(separator: ", "), action: "설치 검토"))
                }
            }
            if let batch = plan.batches.first(where: { !$0.retry.isEmpty || !$0.pending.isEmpty || $0.status == "복구 확인 필요" }) {
                let status = batch.status ?? "상태 미확인"
                let next = batch.retry.isEmpty ? "결과 재확인 필요" : "재시도 후보 \(batch.retry.count)개"
                findings.append(.init(id: .installation, priority: .interrupted, evidence: "\(status) · \(next)", action: "기록 검토", focus: .batch(batch.id)))
            } else if plan.changing != true && plan.errors.isEmpty { checked.insert(.installation) }
            if let saved = plan.selections.first, !plan.rows.isEmpty {
                let diff = plan.comparison(with: saved)
                if !diff.missing.isEmpty {
                    findings.append(.init(id: .configuration, priority: .interrupted, evidence: "최근 기준에서 \(diff.missing.count)개 누락", action: "차이 검토", focus: .selection(saved.id)))
                } else if diff.unknown.isEmpty { checked.insert(.configuration) }
            }
            if let repo = plan.repos.first(where: \.update) {
                findings.append(.init(id: .update, priority: .optional, evidence: repo.id + " · 마지막으로 가져온 main 기준", action: "업데이트 검토", target: repo.id))
            }
            if !plan.errors.isEmpty { unchecked.append("구성 경고 \(plan.errors.count)건") }
        } else { unchecked.append("최신 로컬 구성") }
        if !backupsKnown { unchecked.append("앱 백업") }
        switch accounts {
        case .denied, .failed:
            findings.append(.init(id: .accounts, priority: .blocked, evidence: accounts.label, action: "계정 점검"))
        case .unknown: unchecked.append("업무 계정")
        case .checked: checked.insert(.accounts)
        }
        if notifications?.state == .needsPermission && reminders {
            findings.append(.init(id: .notification, priority: .blocked, evidence: "앱 알림 켬 · 시스템 \(notifications?.value ?? "미확인")", action: "권한 확인"))
        } else if notifications?.state == .known { checked.insert(.notification) }
        else if notifications?.state != .needsPermission { unchecked.append("시스템 알림") }
        if remoteUnchecked > 0 { unchecked.append("원격 \(remoteUnchecked)곳") }
        if remoteFailures > 0 {
            findings.append(.init(id: .remote, priority: .interrupted, evidence: "최근 점검에서 \(remoteFailures)곳 확인 필요 · 자동 재시도 안 함", action: "원격 점검"))
        } else if remoteUnchecked == 0 { checked.insert(.remote) }
        findings.sort { $0.priority.rawValue < $1.priority.rawValue }
    }

    func result(_ check: ManagementCheck) -> String {
        if findings.contains(where: { $0.id == check }) { return "조치 필요" }
        return checked.contains(check) ? "점검 통과" : "재확인 필요"
    }
}
