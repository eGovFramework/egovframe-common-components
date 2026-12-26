import Foundation

struct AgencyError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension String {
    fileprivate var cleaned: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct AgencyEvidence: Codable, Equatable {
    struct Change: Codable, Equatable {
        struct Part: Codable, Equatable {
            let heading, fingerprint: String
            let procedures: [String]
            let removed: Bool
        }
        let path, kind, action: String
        let sections: [String]
        var fingerprint: String?
        var procedures: [String]?
        var parts: [Part]?
    }
    let base, target: String
    let rows: [Change]
    var requestedBase: String?
    var requestedTarget: String?
    var scope: String?
}

struct AgencySection: Codable, Equatable, Identifiable {
    var id: String
    var generated: String
    var text: String {
        didSet { if oldValue != text { reviewed = false } }
    }
    var proposal: String?
    var reviewed = false

    mutating func update(_ next: String) {
        guard generated != next else { proposal = nil; return }
        reviewed = false
        proposal = next
    }

    mutating func resolve(useProposal: Bool) {
        guard let proposal else { return }
        generated = proposal
        if useProposal { text = proposal }
        self.proposal = nil
        reviewed = false
    }
}

struct AgencyFile: Codable, Equatable, Identifiable {
    let name, hash: String
    let size: Int
    var id: String { hash }
    var ext: String { (name as NSString).pathExtension.lowercased() }
    var safe: Bool {
        !name.isEmpty && name.utf8.count < 230 && !name.hasPrefix(".") && name == name.cleaned &&
        name.rangeOfCharacter(from: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))) == nil &&
        !"=+-@".contains(name.first!) && ["pdf", "txt", "md", "hwpx", "docx", "xlsx", "png", "jpg", "jpeg"].contains(ext)
    }
}

struct AgencyForm: Codable, Equatable {
    struct Slot: Codable, Equatable {
        let name, location, original: String
    }
    struct Confirmation: Codable, Equatable {
        let hash: String
        let mapping: [String:String]
    }
    let original: AgencyFile
    let fields: [String]
    var mapping: [String:String] = [:]
    var source = ""
    var rules = ""
    var extensions = "txt,md,pdf,hwpx,docx,xlsx,png,jpg,jpeg"
    var maxMB = 20
    var channel = ""
    var slots: [Slot]?
    var confirmation: Confirmation?

    var confirmed: Bool {
        get { confirmation == Confirmation(hash: original.hash, mapping: mapping) }
        set { confirmation = newValue ? Confirmation(hash: original.hash, mapping: mapping) : nil }
    }

    func matches(_ other: AgencyForm) -> Bool {
        original.hash == other.original.hash && fields == other.fields && slots == other.slots
    }
}

