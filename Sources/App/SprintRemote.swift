import Foundation
import Security

struct SprintRemoteResult: Decodable {
    let account, version, object, title, body, link, result, problem: String?
    let truncated: Bool?
    let retry: Int?
}

struct SprintRemotePreview: Identifiable {
    let id = UUID()
    let scope: SprintConnection
    let target: String
    let version: String
    let object: String
    let title: String
    let body: String
    let truncated: Bool
    let link: URL?
    let fetched = Date()

    init(_ result: SprintRemoteResult, scope: SprintConnection, target: String) throws {
        guard let account = result.account, !account.isEmpty, scope.account.isEmpty || account == scope.account,
              let version = result.version, let object = result.object, let title = result.title, let body = result.body else {
            throw SprintIssue("계정과 원본 버전을 확인할 수 없습니다.")
        }
        var identified = scope
        identified.account = account
        self.scope = identified
        self.target = target
        self.version = version
        self.object = object
        self.title = title
        self.body = body
        truncated = result.truncated == true
        let url = result.link.flatMap(URL.init(string:))
        let allowed: [String: [String]] = ["GitLab":["gitlab.com"], "Linear":["linear.app"], "Notion":["www.notion.so"],
            "Google Drive":["docs.google.com"], "OneDrive":["onedrive.live.com"], "Outlook":["outlook.office.com","outlook.office365.com"],
            "Teams":["teams.microsoft.com"], "Google Calendar":["calendar.google.com","www.google.com"], "Microsoft Calendar":["outlook.office365.com"]]
        link = url?.scheme == "https" && url?.user == nil && url?.password == nil && url?.port == nil && allowed[scope.service,default:[]].contains(url?.host ?? "") ? url : nil
    }

    var source: String { scope.externalID(object) }
    func validate(_ data: SprintData) throws {
        guard Date().timeIntervalSince(fetched) < 900, scope.active, data.connections.contains(scope),
              (scope.retryAfter ?? .distantPast) <= Date() else { throw SprintIssue("원본을 다시 조회하고 변경된 연결 범위를 확인하세요.") }
    }
    func save(_ excerpt: String, in data: inout SprintData) throws -> UUID {
        try validate(data)
        guard !excerpt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, body.contains(excerpt),
              !SprintProposalPreview.restricted(title), !SprintProposalPreview.restricted(excerpt) else {
            throw SprintIssue("민감한 정보가 없는 원문 구간만 선택하세요.")
        }
        let revision = SprintRevision(title:title,body:excerpt,author:scope.service+" · "+version)
        if let i = data.notes.firstIndex(where:{ $0.externalID == source }) {
            guard data.notes[i].project == scope.project else { throw SprintIssue("프로젝트가 변경되었습니다.") }
            let previous = data.notes[i].latest
            if previous.author != revision.author || previous.body != excerpt { data.notes[i].revisions.append(revision) }
            data.notes[i].accessible = true
            return data.notes[i].id
        }
        let note = SprintNote(project:scope.project,kind:"발췌",revisions:[revision],origin:link?.absoluteString ?? scope.service,externalID:source,localOnly:!scope.allowModel)
        data.notes.append(note)
        return note.id
    }
    func approve(note: SprintNote, operation: String, in data: inout SprintData) throws -> SprintPublication {
        try validate(data)
        guard scope.allowWrite, !operation.isEmpty, data.notes.contains(note), note.project == scope.project,
              note.accessible, note.externalID == nil, !note.localOnly, !note.isKnowledgeMaterial, !SprintProposalPreview.restricted(note.latest.body),
              !note.latest.body.isEmpty, note.latest.body.utf8.count <= 2000 else {
            throw SprintIssue("같은 프로젝트의 직접 작성 자료만 보낼 수 있습니다. 공개 범위와 본문 길이를 확인하세요.")
        }
        guard !data.publications.contains(where: { $0.connectionID == scope.id && $0.revisionID == note.latest.id && $0.target == target }) else {
            throw SprintIssue("같은 버전을 이미 요청했습니다. 외부 발행 기록을 확인하세요.")
        }
        let item = SprintPublication(connectionID:scope.id,noteID:note.id,revisionID:note.latest.id,target:target,operation:operation,base:version,state:"결과 확인 필요",project:note.project)
        data.publications.append(item)
        return item
    }
}

enum SprintRemoteAPI {
    static func key(_ id: UUID) -> String { "local.maru.workbench.connector."+id.uuidString }
    private static func match(_ id: UUID) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:key(id),kSecAttrAccount as String:NSUserName()]
    }
    static func forget(_ id: UUID) throws {
        let status = SecItemDelete(match(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SprintIssue("키체인 연결을 제거하지 못했습니다.") }
    }
    static func grant(_ id: UUID) throws -> String {
        var fields = match(id)
        fields[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(fields as CFDictionary,&value) == errSecSuccess,
              let data = value as? Data, let secret = String(data:data,encoding:.utf8) else { throw SprintIssue("키체인을 잠금 해제하거나 다시 연결하세요.") }
        return secret
    }
    static func request(scope: SprintConnection, target: String, secret: String? = nil,
                        item: SprintPublication? = nil, text: String = "") async throws -> SprintRemoteResult {
        try await Task.detached {
            let token = try secret ?? grant(scope.id)
            let fields = ["service":scope.service,"host":scope.host,"account":scope.account,"workspace":scope.workspace,"project":scope.project,
                          "target":target,"action":item == nil ? "preview":"publish","token":token,"text":text,
                          "version":item?.base ?? "","approval":item?.approvalID.uuidString ?? ""]
            let payload = try JSONEncoder().encode(fields)
            let data = try queryData("sprint-remote",input:String(decoding:payload,as:UTF8.self))
            return try JSONDecoder().decode(SprintRemoteResult.self,from:data)
        }.value
    }
}
