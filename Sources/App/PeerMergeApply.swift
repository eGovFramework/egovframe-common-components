import Foundation

extension PeerMerge {
    // Never materialize an inbound occurrence as a SprintBlock, even when the user accepts an overlap.
    static func checkBlock(_ record: PeerRecord, data: SprintData, mirrors: [PeerRecord], resolving: Bool = false) throws {
        try validate(record)
        guard record.kind == .block else { throw SprintIssue("시간 블록이 아닙니다.") }
        let taskID = try uuid(record.fields["taskID"])
        guard data.sprints.contains(where: { $0.id == record.scope }),
              let task = data.tasks.first(where: { $0.id == taskID }), task.sprintID == record.scope, task.externalID == nil else {
            throw SprintIssue("시간 블록의 원래 작업 또는 스프린트가 없습니다.")
        }
        guard !data.blocks.contains(where: { $0.id == record.id }) else {
            throw SprintIssue("이 Mac의 실행 일정과 식별자가 같습니다. 실행 담당을 변경할 수 없습니다.")
        }
        if let old = mirrors.first(where: { $0.id == record.id }) {
            guard old.kind == .block, old.scope == record.scope, old.fields["taskID"] == record.fields["taskID"] else {
                throw SprintIssue("시간 블록의 원래 작업이 다릅니다.")
            }
        }
        guard !resolving, record.fields["status"] == "예약" else { return }
        let start = try date(record.fields["start"]), end = try date(record.fields["end"])
        let overlap = SprintIssue("이미 예약된 시간과 겹칩니다. 보기 전용으로 받을지 확인하세요.")
        guard task.status != "완료" else { throw SprintIssue("완료한 작업에 새 시간이 예약되었습니다.") }
        if data.blocks.contains(where: { !terminal.contains($0.status) && $0.start < end && start < $0.end }) { throw overlap }
        for item in mirrors where item.kind == .block && item.id != record.id && item.fields["status"] == "예약" {
            if try date(item.fields["start"]) < end && start < date(item.fields["end"]) { throw overlap }
        }
    }

