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
        let path, kind, action: String
        let sections: [String]
        var fingerprint: String?
        var procedures: [String]?
    }
    let base, target: String
    let rows: [Change]
    var requestedBase: String?
    var requestedTarget: String?
    var scope: String?
}

struct AgencySection: Codable, Equatable, Identifiable {
    let id: String
    var generated: String
    var text: String
    var proposal: String?
    var reviewed = false

    mutating func update(_ next: String) {
        guard generated != next else { proposal = nil; return }
        reviewed = false
        if generated == text || text == next {
            text = next
            generated = next
            proposal = nil
        } else { proposal = next }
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
    let original: AgencyFile
    let fields: [String]
    var mapping: [String:String] = [:]
    var source = ""
    var rules = ""
    var extensions = "txt,md,pdf,hwpx,docx,xlsx,png,jpg,jpeg"
    var maxMB = 20
    var channel = ""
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

    mutating func refresh(_ changes: AgencyEvidence) {
        let prior = Dictionary(uniqueKeysWithValues: (evidence?.rows ?? []).map { ($0.path, $0.fingerprint) })
        let updated = Dictionary(uniqueKeysWithValues: changes.rows.map { ($0.path, $0.fingerprint) })
        evidence = changes
        collected = Date()
        version = changes.target
        let relevant = changes.rows.filter { kind == .changes || $0.kind == kind.rawValue }
        var pending = Dictionary(uniqueKeysWithValues: relevant.map { row in
            let subject = row.sections.isEmpty ? (row.path as NSString).lastPathComponent : row.sections.joined(separator: ", ")
            let steps = (row.procedures ?? []).enumerated().map { "\($0.offset + 1). \($0.element)" }
            let guidance = steps.isEmpty ? "\(kind == .manual ? "사용 절차와 결과" : "운영 절차와 복구 방법") 확인 필요" : steps.joined(separator: "\n")
            let text = kind == .changes ? "- \(subject) · \(row.action)" : "### \(subject) · \(row.action)\n\n\(guidance)"
            return (row.path, text)
        })
        var result: [AgencySection] = []
        for var section in sections {
            if section.id != "본문" {
                section.update(pending.removeValue(forKey: section.id) ?? "")
                if prior[section.id] != updated[section.id] { section.reviewed = false }
            }
            if section.id == "본문" || !section.text.isEmpty || section.proposal != nil { result.append(section) }
        }
        for key in pending.keys.sorted() {
            if let text = pending[key] { result.append(AgencySection(id: key, generated: text, text: text)) }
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
            section.proposal == nil && (section.text.cleaned.isEmpty || section.reviewed) &&
            !section.text.contains("사용 절차와 결과 확인 필요") && !section.text.contains("운영 절차와 복구 방법 확인 필요")
        }) else {
            throw AgencyError("미확인 절차를 작성하고 충돌과 단락 검토를 마치세요.")
        }
        if kind == .letter {
            guard let form, !form.source.cleaned.isEmpty, !form.channel.cleaned.isEmpty, !form.rules.cleaned.isEmpty,
                  !sender.cleaned.isEmpty, !mapped.values.contains(where: { $0.cleaned.isEmpty }),
                  Set(form.mapping.values).isSuperset(of: ["수신", "제목", "발신", "본문"] + (attachments.isEmpty ? [] : ["붙임"])) else {
                throw AgencyError("빈 양식의 출처·지침·제출 경로와 수신·발신·제목·본문·붙임 연결을 확인하세요.")
            }
        }
        guard attachments.isEmpty || attachmentVersion == version else { throw AgencyError("붙임 대상 판본을 다시 대조하세요.") }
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
}
