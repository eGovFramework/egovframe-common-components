import Foundation

struct PrincipleProblem: Codable, Equatable, Sendable {
    var domain: ExpertDomain = .development
    var goal = "", target = "", revision = "", environment = ""
    var baseline = "", objective = "", unit = "", period = "", constraints = "", exclusions = ""
    var reportID: UUID?
    var complete: Bool {
        [goal,target,revision,environment,baseline,objective,unit,period,constraints,exclusions].allSatisfy { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    }
}

enum PrincipleOutcome: String, Codable, CaseIterable, Sendable {
    case success = "성공", failure = "실패", neutral = "변화 없음", unknown = "미확인"
}

enum PrincipleBasis: String, Codable, CaseIterable, Sendable {
    case observation = "관측 사실", statement = "사용자 진술", hypothesis = "모델 가설", measurement = "검사 결과"
}

struct PrincipleCase: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var reference: ExpertReference
    var policy: KnowledgePolicy
    var lineage = "", conditions = "", action = "", result = "", comparison = "", confounders = ""
    var observed = Date()
    var outcome: PrincipleOutcome = .unknown
    var basis: PrincipleBasis = .statement
    var included = true
    init(_ item: KnowledgeEvidence) {
        reference = ExpertReference(item)
        policy = item.policy
        lineage = item.hit.documentID.uuidString
    }
}

struct PrincipleHypothesis: Codable, Equatable, Sendable {
    var declined: Bool?
    static func independent(reviewer: String, author: String) -> Bool {
        func identity(_ s: String) -> String {
            s.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace }
        }
        let name = identity(reviewer)
        return !name.isEmpty && name != identity(author) && !["마루", "하루", "maru", "haru"].contains(name)
    }
    var condition = "", action = "", effect = "", mechanism = "", alternative = "", failure = "", falsifier = ""
    var differences = "", mitigation = "", author = "", reviewer = ""
    var supporting: Set<UUID> = [], opposing: Set<UUID> = []
    var complete: Bool {
        [condition,action,effect,mechanism,alternative,failure,falsifier,differences,mitigation,author,reviewer].allSatisfy { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    }
}

struct PrincipleStudy: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var version = 1
    var updated = Date()
    var projectID: String
    var problem = PrincipleProblem()
    var cases: [PrincipleCase] = []
    var hypothesis = PrincipleHypothesis()
    var selected: [PrincipleCase] { cases.filter(\.included) }
    var key: String { id.uuidString+"/"+String(version) }
}

enum PrincipleDecision: String, Codable, Sendable {
    case hold = "보류", insufficient = "근거 부족", revise = "수정 후 재검토", trial = "범위 내 실험 제안"
}

struct PrincipleAssessment: Codable, Equatable, Sendable {
    var decision: PrincipleDecision
    var reasons: [String]
    var independent: Int
    var ruleVersion: Int
}
