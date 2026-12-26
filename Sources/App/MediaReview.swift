import SwiftUI
import CryptoKit

struct MediaReview {
    let project: String
    let source: ArtifactFile
    let result: ArtifactFile?
    let detail: String
    let location: String
    let comment: String

    func attach(to task: UUID, in data: inout SprintData) throws {
        guard !project.isEmpty, let index = data.tasks.firstIndex(where: { $0.id == task && $0.project == project }),
              !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ArtifactError("프로젝트 작업과 의견을 확인하세요.") }
        var draft = SprintNoteDraft(sprintID: data.tasks[index].sprintID)
        draft.project = project
        draft.title = "결과물 검토 · " + source.url.lastPathComponent
        draft.tags = "결과물, 검토"
        draft.body = ["원본 SHA-256 " + source.digest, result.map { "출력 \($0.ext.uppercased()) SHA-256 " + $0.digest } ?? "",
                      detail, location, comment].filter { !$0.isEmpty }.joined(separator: "\n")
        let saved = try SprintNotebook.save(draft, expected: nil, in: &data)
        try SprintNotebook.commit(saved, in: &data)
        data.tasks[index].sourceIDs.append(draft.noteID)
        data.tasks[index].updated = Date()
    }
}

struct MediaReviewForm: View {
    let project: String
    let source: ArtifactFile
    let result: ArtifactFile?
    let detail: String
    let location: String
    @EnvironmentObject private var store: SprintStore
    @ViewState private var task: UUID?
    @ViewState private var comment = ""
    @ViewState private var message = ""

    var body: some View {
        DisclosureGroup("스프린트 검토 의견" + (location.isEmpty ? "" : " · " + location)) {
            Picker("작업", selection: $task) {
                Text("프로젝트 작업 선택").tag(UUID?.none)
                ForEach(store.data.tasks.filter { $0.project == project }) { item in Text(item.title).tag(Optional(item.id)) }
            }
            TextField("교정 내용·재열기 확인 결과", text: $comment, axis: .vertical)
            Button("판본과 의견을 로컬 자료함에 연결") {
                guard let task else { return }
                let review = MediaReview(project: project, source: source, result: result, detail: detail, location: location, comment: comment)
                if store.update({ try review.attach(to: task, in: &$0) }) {
                    message = "연결했습니다. 파일 자체는 첨부하지 않았습니다."
                    comment = ""
                } else { message = store.error }
            }.disabled(task == nil || comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !message.isEmpty { Text(message).font(.caption) }
        }
    }
}

struct MediaProduct: Identifiable {
    let id: String
    let formats: [String]
    let preview: String
    let outputs: String
    var renderer: ArtifactRenderer? { ArtifactRenderer(ext: formats[0]) }

    static let all = [
        Self(id: "FigCraft", formats: ["figcraft", "fig"], preview: "내장 그림·프레임·단일 문서 문구", outputs: "PNG·PDF"),
        Self(id: "VectorCraft", formats: ["vectorcraft", "svg"], preview: "SVG 경로·글꼴 주의", outputs: "PNG·PDF"),
        Self(id: "PhotoCraft", formats: ["pcraft", "psd"], preview: "합성 그림·레이어", outputs: "PNG"),
        Self(id: "CADCraft", formats: ["dxf", "dwg"], preview: "텍스트 DXF 레이어·치수·단위", outputs: "PNG·PDF"),
        Self(id: "EffectCraft", formats: ["ecproj"], preview: "컴포지션·참조", outputs: "PNG·MP4"),
        Self(id: "WordCraft", formats: ["docx"], preview: "본문·명시적 쪽 나눔", outputs: "PDF·그림"),
        Self(id: "PdfCraft", formats: ["pdf"], preview: "쪽·검색", outputs: "PDF·그림"),
        Self(id: "GridCraft", formats: ["xlsx"], preview: "시트·값·인쇄 범위", outputs: "PDF·그림"),
        Self(id: "DeckCraft", formats: ["pptx"], preview: "발표 순서·본문", outputs: "PDF·그림"),
        Self(id: "DesignCraft", formats: ["idml"], preview: "펼침면·본문", outputs: "PDF·그림"),
        Self(id: "LightCraft", formats: ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"], preview: "시스템 RAW 디코더 의존", outputs: "JPEG"),
        Self(id: "AniCraft", formats: ["anicraft"], preview: "장면·레이어", outputs: "그림·MP4·MOV"),
        Self(id: "FilmCraft", formats: ["fcproj"], preview: "시퀀스·미디어 참조", outputs: "MP4·MOV"),
        Self(id: "SoundCraft", formats: ["scraft", "scraftz"], preview: "트랙·오디오 참조", outputs: "WAV·AIFF"),
        Self(id: "LoopCraft", formats: ["loopproj"], preview: "트랙·채널·샘플 참조", outputs: "WAV·AIFF"),
        Self(id: "TextureCraft", formats: ["tcraft"], preview: "내장 그림·세트·레이어", outputs: "PNG 맵"),
        Self(id: "MaterialCraft", formats: ["sbs", "mcraft"], preview: "그래프·출력 채널", outputs: "PNG 맵")
    ]

    static func product(for ext: String) -> Self? { all.first { $0.formats.contains(ext) } }
}

struct MediaReopenRecord: Codable {
    enum Result: String, CaseIterable, Codable {
        case match = "내용 일치", difference = "차이 발견", failed = "열리지 않음"
    }
    let projectID: String
    let digest: String
    let ext: String
    let application: String
    let version: String
    let environment: String
    let result: Result
    let date: Date

