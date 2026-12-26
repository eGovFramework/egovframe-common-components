import Foundation

struct KnowledgeIssue: LocalizedError {
    let message: String
    let timedOut: Bool
    init(_ message: String, timedOut: Bool = false) {
        self.message = message
        self.timedOut = timedOut
    }
    var errorDescription: String? { message }
}

enum KnowledgePaths {
    @TaskLocal static var overrideRoot: URL?
    static var root: URL {
        overrideRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MARU WorkBench/knowledge", isDirectory: true)
    }
}

enum KnowledgePolicy: String, Codable, CaseIterable, Sendable {
    case blocked = "모델 전송 금지"
    case local = "이 Mac에서만"
    case any = "승인 후 원격 허용"
}

struct KnowledgeSource: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var tags = ""
    var folder: KnowledgeFolder
    var policy: KnowledgePolicy = .blocked
    var metadataOnly = false
    var exclusions: [String] = []
    var limitMB = 20
    var intervalMinutes = 0
    var paused = false
    // Absent in catalogs made before existing indexes could be connected.
    var legacyIndex: Bool?
    var retrieval: RetrievalMode?
    var usesHybrid: Bool { retrieval == .hybrid && !metadataOnly && policy != .blocked }
    var usesLegacyIndex: Bool { legacyIndex == true && !metadataOnly }

    func needsRebuild(from old: Self) -> Bool {
        folder != old.folder || exclusions != old.exclusions || metadataOnly != old.metadataOnly ||
            limitMB != old.limitMB || usesLegacyIndex != old.usesLegacyIndex
    }
}

struct KnowledgeHit: Codable, Identifiable, Hashable, Sendable {
    let sourceID: UUID
    let documentID: UUID
    let relative: String
    let revision: String
    let location: String
    let text: String
    let offset: Int
    var modified: Date = .distantPast
    var id: String { "\(sourceID):\(documentID):\(revision):\(offset)" }
}

struct KnowledgeEvidence: Identifiable, Hashable, Sendable {
    let hit: KnowledgeHit
    let sourceName: String
    let policy: KnowledgePolicy
    var id: String { hit.id }
}

struct KnowledgeProgress: Codable, Equatable, Sendable {
    var scanned = 0
    var indexed = 0
    var skipped = 0
    var bytes: Int64 = 0
    var failures: [String] = []
    var extracted = 0
}
