import Foundation
import CryptoKit

extension ExpertTarget {
    static func digest(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // Stable across locales; includes the signed artifact identity, not its file path.
    var fingerprint: String {
        Self.digest([domain.rawValue, projectID, project, commit, build, environment, artifact].joined(separator: "\u{0}"))
    }
}

enum ExpertReceipt {
    static func template(_ target: ExpertTarget, rule: String, at date: Date) -> String {
        let format = ExpertMeasurement.catalog(target.domain).first { $0.rule.id == rule }?.template ?? "<결과>"
        return "WB1 \(target.fingerprint) \(rule) \(ISO8601DateFormatter().string(from: date)) \(format)"
    }

    // Only target-bound records count. Never interpret prose as a pass.
    static func facts(_ item: KnowledgeEvidence, target: ExpertTarget, at date: Date) -> [ExpertFact] {
        guard target.domain.usesEvidence else { return [] }
        let stamp = target.fingerprint
        let measurements = ExpertMeasurement.catalog(target.domain)
        let iso = ISO8601DateFormatter()
        return item.hit.text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 5, fields[0] == "WB1", fields[1] == stamp,
                  let timestamp = iso.date(from: String(fields[3])), timestamp <= date,
                  iso.string(from: timestamp) == fields[3] else { return nil }
            if let measurement = measurements.first(where: { $0.rule.id == fields[2] }) {
                return measurement.fact(fields[4], target: target, date: timestamp, reference: ExpertReference(item))
            }
            let state: ExpertState
            let text: String
            if target.domain.fieldReview {
                guard ["basis", "challenge"].contains(fields[2]), ["passed", "failed"].contains(fields[4]) else { return nil }
                return ExpertFact(target: target, ruleID: String(fields[2]), state: fields[4] == "passed" ? .pass : .fail,
                                  observed: "분야 담당자 검토 기록 · 독립 검증 전", date: timestamp, reference: ExpertReference(item))
            }
            guard target.domain == .release else { return nil }
            switch (fields[2], fields[4]) {
            case ("tests", "passed"): state = .pass; text = "테스트 통과 기록"
            case ("tests", "failed"): state = .fail; text = "테스트 실패 기록"
            case ("recovery", "rehearsed"): state = .pass; text = "복구 절차 검토 및 리허설 완료 기록"
            case ("recovery", "failed"): state = .fail; text = "복구 리허설 실패 기록"
            default: return nil
            }
            return ExpertFact(target: target, ruleID: String(fields[2]), state: state, observed: text,
                              date: timestamp, reference: ExpertReference(item))
        }
    }
}

struct ExpertArchive: Codable, Equatable {
    var schema = 1
    var versions: [ExpertRules] = []
    var reports: [ExpertReport] = []
    var corrections: [ExpertCorrection]? = nil

    func current(_ domain: ExpertDomain) -> ExpertRules {
        guard let saved = versions.last(where: { $0.domain == domain }) else { return ExpertEngine.rules(domain) }
        return (try? ExpertEngine.upgraded(saved)) ?? ExpertEngine.rules(domain)
    }

    mutating func publish(_ proposal: ExpertRules) throws {
        try ExpertEngine.validate(proposal)
        let old = current(proposal.domain)
        guard old.version == proposal.version, old != proposal else { throw KnowledgeIssue("규칙 변경 내용을 다시 확인하세요.") }
        var next = proposal
        next.version += 1
        versions.append(next)
    }

    mutating func append(_ report: ExpertReport) throws {
        guard !expired(report), current(report.target.domain) == report.rules,
              reports.last(where: { $0.target == report.target })?.id == report.previous,
              !reports.contains(where: { $0.id == report.id }) else { throw KnowledgeIssue("최신 판정과 규칙으로 다시 검사하세요.") }
        reports.append(report)
    }
}

struct ExpertArchiveFile {
    let directory: URL
    private var file: URL { directory.appendingPathComponent("decisions.json") }

    func read() throws -> ExpertArchive {
        guard FileManager.default.fileExists(atPath: file.path) else { return ExpertArchive() }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw KnowledgeIssue("판정 기록 파일을 확인하세요.") }
        let archive = try JSONDecoder().decode(ExpertArchive.self, from: Data(contentsOf: file))
        guard archive.schema == 1 else { throw KnowledgeIssue("다른 버전의 판정 기록입니다. 해당 버전으로 열어 주세요.") }
        for rule in archive.versions { _ = try ExpertEngine.upgraded(rule) }
        return archive
    }

    func save(_ archive: ExpertArchive, replacing old: ExpertArchive) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw KnowledgeIssue("판정 기록 폴더에 접근할 수 없습니다.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, try read() == old else { throw KnowledgeIssue("다른 창에서 판정 기록이 변경되었습니다. 다시 불러오세요.") }
        try JSONEncoder().encode(archive).write(to: file, options: .atomic)
    }
}
