import Foundation

struct SprintProposal: Identifiable, Codable, Equatable {
    enum Kind: String, Codable {
        case plan, create, link, criteria
        var title: String {
            switch self {
            case .plan: return "계획서 수정"
            case .create: return "작업 생성"
            case .link: return "작업 연결"
            case .criteria: return "완료 조건 변경"
            }
        }
    }

    struct Patch: Identifiable, Codable, Equatable {
        let id: Int
        let kind: Kind
        let target: Int
        let before: String
        var after, criteria: String
        let citations: [Int]
        let reason, effect, risk, question: String
        let dependencies: [Int]
    }

    enum Status: String, Codable, CaseIterable {
        case review = "검토 대기", hold = "보류", reject = "거절", applied = "승인", undone = "복원됨"
        var editable: Bool { self == .review || self == .hold || self == .reject }
    }

    struct Change: Codable, Identifiable, Equatable {
        var patch: Patch
        var status = Status.review
        var sprintID: UUID?
        var creationID: UUID?
        var reference: UUID?
        var schedule = ""
        var id: Int { patch.id }
    }

    struct RevisionPair: Codable, Equatable {
        let noteID, before, after: UUID
        var restored: UUID?
    }

    struct TaskPair: Codable, Equatable {
        let before: SprintTask?
        let after: SprintTask
    }

    struct Review: Codable, Equatable {
        let revisions: [UUID: UUID]
        let task: SprintTask?
    }

    struct Approval: Identifiable, Codable, Equatable {
        let id: UUID
        let date: Date
        let changes: Set<Int>
        var review: Review?
        var revisions: [RevisionPair] = []
        var tasks: [TaskPair] = []
        var undone: Date?
        var unlinked: Bool?
    }

    var id = UUID()
    let context: SprintProposalContext
    var changes: [Change]
    var history: [Approval] = []
    var review: Review?
    var currentTask: SprintTask? { review?.task ?? context.task }

    func comparingCurrent(_ data: SprintData) throws -> Review {
        let ids = noteIDs
        let versions = data.notes.filter { ids.contains($0.id) }.map { ($0.id, $0.latest.id) }
        let comparison = Review(revisions: Dictionary(uniqueKeysWithValues: versions),
                                task: data.tasks.first { $0.id == context.task?.id })
        try context.validate(data, review: comparison)
        return comparison
    }
    var pending: Bool { changes.contains { $0.status == .review || $0.status == .hold } }
    var noteIDs: Set<UUID> { Set(context.excerpts.map(\.noteID)) }

    func source(_ id: Int) -> SprintExcerpt? { context.excerpts.first { $0.id == id } }