struct AgencyDraft: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case manual = "사용자 매뉴얼", operations = "운용지침", changes = "변경 요약", letter = "기관 공문"
    }
    var id = UUID()
    var kind = Kind.manual
    var recipient = "", sender = "", title = "", version = "", scope = ""
    var base = "HEAD~1", target = "HEAD"
    var evidence: AgencyEvidence?
    var collected: Date?
    var sections = [AgencySection(id: "본문", generated: "", text: "")]
    var form: AgencyForm?
    var values: [String:String] = [:]
    var attachments: [AgencyFile] = []
    var reviewer = "", comment = "", reason = ""
    var previous: UUID?
    var attachmentVersion = ""

    var body: String { sections.map(\.text).filter { !$0.cleaned.isEmpty }.joined(separator: "\n\n") }
    var list: String {
        attachments.isEmpty ? "없음" : attachments.enumerated().map { "\($0.offset + 1). \($0.element.name) 1부" }.joined(separator: "\n")
    }
    var fields: [String:String] {
        ["수신": recipient, "발신": sender, "제목": title, "본문": body, "붙임": list, "판본": version]
    }
    var mapped: [String:String] {
        guard let form else { return [:] }
        let common = fields
        return Dictionary(uniqueKeysWithValues: form.fields.map { key in
            let value = common[form.mapping[key] ?? ""] ?? values[key] ?? ""
            return (key, value)
        })
    }

    private func candidates(_ changes: AgencyEvidence) -> [String: (text: String, fingerprint: String?)] {
        var result: [String: (text: String, fingerprint: String?)] = [:]
        for row in changes.rows where kind == .changes || row.kind == kind.rawValue {
            if kind == .changes {
                let subject = row.sections.isEmpty ? (row.path as NSString).lastPathComponent : row.sections.joined(separator: ", ")
                result[row.path] = ("- \(subject) · \(row.action)", row.fingerprint)
                continue
            }
            func guidance(_ title: String, _ procedures: [String]) -> String {
                let steps = procedures.enumerated().map { "\($0.offset + 1). \($0.element)" }
                let missing = kind == .manual ? "사용 절차와 결과 확인 필요" : "운영 절차와 복구 방법 확인 필요"
                return "### \(title) · \(row.action)\n\n" + (steps.isEmpty ? missing : steps.joined(separator: "\n"))
            }
            if let parts = row.parts, !parts.isEmpty {
                for part in parts {
                    // Neither a repository path nor a permitted heading contains §.
                    let key = row.path + " § " + part.heading
                    result[key] = (part.removed ? "" : guidance(part.heading, part.procedures), part.fingerprint)
                }
            } else {
                let title = row.sections.isEmpty ? (row.path as NSString).lastPathComponent : row.sections.joined(separator: ", ")
                result[row.path] = (row.action == "삭제" ? "" : guidance(title, row.procedures ?? []), row.fingerprint)
            }
        }
        return result
    }

    mutating func refresh(_ changes: AgencyEvidence) {
        let previous = evidence
        let priorRows = Dictionary(uniqueKeysWithValues: (previous?.rows ?? []).map { ($0.path, $0) })
        var priorParts: [String: String] = [:]
        for row in priorRows.values {
            for part in row.parts ?? [] { priorParts[row.path + " § " + part.heading] = part.fingerprint }
        }
        var pending = candidates(changes)
        evidence = changes
        collected = Date()
        version = changes.target
        var result: [AgencySection] = []
        for var section in sections {
            if section.id != "본문" {
                let oldRow = priorRows[section.id]
                // Old drafts had one editable region per file. Migrate an unambiguous single heading in place.
                if let oldRow, oldRow.parts == nil, oldRow.sections.count == 1, kind != .changes {
                    let key = oldRow.path + " § " + oldRow.sections[0]
                    if pending[key] != nil { section.id = key }
                }
                let candidate = pending.removeValue(forKey: section.id)
                let previousPart = priorParts[section.id]
                // Advancing v1→v2 to v2→v3 omits unchanged headings, including unresolved edits.
                // Only an explicit removal or a return to the original baseline proposes deletion.
                if candidate == nil, section.id.contains(" § "), let previous, previous.scope == changes.scope,
                   previous.target == changes.base || (previous.base == changes.base && previousPart == nil) {
                    result.append(section)
                    continue
                }
                section.update(candidate?.text ?? "")
                if (previousPart ?? oldRow?.fingerprint) != candidate?.fingerprint { section.reviewed = false }
            }
            // An intentionally cleared paragraph is an edit, not permission to recreate it.
            if section.id == "본문" || !section.generated.isEmpty || !section.text.isEmpty || section.proposal != nil {
                result.append(section)
            }
        }
        for key in pending.keys.sorted() {
            if let text = pending[key]?.text, !text.isEmpty {
                result.append(AgencySection(id: key, generated: text, text: text))
            }
        }
        sections = result
    }

    func validate() throws {
        guard !recipient.cleaned.isEmpty, !title.cleaned.isEmpty, !version.cleaned.isEmpty, !body.cleaned.isEmpty,
              !reviewer.cleaned.isEmpty, previous == nil || !reason.cleaned.isEmpty else {
            throw AgencyError("수신처·제목·판본·본문·검토자와 개정 사유를 확인하세요.")
        }
        if let evidence, evidence.target != version || evidence.requestedBase != base ||
            evidence.requestedTarget != target || evidence.scope != scope {
            throw AgencyError("비교 범위가 바뀌었습니다. 근거를 다시 수집하세요.")
        }
        guard sections.allSatisfy({ section in
            section.proposal == nil && ((section.text.cleaned.isEmpty && section.generated.isEmpty) || section.reviewed) &&
            !section.text.contains("사용 절차와 결과 확인 필요") && !section.text.contains("운영 절차와 복구 방법 확인 필요")
        }) else {
            throw AgencyError("미확인 절차를 작성하고 충돌과 단락 검토를 마치세요.")
        }
        if kind == .letter {
            guard let form, form.confirmed, !form.source.cleaned.isEmpty, !form.channel.cleaned.isEmpty, !form.rules.cleaned.isEmpty,
                  Set(form.mapping.keys) == Set(form.fields), form.mapping.values.allSatisfy({ $0.isEmpty || fields[$0] != nil }),
                  !sender.cleaned.isEmpty, !mapped.values.contains(where: { $0.cleaned.isEmpty }),
                  Set(form.mapping.values).isSuperset(of: ["수신", "제목", "발신", "본문"] + (attachments.isEmpty ? [] : ["붙임"])) else {
                throw AgencyError("빈 양식의 출처·지침·제출 경로와 수신·발신·제목·본문·붙임의 영역 연결을 확인하고 승인하세요.")
            }
        }
        guard attachments.isEmpty || attachmentVersion == version else { throw AgencyError("붙임 대상 판본을 다시 대조하세요.") }
    }

    mutating func renameAttachment(_ file: AgencyFile, to name: String) throws {
        guard let index = attachments.firstIndex(of: file) else { throw AgencyError("붙임을 다시 선택하세요.") }
        let renamed = AgencyFile(name: name, hash: file.hash, size: file.size)
        guard renamed.ext == file.ext else { throw AgencyError("원본 붙임의 확장자는 바꿀 수 없습니다.") }
        var files = attachments
        files[index] = renamed
        try checkFiles(files)
        attachments = files
        attachmentVersion = ""
    }

    mutating func moveAttachment(_ file: AgencyFile, by offset: Int) {
        guard let index = attachments.firstIndex(of: file), attachments.indices.contains(index + offset) else { return }
        attachments.swapAt(index, index + offset)
        attachmentVersion = ""
    }

    func checkFiles(_ files: [AgencyFile]) throws {
        let allowed = form?.extensions.lowercased().split(separator: ",").map { String($0).cleaned }
        guard files.allSatisfy({ $0.safe && (allowed?.contains($0.ext) ?? true) }),
              AgencyDeliveryCheck.collisions(files.map(\.name)).isEmpty,
              Set(files.map(\.hash)).count == files.count, files.reduce(0, { $0 + $1.size }) <= (form?.maxMB ?? 20) * 1024 * 1024 else {
            throw AgencyError("붙임의 중복·예약된 파일명·허용 확장자와 총 용량을 확인하세요. 대소문자나 전각 문자만 다른 이름도 구분되지 않을 수 있습니다.")
        }
    }
}