    static let key = "artifactReopenChecks"
    static var currentEnvironment: String {
        #if arch(arm64)
        ProcessInfo.processInfo.operatingSystemVersionString + " · arm64"
        #else
        ProcessInfo.processInfo.operatingSystemVersionString + " · x86_64"
        #endif
    }

    static func projectID(_ project: String) -> String {
        Data(SHA256.hash(data: Data(project.utf8))).base64EncodedString()
    }

    var description: String { "사용자 확인 · \(application) \(version) · \(result.rawValue) · \(date.formatted()) · \(environment)" }

    static func read(_ archive: Data) throws -> [Self] {
        archive.isEmpty ? [] : try JSONDecoder().decode([Self].self, from: archive)
    }

    func saving(in archive: Data) throws -> Data {
        var history = try Self.read(archive)
        history.removeAll { $0.projectID == projectID && $0.ext == ext && $0.digest == digest && $0.application == application && $0.version == version }
        if history.count >= 100 { history.removeSubrange(99...) }
        history.insert(self, at: 0)
        return try JSONEncoder().encode(history)
    }

    func matches(_ file: ArtifactFile, projectID: String) -> Bool {
        self.projectID == projectID && ext == file.ext && digest == file.digest
    }
}

struct MediaSupport: View {
    let project: String
    @AppStorage(MediaReopenRecord.key) private var archive = Data()
    @ViewState private var expanded = false

    var body: some View {
        DisclosureGroup("제품별 원본·출력·사본 편집 지원", isExpanded: $expanded) {
            if expanded {
                let id = MediaReopenRecord.projectID(project)
                let history = (try? MediaReopenRecord.read(archive))?.filter { $0.projectID == id } ?? []
                VStack(alignment: .leading, spacing: 6) {
                    Text("설치 앱과 호환 여부는 구분합니다. 선택한 파일을 등록한 응용 프로그램만 사본을 열 수 있습니다. MCP 편집은 전 제품 미지원입니다.")
                    ForEach(MediaProduct.all) { product in
                        Text(product.id + " · " + product.formats.joined(separator: " / ").uppercased()).bold()
                        Text("원본 \(product.preview) · 기존 출력 \(product.outputs)")
                        if let tool = product.renderer {
                            Text("생성·내보내기: \(tool.binary) \(tool.version) 필요 · \(tool.outputs.joined(separator: " / ").uppercased())")
                        } else {
                            Text("원본 렌더 미지원 · 내보내기: 새 사본·연결 출력" + (product.id == "LightCraft" ? "·보정 미리보기 JPEG" : ""))
                        }
                        let checked = history.first { product.formats.contains($0.ext) && $0.application.caseInsensitiveCompare(product.id) == .orderedSame }
                        Text("외부 편집: 등록 앱 사본 전달 · 해당 제품 재열기: " + (checked.map { "\($0.digest.prefix(12)) · \($0.description)" } ?? "미확인"))
                        Divider()
                    }
                    Text("Figma 교환은 실험적입니다. 앱 요청으로 호환 판정을 대신하지 않습니다. 열기 결과는 파일 경로·내용 없이 최근 100건까지 이 Mac에 보관합니다.")
                    if let figma = history.first(where: { $0.ext == "fig" && $0.application == "Figma" }) {
                        Text("Figma · \(figma.digest.prefix(12)) · \(figma.description)")
                    }
                    Text(MediaReopenRecord.currentEnvironment)
                    if !history.isEmpty {
                        Button("이 프로젝트 재열기 기록 지우기") {
                            if let all = try? MediaReopenRecord.read(archive), let updated = try? JSONEncoder().encode(all.filter { $0.projectID != id }) {
                                archive = updated
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
        }.font(.caption).foregroundStyle(.secondary)
    }
}
