import SwiftUI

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

struct MediaSupport: View {
    var body: some View {
        DisclosureGroup("제품별 원본·출력·사본 편집 지원") {
            VStack(alignment: .leading, spacing: 6) {
                Text("검증된 CLI · 설치 경로와 판본이 일치할 때만 사본에서 생성")
                ForEach([ArtifactRenderer.fig, .vector, .photo, .cad, .effect], id: \.rawValue) { tool in
                    Text("\(tool.rawValue) \(tool.version) → \(tool.outputs.joined(separator: ", ").uppercased())")
                }
                Text("원본 내용 검토 · 제품 CLI 생성 및 대상 앱 호환성 미검증")
                Text("WordCraft · DOCX 본문 / PdfCraft · PDF 쪽과 검색")
                Text("GridCraft · XLSX 셀·인쇄 범위 / DeckCraft · PPTX 발표 순서와 본문")
                Text("DesignCraft · IDML 펼침면·본문 / LightCraft · DNG 등 시스템 디코딩과 JPEG 미리보기 저장")
                Text("기존 출력 검토 · 프로젝트 렌더와 연결 소스 확인 미지원")
                Text("AniCraft·FilmCraft · MP4/MOV / SoundCraft·LoopCraft · WAV 등 구간 반복")
                Text("TextureCraft·MaterialCraft · PNG 등 맵의 채널·노출 (3D 조명 렌더 아님)")
                Text(".anicraft·.tcraft는 사본 전달만 지원합니다. 등록된 시스템·응용 프로그램 폴더의 앱만 직접 선택할 수 있습니다. 열기 요청 성공은 편집·재열기 확인이 아닙니다. Figma 교환은 실험적입니다. MCP·플러그인 자동 실행 없음.")
                #if arch(arm64)
                Text(ProcessInfo.processInfo.operatingSystemVersionString + " · arm64")
                #elseif arch(x86_64)
                Text(ProcessInfo.processInfo.operatingSystemVersionString + " · x86_64")
                #endif
            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }.font(.caption).foregroundStyle(.secondary)
    }
}