struct AgencyRelease: Codable, Equatable, Identifiable {
    enum Stage: String, Codable, CaseIterable {
        case frozen = "제출본 확정", sent = "외부 제출 확인", received = "접수 확인", rejected = "반려"
        case uncertain = "제출 결과 미확인", notSent = "미제출 확인"
    }
    struct Event: Codable, Equatable, Identifiable {
        var id = UUID()
        let stage: Stage
        let note: String
        let date: Date
        let deadline: Date?
        let proof: AgencyFile?
    }
    let id: UUID
    let draft: AgencyDraft
    let files: [AgencyFile]
    let date: Date
    var history: [Event] = []
    var checkedParts: Int?
    var stage: Stage { history.last?.stage ?? .frozen }
    var transitions: [Stage] {
        switch stage {
        case .frozen, .notSent: [.sent, .uncertain]
        case .uncertain: [.sent, .notSent]
        case .sent: [.received, .rejected]
        case .received: [.rejected]
        case .rejected: []
        }
    }
    mutating func record(_ next: Stage, note: String, proof: AgencyFile? = nil, deadline: Date? = nil) throws {
        guard transitions.contains(next), !note.cleaned.isEmpty, next != .rejected || deadline != nil else {
            throw AgencyError("현재 상태와 제출 근거·접수 번호 또는 반려 사유·보완 기한을 확인하세요.")
        }
        history.append(Event(stage: next, note: note, date: Date(), deadline: deadline, proof: proof))
    }
    func revision() -> AgencyDraft {
        var next = draft
        next.previous = id
        next.id = UUID()
        next.reason = stage == .rejected ? history.last?.note ?? "" : ""
        next.reviewer = ""
        next.comment = ""
        return next
    }
}

struct AgencyArchive: Codable, Equatable {
    var generation = 0
    var drafts: [AgencyDraft] = []
    var releases: [AgencyRelease] = []

    func reusableForm(for recipient: String, matching form: AgencyForm) -> AgencyForm? {
        func match(_ draft: AgencyDraft) -> AgencyForm? {
            guard draft.recipient == recipient, let stored = draft.form, stored.confirmed, stored.matches(form) else { return nil }
            return stored
        }
        for draft in drafts.reversed() {
            if let stored = match(draft) { return stored }
        }
        for release in releases.reversed() {
            if let stored = match(release.draft) { return stored }
        }
        return nil
    }
}