    // Some compatible servers still frame the final answer in JSON mode.
    // Unwrap only whole envelopes; never search prose or reasoning for a patch.
    static func answerBytes(_ text: String) throws -> Data {
        guard text.utf8.count <= 65536 else { throw SprintIssue("응답 크기 초과") }
        var answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if answer.hasPrefix("<think>") {
            guard let end = answer.range(of: "</think>"),
                  !answer[..<end.lowerBound].dropFirst("<think>".count).contains("<think>") else {
                throw SprintIssue("모델의 추론 구간이 올바르게 닫히지 않았습니다.")
            }
            answer = answer[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if answer.hasPrefix("```") {
            guard let start = answer.firstIndex(where: \.isNewline),
                  let end = answer.lastIndex(where: \.isNewline), start < end,
                  ["```", "```json"].contains(answer[..<start].trimmingCharacters(in: .whitespaces).lowercased()),
                  answer[answer.index(after: end)...].trimmingCharacters(in: .whitespaces) == "```" else {
                throw SprintIssue("완성된 JSON 코드 블록 하나만 허용합니다.")
            }
            return Data(answer[answer.index(after: start)..<end].utf8)
        }
        return Data(answer.utf8)
    }

    static func decode(_ text: String, context: SprintProposalContext) throws -> Self {
        struct Answer: Decodable { let changes: [Patch] }
        let bytes = try answerBytes(text)
        let fields: Set<String> = ["id","kind","target","before","after","criteria","citations","reason","effect","risk","question","dependencies"]
        guard let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw SprintIssue("응답이 완성된 JSON 객체가 아닙니다. 발췌 범위를 줄이거나 JSON 출력을 지원하는 모델을 선택하세요.")
        }
        guard object.count == 1, let changes = object["changes"] as? [[String: Any]],
              (1...16).contains(changes.count) else { throw SprintIssue("응답에는 changes 배열 하나와 변경안 1~16개가 필요합니다.") }
        guard changes.allSatisfy({ Set($0.keys) == fields }),
              let result = try? JSONDecoder().decode(Answer.self, from: bytes),
              result.changes.count == changes.count else {
            throw SprintIssue("변경안 필드·자료형 또는 변경 종류가 요청한 형식과 다릅니다.")
        }
        let proposal = Self(context: context, changes: result.changes.map { Change(patch: $0, sprintID: context.sprintID) })
        for (index, change) in proposal.changes.enumerated() {
            let patch = change.patch
            guard patch.id == index + 1, Set(patch.dependencies).count == patch.dependencies.count,
                  Set(patch.citations).count == patch.citations.count,
                  patch.citations.allSatisfy({ proposal.source($0) != nil }),
                  [patch.reason, patch.effect, patch.risk, patch.question].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw SprintIssue("인용·변경 번호 또는 검토 정보 오류")
            }
            switch patch.kind {
            case .plan:
                guard let item = proposal.source(patch.target), item.plan,
                      item.text.utf8.elementsEqual(patch.before.utf8), patch.criteria.isEmpty else { throw SprintIssue("계획서 기준 발췌 불일치") }
            case .create:
                guard patch.target == 0, patch.before.isEmpty else { throw SprintIssue("새 작업 기준 오류") }
            case .link, .criteria:
                guard let task = context.task, patch.target == -1, patch.criteria.isEmpty,
                      patch.before.utf8.elementsEqual((patch.kind == .link ? task.title : task.criteria).utf8),
                      patch.kind != .link || (patch.after == task.title && !patch.citations.isEmpty) else { throw SprintIssue("기존 작업 기준 오류") }
            }
            try change.validateEdit()
        }
        var resolved = Set<Int>()
        while resolved.count < proposal.changes.count {
            let count = resolved.count
            for p in result.changes where Set(p.dependencies).isSubset(of: resolved) { resolved.insert(p.id) }
            guard resolved.count > count else { throw SprintIssue("없는 의존 항목 또는 순환 의존성") }
        }
        return proposal
    }

    func selected(_ ids: Set<Int>) throws -> [Change] {
        let chosen = changes.filter { ids.contains($0.id) }
        guard !chosen.isEmpty, ids.count == chosen.count, chosen.allSatisfy({ $0.status == .review }) else {
            throw SprintIssue("검토 대기 항목만 선택할 수 있습니다.")
        }
        let accepted = ids.union(changes.filter { $0.status == .applied }.map(\.id))
        var targets = Set<Int>()
        for change in chosen {
            try change.validateEdit()
            for dep in change.patch.dependencies where !accepted.contains(dep) {
                throw SprintIssue("#\(change.id)의 전제인 #\(dep)도 별도로 선택하세요.")
            }
            if change.patch.kind == .plan || change.patch.kind == .criteria {
                guard targets.insert(change.patch.target).inserted else { throw SprintIssue("같은 내용을 수정하는 대안 중 하나만 선택하세요.") }
            }
        }
        return chosen
    }
}

extension SprintProposal.Change {
    func validateEdit() throws {
        let title = patch.after.trimmingCharacters(in: .whitespacesAndNewlines)
        guard patch.after.utf8.count <= 8192, patch.criteria.utf8.count <= 4096, schedule.utf8.count <= 1024,
              patch.kind == .plan || !title.isEmpty, patch.kind == .link || patch.after != patch.before,
              patch.kind != .create || !patch.criteria.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SprintIssue("#\(id) · 제목·완료 조건·변경 내용 또는 길이를 확인하세요.")
        }
    }
}
