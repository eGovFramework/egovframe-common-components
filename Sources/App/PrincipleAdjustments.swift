import CryptoKit
import Foundation

// R31·R37 공통 기반. 조정 판정·분류 제안·회고는 모두 이 파일 하나에만 "추가"한다.
// 기존 검토 기록(reviews.json), 지식 카탈로그, 스프린트 자료는 여기서 읽기만 하고 덮어쓰지 않는다.

enum PrincipleDigest {
    // 길이를 함께 넣어 필드 경계가 섞여도 같은 값이 나오지 않게 한다.
    static func of(_ parts: [String]) -> String {
        var data = Data()
        for part in parts { data.append(Data("\(part.utf8.count):\(part)\u{1F}".utf8)) }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func identity(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace }
    }
    static func key(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    static func blank(_ value: String) -> Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    // ':' 뒤는 추출 방식이며 원본 바이트가 아니다(PrincipleCases.groups와 같은 규칙).
    static func baseRevision(_ revision: String) -> String { String(revision.prefix { $0 != ":" }) }
}

/// F01 공통 계약: 동작 + 대상 + 판본 + 차이 + 승인 범위 + 만료.
/// 검토 화면이 만든 값을 적용 직전에 다시 계산한 값과 대조한다. 하나라도 다르면 쓰지 않는다.
struct PrincipleContract: Codable, Equatable, Sendable {
    let id: UUID
    let action: String
    let target: String
    let revision: String
    let diff: String
    let scope: String
    let expires: Date

    func verify(against fresh: PrincipleContract, at now: Date) throws {
        guard now < expires else { throw PrincipleApplyError.expired }
        guard action == fresh.action, target == fresh.target else { throw PrincipleApplyError.changed("대상 또는 동작") }
        guard scope == fresh.scope else { throw PrincipleApplyError.changed("승인 범위") }
        guard revision == fresh.revision else { throw PrincipleApplyError.changed("판본") }
        guard diff == fresh.diff else { throw PrincipleApplyError.changed("변경 내용") }
    }
}

enum PrincipleApplyError: Error, Equatable, LocalizedError {
    case expired
    case changed(String)
    case refused(String)
    /// 저장 결과를 확인하지 못했다. 같은 승인으로 다시 실행하지 않는다.
    case unknown

    var errorDescription: String? {
        switch self {
        case .expired: return "승인 기한이 지났습니다. 새 차이를 확인한 뒤 다시 검토하세요."
        case .changed(let what): return "검토한 뒤 \(what)이(가) 바뀌어 적용하지 않았습니다. 새 차이를 확인하세요."
        case .refused(let why): return why
        case .unknown: return "저장 결과를 확인하지 못했습니다. 같은 요청을 다시 실행하지 말고 기록을 다시 읽어 확인하세요."
        }
    }
}

struct PrincipleAdjustmentLog: Codable, Equatable {
    var schema = 1
    var decisions: [PrincipleReconcileRecord] = []
    var suggestions: [PrincipleSuggestionRecord] = []
    var retrospectives: [PrincipleRetrospectiveRecord] = []

    enum CodingKeys: String, CodingKey { case schema, decisions, suggestions, retrospectives }
    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decode(Int.self, forKey: .schema)
        decisions = try values.decodeIfPresent([PrincipleReconcileRecord].self, forKey: .decisions) ?? []
        suggestions = try values.decodeIfPresent([PrincipleSuggestionRecord].self, forKey: .suggestions) ?? []
        retrospectives = try values.decodeIfPresent([PrincipleRetrospectiveRecord].self, forKey: .retrospectives) ?? []
    }
}

struct PrincipleAdjustmentFile {
    var directory = KnowledgePaths.root.deletingLastPathComponent().appendingPathComponent("principles", isDirectory: true)
    private var file: URL { directory.appendingPathComponent("adjustments.json") }

    // 읽지 못하면 빈 기록으로 대체하지 않고 오류를 던진다. 손상·구판 파일은 쓰지 않는다.
    func read() throws -> PrincipleAdjustmentLog {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil {
            throw KnowledgeIssue("조정 기록 파일을 확인하세요.")
        }
        guard FileManager.default.fileExists(atPath: file.path) else { return PrincipleAdjustmentLog() }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw KnowledgeIssue("조정 기록 파일을 확인하세요.") }
        let log = try JSONDecoder().decode(PrincipleAdjustmentLog.self, from: Data(contentsOf: file))
        guard log.schema == 1 else {
            throw KnowledgeIssue("지원하지 않는 조정 기록입니다. 원본을 보존하고 호환되는 버전으로 여세요.")
        }
        return log
    }

    /// 잠금 안에서 읽고, 변경을 검증한 뒤, 한 번에 쓴다. change가 던지면 아무것도 쓰지 않는다.
    @discardableResult
    func update(_ change: (inout PrincipleAdjustmentLog) throws -> Void) throws -> PrincipleAdjustmentLog {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_RDONLY)
        guard fd >= 0 else { throw KnowledgeIssue("조정 기록 폴더에 접근할 수 없습니다.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw KnowledgeIssue("다른 창에서 조정 기록을 쓰는 중입니다. 잠시 뒤 다시 확인하세요.")
        }
        let old = try read()
        var next = old
        try change(&next)
        guard next != old else { return old }
        let data = try JSONEncoder().encode(next)
        do { try data.write(to: file, options: .atomic) }
        catch {
            // 쓰기 오류 뒤에는 실제 파일을 다시 읽어 결과를 확정한다. 확정하지 못하면 불명으로 남긴다.
            if let now = try? read() {
                if now == next { return next }
                if now == old { throw PrincipleApplyError.refused("저장하지 못했습니다. 기록은 바뀌지 않았습니다.") }
            }
            throw PrincipleApplyError.unknown
        }
        return next
    }
}
