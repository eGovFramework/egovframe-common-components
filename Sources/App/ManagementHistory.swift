import Foundation

struct ManagementEvent: Identifiable {
    enum Source: String, Codable { case app = "앱 백업", terminal = "터미널 백업", install = "도구 설치", remove = "도구 제거", setting = "Mac 설정" }
    let date: Date
    let source: Source
    let reference: String
    let result: String
    let explanation: String
    let focus: Operations.Focus?
    var id: String { source.rawValue + reference }

    private static let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSSSSS"
        return formatter
    }()
    static func date(_ id: String) -> Date? {
        if id.utf8.count == 15 { return timestamp.date(from: id + "-000000") }
        guard id.utf8.count == 22 else { return nil }
        return timestamp.date(from: id)
    }

    static func recent(plan: InstallPlan?, apps: [String]?, settings: [ChangeSet], observations: [MacSetting: SettingObservation]) -> [Self] {
        var events = [Self]()
        for id in apps ?? [] {
            guard let date = date(id) else { continue }
            events.append(.init(date: date, source: .app, reference: id, result: "이전 설치본 보관", explanation: "서명·버전 확인 후 앱만 복원할 수 있습니다. 작업 데이터는 유지됩니다.", focus: .app(id)))
        }
        for id in plan?.backups ?? [] {
            guard let date = date(id) else { continue }
            events.append(.init(date: date, source: .terminal, reference: id, result: "설정 보관", explanation: "무결성과 변경 파일을 비교합니다. 복원 전 현재 설정을 백업합니다.", focus: .terminal(id)))
        }
        for batch in plan?.batches ?? [] {
            guard let date = date(batch.finished ?? batch.id) else { continue }
            let status: String
            switch batch.status {
            case "완료", "진행 중", "중단", "일부 성공", "실패", "되돌림 완료", "복구 확인 필요": status = batch.status ?? "확인 필요"
            default: status = "상세 기록 확인 필요"
            }
            let reason = batch.undo ? "설치 영수증과 일치하는 \(batch.owned.count)개를 검토할 수 있습니다." : "현재 프로필에 일치하는 전체 설치 기록이 없어 자동 복구할 수 없습니다. 개발 환경에서 개별 상태를 확인하세요."
            events.append(.init(date: date, source: batch.action == "remove" ? .remove : .install, reference: batch.id, result: status, explanation: reason, focus: .batch(batch.id)))
        }
        let changes = settings.flatMap(\.changes)
        let restored = Set(changes.compactMap { $0.result == .verified ? $0.restoring : nil })
        for change in changes {
            let reason: String
            if restored.contains(change.id) { reason = "이미 복원했습니다." }
            else if change.undo(at: Date()) == nil { reason = "실패·복원 또는 만료된 변경은 되돌릴 수 없습니다." }
            else if observations[change.setting]?.original != change.after { reason = "현재 값이 다르거나 확인되지 않아 복원할 수 없습니다." }
            else { reason = "기록한 값과 일치합니다. 이 설정만 되돌릴 수 있습니다." }
            events.append(.init(date: change.checked, source: .setting, reference: change.id.uuidString,
                                result: change.setting.descriptor.title + " · " + change.result.rawValue, explanation: reason, focus: nil))
        }
        return events.sorted { $0.date > $1.date }
    }
}
