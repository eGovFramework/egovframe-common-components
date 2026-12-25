import Foundation

enum SprintGitHubService {
    struct Request: Encodable {
        var project: String
        var identity: SprintGitHubIdentity?
        var pull = false
        var cursor: String?
        var number: Int?
        var publicationID: UUID?
        var approvalID: UUID?
        var base: String?
        var operation: String?
        var expires: Double?
        var title: String?
        var body: String?
    }

    struct Response: Decodable {
        var identity: SprintGitHubIdentity?
        var rows: [SprintGitHubItem]?
        var cursor: String?
        var item: SprintGitHubItem?
        var resultID: String?
        var error: String?
        var attempted: Bool?
        var retry: Double?

        var message: String? {
            switch error {
            case nil: return nil
            case "scope": return "개발환경, 개인 프로젝트 origin, 계정과 저장소 권한을 확인하세요. 범위가 바뀌었다면 연결을 다시 추가하세요."
            case "access": return "gh 로그인 또는 원본 접근 권한을 확인하세요."
            case "limit": return "GitHub 요청 제한 · 표시된 시각 이후 수동으로 재개하세요."
            case "conflict": return "대상이 변경되었습니다. 현재 버전과 비교한 뒤 다시 승인하세요."
            case "expired": return "승인 기한이 지났습니다. 다시 검토하세요."
            case "content": return "게시할 제목과 본문 길이를 확인하세요."
            case "query": return "요청을 처리하지 못했습니다. 커서 또는 권한을 확인하고 처음부터 새로고침하세요."
            default: return "GitHub 응답을 받지 못했습니다. 네트워크를 확인하세요."
            }
        }

        func applying(to scope: SprintConnection, now: Date = Date()) -> SprintConnection {
            var result = scope
            result.lastError = message
            result.retryAfter = retry.map { Date(timeIntervalSince1970: $0) }
            if error == "access" || error == "scope" {
                result.revoked = true
                result.allowWrite = false
                result.allowModel = false
            } else if error == nil {
                result.lastSuccess = now
                result.revoked = false
            }
            return result
        }
    }

    static func run(_ action: String, _ request: Request) async -> Response {
        await Task.detached {
            do {
                let input = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
                let args = action == "post" ? [action, "--approve"] : [action]
                let data = try queryData("sprint-github", args, input: input)
                var result = try JSONDecoder().decode(Response.self, from: data)
                guard result.error == nil else { return result }
                guard let identity = result.identity, request.identity == nil || identity == request.identity else {
                    return Response(error: "scope")
                }
                if var rows = result.rows {
                    var seen = Set<String>()
                    rows.removeAll { !seen.insert($0.id).inserted }
                    for i in rows.indices {
                        rows[i].body = nil
                        if SprintProposalPreview.restricted(rows[i].title) { rows[i].title = "민감한 제목 숨김" }
                    }
                    result.rows = rows
                }
                return result
            } catch { return Response(error: "offline") }
        }.value
    }
}

extension SprintData {
    // Persist uncertainty before invoking the CLI. A crash, lost response or
    // concurrent window cannot turn an attempted write into another send.
    mutating func beginGitHubPost(_ item: SprintPublication, now: Date = Date()) throws -> SprintGitHubService.Request {
        guard let i = publications.firstIndex(of: item) else { throw SprintIssue("발행 상태가 변경되었습니다.") }
        let source = try item.source(in: self, now: now)
        publications[i].state = "결과 확인 필요"
        return SprintGitHubService.Request(project: item.project ?? "", identity: item.github, number: item.number,
            publicationID: item.id, approvalID: item.approvalID, base: item.base, operation: item.operation,
            expires: item.expires.timeIntervalSince1970, title: source.title, body: source.body)
    }

    mutating func finishGitHubPost(_ item: SprintPublication, response: SprintGitHubService.Response, reconcile: Bool) {
        guard let i = publications.firstIndex(where: { $0.id == item.id && $0.state == "결과 확인 필요" }) else { return }
        if let id = response.resultID, response.identity == item.github {
            publications[i].resultID = id
            publications[i].state = "발행 완료"
        } else if !reconcile && response.attempted == false {
            if response.error == "conflict" {
                publications[i].state = "충돌"
            } else if ["expired", "access", "scope", "content"].contains(response.error ?? "") {
                publications.remove(at: i)
            } else if let scope = connections.first(where: { $0.id == item.connectionID }), scope.active && scope.allowWrite {
                publications[i].state = "대기"
            }
        }
    }
}
