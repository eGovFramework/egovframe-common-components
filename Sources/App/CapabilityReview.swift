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

    mutating func record(_ result: CapabilityResult) {
        latest = result
        changed.removeAll()
        removed.removeAll()
        if result.status == "restricted" || result.status == "changed" {
            cached = nil
            observed = nil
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

    var loading: String {
        switch self {
        case .omp: return "사용자·프로젝트 설정과 시작 옵션 확인"
        case .herdr: return "일반 로딩 제한 · --no-skills --only-mcp maru-none"
        case .local: return "일반 로딩 제한 · --no-skills --only-mcp maru-local-none"
        case .sprint: return "일반 MCP 노출 미확인 · --no-extensions"
        }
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