    static func apply(_ record: PeerRecord?, replacing: PeerRecord?, to data: inout SprintData,
                      scope: PeerScope, copy: Bool, resolving: Bool = false, titles: TitleCache? = nil) throws {
        guard let target = record ?? replacing else { return }
        try validate(target)
        guard scope.sprints.contains(target.scope), target.kind != .note || scope.notes.contains(target.id) else {
            throw SprintIssue("허용한 공유 범위가 아닙니다.")
        }
        guard target.kind != .device, target.kind != .block else { throw SprintIssue("작업 공간에 직접 반영할 수 없는 항목입니다.") }
        if copy {
            guard record != nil else { throw SprintIssue("삭제 표식은 복사할 수 없습니다.") }
        } else {
            if let replacing {
                guard replacing.id == target.id, replacing.kind == target.kind, replacing.scope == target.scope else {
                    throw SprintIssue("교체할 원본이 다릅니다.")
                }
            }
            let existing = try self.record(target.id, kind: target.kind, in: data, scope: scope)
            guard existing == replacing else { throw SprintIssue("이 Mac의 항목이 변경됐습니다. 다시 비교하세요.") }
            let id = target.id
            guard existing?.kind == .sprint || !data.sprints.contains(where: { $0.id == id }),
                  existing?.kind == .task || !data.tasks.contains(where: { $0.id == id }),
                  existing?.kind == .note || !data.notes.contains(where: { $0.id == id }),
                  !data.blocks.contains(where: { $0.id == id }) else {
                throw SprintIssue("공유하지 않은 로컬 항목과 식별자가 같습니다.")
            }
            if existing == nil, !resolving, data.trash.contains(where: { entry in
                entry.deletedNote?.id == id || entry.sprints.contains { $0.id == id } ||
                    entry.tasks.contains { $0.id == id } || entry.blocks.contains { $0.id == id }
            }) { throw SprintIssue("이 Mac의 휴지통에 같은 항목이 있습니다.") }
            if existing == record { return }
        }
        guard let record else {
            try remove(target, from: &data, resolving: resolving)
            return
        }
        if record.kind != .sprint {
            guard try self.record(record.scope, kind: .sprint, in: data, scope: scope) != nil else {
                throw SprintIssue("소속 스프린트가 삭제되었거나 공유 대상이 아닙니다.")
            }
        }
        let id = copy ? UUID() : record.id
        let fields = record.fields
        switch record.kind {
        case .sprint:
            let sprint = Sprint(id: id, title: fields["title"]!, goal: fields["goal"]!, start: try date(fields["start"]),
                                end: try date(fields["end"]), zone: fields["zone"]!)
            if let i = data.sprints.firstIndex(where: { $0.id == id }) { data.sprints[i] = sprint }
            else { data.sprints.append(sprint) }
        case .task:
            let path = try project(fields["project"], scope: scope)
            let title = fields["title"]!
            let original = data.tasks.first { $0.id == id }
            if !copy && !resolving && (original?.title != title || original?.project != path) {
                let key = normalized(title)
                guard !data.tasks.contains(where: {
                    $0.id != id && $0.sprintID == record.scope && $0.project == path &&
                        (titles?.key($0.title) ?? normalized($0.title)) == key
                }) else { throw SprintIssue("같은 스프린트와 프로젝트에 비슷한 제목의 작업이 있습니다.") }
            }
            var task = original ?? SprintTask(id: id, sprintID: record.scope, project: path, title: title)
            guard task.status != "승인 대기", SprintSchedule.canEdit(task, in: data) else {
                throw SprintIssue("이 Mac에서 승인 대기 또는 진행 중입니다. 먼저 중지하세요.")
            }
            guard task.project == path else { throw SprintIssue("작업의 로컬 프로젝트가 다릅니다. 연결을 확인하거나 사본으로 받으세요.") }
            task.title = title
            task.criteria = fields["criteria"]!
            task.next = fields["next"]!
            let completing = fields["status"] == "완료" && task.status != "완료"
            if completing && !resolving && data.blocks.contains(where: { $0.taskID == id && SprintSchedule.editable($0) }) {
                throw SprintIssue("작업을 완료하면 이 Mac의 남은 예약이 취소됩니다. 확인하세요.")
            }
            if completing { task.status = "완료" }
            else if fields["status"] == "대기" && task.status == "완료" { task.status = "대기" }
            try SprintSchedule.saveTask(task, replacing: original, in: &data)
            if completing { data.cancelRemainingBlocks(for: [id]) }
        case .note:
            let path = try project(fields["project"], scope: scope)
            guard !data.drafts.contains(where: { $0.noteID == id }) else { throw SprintIssue("임시 저장본을 먼저 정리하거나 사본으로 받으세요.") }
            let revision = SprintRevision(title: fields["title"]!, body: fields["body"]!, author: "WorkBench 기기")
            let tags = try strings(fields["tags"]!).sorted()
            if let i = data.notes.firstIndex(where: { $0.id == id }) {
                guard data.notes[i].project == path else { throw SprintIssue("자료의 프로젝트가 다릅니다. 연결을 확인하거나 사본으로 받으세요.") }
                data.notes[i].revisions.append(revision)
                data.notes[i].kind = fields["kind"]!
                data.notes[i].tags = tags
                data.notes[i].localOnly = true
            } else {
                data.notes.append(SprintNote(id: id, project: path, sprintID: record.scope, kind: fields["kind"]!,
                                             tags: tags, revisions: [revision], localOnly: true))
            }
        case .device, .block: throw SprintIssue("이 항목을 작업 공간에 기록할 수 없습니다.")
        }
    }

    // Cache by text, not task ID: earlier changes in the same batch can rename a task.
    final class TitleCache {
        private var keys = [String:String]()

        func key(_ title: String) -> String {
            if let cached = keys[title] { return cached }
            let key = PeerMerge.normalized(title)
            keys[title] = key
            return key
        }
    }

    private static func normalized(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func remove(_ record: PeerRecord, from data: inout SprintData, resolving: Bool) throws {
        let id = record.id
        let selection: SprintSelection
        switch record.kind {
        case .sprint:
            guard !data.drafts.contains(where: { $0.sprintID == id }) else { throw SprintIssue("스프린트에 임시 저장본이 있습니다.") }
            if !resolving && (data.tasks.contains { $0.sprintID == id } || data.notes.contains { $0.sprintID == id }) {
                throw SprintIssue("스프린트를 삭제하면 남은 작업과 자료가 분리됩니다. 확인하세요.")
            }
            selection = SprintSelection(sprints: [id])
        case .task:
            if !resolving && data.blocks.contains(where: { $0.taskID == id }) {
                throw SprintIssue("이 Mac의 예약도 휴지통으로 이동합니다. 확인하세요.")
            }
            selection = SprintSelection(tasks: [id])
        case .note:
            try data.trashSharedNote(id, resolving: resolving)
            return
        case .block, .device: throw SprintIssue("작업 공간에서 삭제할 수 없는 항목입니다.")
        }
        try SprintDeletion(selection, in: data).commit(to: &data)
    }
}
