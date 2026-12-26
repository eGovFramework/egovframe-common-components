import Foundation

enum ExpertDomain: String, Codable, CaseIterable, Sendable {
    case release = "배포 준비", development = "개발환경", network = "네트워크", model = "모델 실행"
    case video = "영상", image = "이미지", embedded = "임베디드", reversing = "리버싱", legal = "법률", publicData = "공공데이터"
    var fieldReview: Bool {
        switch self {
        case .release, .development, .network, .model: return false
        default: return true
        }
    }
    var trial: Bool { self == .development || fieldReview }
    var usesEvidence: Bool { self == .release || trial }
    var displayTitle: String { trial ? (self == .development ? "개발·기여" : rawValue) + " · 시범" : rawValue }
}

struct ExpertTarget: Codable, Hashable, Sendable {
    let domain: ExpertDomain
    let project: String // display name, never a path
    let projectID: String // digest of the project path
    let commit: String
    let build: String
    let environment: String
    var artifact: String = ""
}

struct ExpertRule: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let expected: String
    let action: String
    var required: Bool = true
    var hours: Int = 24
}

struct ExpertRules: Codable, Equatable, Sendable {
    let domain: ExpertDomain
    var version: Int = 1
    var rules: [ExpertRule]
}

enum ExpertState: String, Codable, CaseIterable, Sendable {
    case pass = "통과", fail = "실패", unknown = "미확인"
}

struct ExpertReference: Codable, Hashable, Sendable {
    let sourceID: UUID
    let documentID: UUID
    let revision: String
    let offset: Int
    let location: String
}

struct ExpertFact: Codable, Equatable, Sendable {
    let target: ExpertTarget
    let ruleID: String
    let state: ExpertState
    let observed: String
    let date: Date
    var reference: ExpertReference? = nil
}

enum ExpertVerdict: String, Codable, Sendable {
    case blocked = "보류", insufficient = "근거 부족", ready = "배포 가능", satisfied = "기준 충족"
}

struct ExpertFinding: Codable, Identifiable, Equatable, Sendable {
    let rule: ExpertRule
    let state: ExpertState
    let reason: String
    let facts: [ExpertFact]
    var id: String { rule.id }
}

struct ExpertReport: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let target: ExpertTarget
    let rules: ExpertRules
    let date: Date
    let verdict: ExpertVerdict
    let findings: [ExpertFinding]
    let previous: UUID?
}
