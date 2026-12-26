import Foundation

struct CapabilityTool: Decodable, Identifiable {
    let name, summary, shape, revision: String
    let fields, tags: [String]
    var id: String { name }
}

struct CapabilityResult: Decodable {
    let status, version, `protocol`, reason: String
    let pages: Int
    let tools: [CapabilityTool]
}

// Kept only in this panel and keyed by the revalidated client + configuration revision.
struct CapabilityHistory {
    var cached: CapabilityResult?
    var observed: Date?
    var latest: CapabilityResult?
    var changed = Set<String>()
    var removed = [String]()
    var observations = [CapabilitySession: CapabilityObservation]()

    var completeNames: [String]? {
        latest?.status == "complete" ? latest?.tools.map(\.name) : nil
    }

    mutating func record(_ result: CapabilityResult) {
        latest = result
        changed.removeAll()
        removed.removeAll()
        if result.status == "restricted" || result.status == "changed" {
            cached = nil
            observed = nil
            observations.removeAll()
        } else if result.status == "complete" {
            if let cached {
                var previous = Dictionary(uniqueKeysWithValues: cached.tools.map { ($0.name, $0.revision) })
                for tool in result.tools where previous.removeValue(forKey: tool.name) != tool.revision {
                    changed.insert(tool.name)
                }
                removed = previous.keys.sorted()
            }
            cached = result
            observed = Date()
        }
    }
}

enum CapabilitySession: String, CaseIterable {
    case omp = "일반 OMP", herdr = "관리형 Herdr", sprint = "스프린트", local = "로컬 전용 스프린트"

    func diagnosis(disabled: Bool, observation: CapabilityObservation?) -> String {
        if disabled { return "선언에서 비활성 · 원본과 실제 로딩 출처를 확인하세요." }
        if self == .herdr || self == .local {
            return observation?.connected == true
                ? "시작 제한과 관측이 다릅니다. 세션과 서버 출처를 확인하세요."
                : "시작 옵션에서 일반 MCP 제외 · 일반 OMP와 비교하세요."
        }
        guard let observation else { return "연결 미확인 · 이 세션의 상태를 가져오세요." }
        if !observation.connected { return "연결되지 않음 · 클라이언트에서 서버 상태와 인증을 확인하세요." }
        return "목록 노출만 확인 · 모델·자료 권한과 실행 가능 여부는 미확인입니다."
    }

    var loading: String {
        switch self {
        case .omp: return "사용자·프로젝트 설정과 시작 옵션 확인"
        case .herdr: return "일반 로딩 제한 · --no-skills --only-mcp maru-none"
        case .local: return "일반 로딩 제한 · --no-skills --only-mcp maru-local-none"
        case .sprint: return "일반 MCP 노출 미확인 · --no-extensions"
        }
    }
}

struct CapabilityDifference {
    let missing: [String]
    let added: [String]

    init(expected: [String], observed: [String], server: String? = nil) {
        let declared = Set(expected)
        var matched = Set<String>()
        var extra = [String]()
        // OMP can expose either the bare tool suffix or an additional server prefix.
        // Only match an exact spelling; preserve unfamiliar and ambiguous names.
        let prefix = server.map { "mcp__" + $0.replacingOccurrences(of: "-", with: "_") + "_" }
        for name in observed {
            var candidates = [name]
            if let prefix, name.hasPrefix("mcp__") {
                candidates.append(String(name.dropFirst(5)))
                if name.hasPrefix(prefix) { candidates.append(String(name.dropFirst(prefix.count))) }
            }
            let matches = candidates.filter { declared.contains($0) }
            if matches.count != 1 || !matched.insert(matches[0]).inserted { extra.append(name) }
        }
        missing = declared.subtracting(matched).sorted()
        added = extra.sorted()
    }
}

// An operator-provided status snapshot is evidence of visibility only, never permission.
struct CapabilityObservation {
    let connected: Bool
    let names: [String]
    let observed = Date()

    init?(_ report: String, server: String) {
        guard report.utf8.count <= 65536 else { return nil }
        var fields = [String: String]()
        for line in report.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return nil }
            let key = String(pair[0])
            if ["name", "status", "tools"].contains(key) {
                guard fields[key] == nil else { return nil }
                fields[key] = pair[1].trimmingCharacters(in: .whitespaces)
            }
        }
        guard fields["name"] == server, let status = fields["status"] else { return nil }
        connected = status == "connected"
        if connected {
            guard let list = fields["tools"] else { return nil }
            let parsed = list.isEmpty ? [] : list.components(separatedBy: ", ")
            guard Set(parsed).count == parsed.count, parsed.allSatisfy({
                $0.range(of: #"^mcp__[\w.-]{1,240}$"#, options: .regularExpression) != nil
            }) else { return nil }
            names = parsed
        } else {
            guard ["disconnected", "disabled", "failed", "error"].contains(status) else { return nil }
            names = []
        }
    }
}
