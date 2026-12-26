import SwiftUI
import CryptoKit

struct ForgeSubmission: Identifiable {
    let id = UUID()
    let request: ForgeRequest
    let info: ForgeInfo
    let project: String
    let item: ForgeItem?
    let intent: String

    var label: String {
        switch request.operation {
        case "issue": return "이슈 게시"
        case "draft": return info.github ? "Draft PR 게시" : "Draft MR 게시"
        case "release": return "기존 태그에 릴리즈 초안 생성"
        case "retry": return "실패 작업 재실행"
        case "label": return "GitLab 보드 라벨 변경"
        case "field": return "GitHub 프로젝트 필드 변경"
        case "wiki": return "Wiki 변경 게시"
        case "reply": return "리뷰 스레드 답변"
        case "resolve": return "리뷰 스레드 해결"
        case "ready": return "초안에서 검토 준비로 전환"
        case "edit": return "내 글 수정"
        case "closeIssue": return "이슈 닫기"
        case "reopenIssue": return "이슈 다시 열기"
        case "reviewer": return "검토 요청"
        case "rerequest": return "검토 재요청"
        case "assign": return "담당자 추가"
        default: return "댓글 게시"
        }
    }
}

extension ForgeSubmission {
    var draftTag: String {
        let target = [info.host, String(info.user), String(info.target.id), String(info.source.id),
                      info.tree.key, request.operation, request.object, request.thread]
        let digest = SHA256.hash(data: Data(target.joined(separator: "\0").utf8))
        return "기여 초안 · " + digest.map { String(format: "%02x", $0) }.joined()
    }
}

private struct ForgePreview: Decodable {
    let ticket, before, route, method, preview: String
}

private struct ForgeReceipt: Decodable { let message: String }
private struct ForgeWiki: Decodable { let version, content, title: String }
private struct ForgeTemplate: Decodable, Identifiable {
    let id, path, body, advisory: String
}

struct ForgeComposer: View {
    let submission: ForgeSubmission
    @ObservedObject var store: SprintStore
    let published: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var query = ForgeRequest()
    @ViewState private var preview: ForgePreview?
    @ViewState private var busy = false
    @ViewState private var warning = ""
    @ViewState private var approve = false
    @ViewState private var form = "버그"
    @ViewState private var forms = [ForgeTemplate]()
    @ViewState private var formID = ""
    @ViewState private var base: ForgeWiki?
    @ViewState private var latest: ForgeWiki?
    @ViewState private var saved: SprintNoteDraft?
    @ViewState private var draftTag = ""
    @AppStorage("workspaceSourcesEnabled") private var sources = true

    private var operation: String { submission.request.operation }
    private var template: String {
        switch operation {
        case "issue":
            switch form {
            case "기능": return "## 해결할 문제\n\n## 제안\n\n## 대안과 영향\n"
            case "문서": return "## 문서 위치\n\n## 현재 안내\n\n## 변경 제안\n"
            default: return "## 재현 단계\n\n## 기대 결과\n\n## 실제 결과\n\n## 환경\n"
            }
        case "draft": return "## 변경 요약과 관련 이슈\n\n## 실행한 검사와 미실행 사유\n\n## 문서·화면 변경\n\n## 호환성 및 복구 방법\n\n## 검토 요청 사항\n"
        default: return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WBSectionTitle(submission.label, symbol: "paperplane")
            ForgeDirection(info: submission.info)
            if let item = submission.item { Text(verbatim: item.title + " · " + item.detail).textSelection(.enabled) }
            if let preview {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: preview.before)
                        Text(verbatim: preview.method + " " + preview.route).fontWeight(.medium)
                        Text(verbatim: preview.preview).font(.body.monospaced())
                        if operation == "issue" || operation == "draft" {
                            let missing = PublishChecklist.unresolved(in: query.body)
                            if !missing.isEmpty {
                                WBNotice("미작성 가능성이 있는 본문 행: " + missing.prefix(10).map(String.init).joined(separator: ", ") + (missing.count > 10 ? " 외 \(missing.count - 10)개" : ""), tint: .orange)
                            }
                        }
                    }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                WBNotice("5분 동안 한 번만 승인할 수 있습니다. 응답이 없으면 공식 화면에서 먼저 확인하세요.")
            } else { editor }
            if sources && preview == nil && !draftTag.isEmpty {
                localDrafts
            }
            if !warning.isEmpty { WBNotice(warning, tint: .orange) }
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if preview != nil {
                    Button("수정") { preview = nil; query.reviewed = false }
                    Button(submission.label + "…") { approve = true }.buttonStyle(.borderedProminent)
                        .confirmationDialog("\(submission.info.host) · \(submission.info.account) 계정으로 실행할까요?", isPresented: $approve, titleVisibility: .visible) {
                            Button(submission.label + " 승인", role: .destructive) { send(true) }
                        }
                } else {
                    Button("원격 판본 재조회 및 미리보기") { send(false) }.disabled(!query.reviewed)
                }
            }
        }.padding(20).frame(width: 700, height: 680).disabled(busy).interactiveDismissDisabled()
        .onAppear {
            query = submission.request
            if ["issue", "draft", "release", "comment", "reply"].contains(operation) { draftTag = submission.draftTag }
            if submission.intent == "기능 제안" { form = "기능" }
            if submission.intent == "문서 수정" { form = "문서" }
            if operation == "wiki" { loadWiki() }
            if operation == "edit" {
                query.title = submission.item?.subject ?? ""
                query.body = submission.item?.content ?? ""
            }
        }
        .onChange(of: ForgeDraftBinding(query)) {
            query.reviewed = false
            query.ticket = ""
            preview = nil
        }
    }

    @ViewBuilder private var localDrafts: some View {
        let drafts = store.data.drafts.filter { $0.project == submission.project && $0.localOnly && $0.tags == draftTag && $0.base == nil }
        HStack {
            Button("이 Mac 자료함에 임시 저장") {
                var draft = saved ?? SprintNoteDraft(sprintID: nil)
                draft.project = submission.project
                draft.origin = submission.item?.url ?? submission.info.url
                draft.tags = draftTag
                draft.title = query.title
                draft.body = query.body
                var stored: SprintNoteDraft?
                if store.update({ stored = try SprintNotebook.save(draft, expected: saved?.stamp, in: &$0) }) {
                    saved = stored
                    warning = ""
                } else { warning = store.error }
            }.disabled(query.body.isEmpty && query.title.isEmpty)
            if !drafts.isEmpty {
                Menu("저장본 불러오기") {
                    ForEach(drafts) { draft in
                        Button("\(draft.label.prefix(32)) · \(draft.updated.formatted())") {
                            saved = draft
                            query.title = draft.title; query.body = draft.body
                            query.reviewed = false; query.close = false; preview = nil; query.ticket = ""
                        }
                    }
                }.disabled(!query.body.isEmpty || !query.title.isEmpty)
            }
            if let saved {
                Text("저장 \(saved.updated.formatted(date: .omitted, time: .standard))")
                Button("저장본 삭제", role: .destructive) {
                    if store.update({ try SprintNotebook.discard(saved, in: &$0) }) { self.saved = nil }
                    else { warning = store.error }
                }
            }
        }.controlSize(.small)
        Text("제목·본문만 보관하며 게시 후에도 남습니다. 빈 편집기에서 저장본을 불러오고 다시 검토하세요.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var editor: some View {
        if operation == "retry" {
            WBNotice("해당 커밋의 작업을 다시 실행합니다. 비용·배포·비밀 변수 사용 여부를 직접 확인하세요.", tint: .orange)
            Spacer()
        } else if operation == "closeIssue" || operation == "reopenIssue" {
            WBNotice("원격 이슈 상태를 변경합니다. 로컬 스프린트 작업의 상태와 일정은 유지합니다.", tint: .orange)
            Spacer()
        } else if ["reviewer", "rerequest", "assign"].contains(operation) {
            TextField("저장소 구성원 로그인 이름 한 명", text: $query.body)
            WBNotice("계정 이름을 호스트에 보내 저장소 역할을 확인합니다. 승인하면 대상에게 알림이 갈 수 있습니다.")
            Spacer()
        } else if operation == "resolve" || operation == "ready" {
            WBNotice(operation == "resolve" ? "선택한 스레드를 해결 상태로 바꿉니다. 답변은 게시하지 않습니다." :
                     "리뷰 요청 알림·CI가 시작될 수 있습니다. 병합은 수행하지 않습니다.", tint: .orange)
            Spacer()
        } else if operation == "wiki" {
            HStack {
                Button("현재 원문 조회", action: loadWiki)
                if let latest, latest.version != base?.version {
                    Button("차이를 검토하고 새 원문을 기준으로 선택") {
                        base = latest; query.version = latest.version; query.reviewed = false
                    }
                }
            }
            HStack(alignment: .top) {
                if let base { wikiColumn("최초 원문", base.content) }
                if let latest, latest.version != base?.version { wikiColumn("변경된 원문", latest.content) }
                VStack {
                    Text("내 초안")
                    TextEditor(text: $query.body).disabled(base == nil).border(.secondary.opacity(0.4))
                }
            }.font(.caption.monospaced())
            Text("첨부·링크의 공개 범위를 확인하세요. 원문이 바뀌면 새 원문과 직접 병합한 뒤 재검토하세요.")
        } else if operation == "field", let item = submission.item {
            Text(verbatim: "현재 값 · " + item.state)
            Picker("변경할 값", selection: $query.body) {
                Text("선택하세요").tag("")
                ForEach(item.options ?? []) { option in Text(verbatim: option.name).tag(option.id) }
            }
            Text("해당 이슈의 선택한 필드 한 개만 변경합니다. 스프린트 상태는 유지됩니다.")
            Spacer()
        } else if operation == "label" {
            TextField("이전 컬럼 라벨 (미분류는 비움)", text: $query.title)
            TextField("이동할 컬럼 라벨", text: $query.body)
            Text("스프린트 상태는 바뀌지 않습니다. 단일 프로젝트 보드의 라벨만 이동합니다.")
            Spacer()
        } else {
            if operation == "issue" {
                HStack {
                    Picker("양식", selection: $form) {
                        ForEach(["버그", "기능", "문서"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented)
                    let suffix = submission.info.github ? "/issues/new/choose" : "/-/issues/new"
                    if let url = URL(string: submission.info.url + suffix) { Link("공식 양식", destination: url) }
                }
                Text("중복 이슈를 먼저 검색하세요. 구조화된 양식과 보안 신고는 공식 경로를 이용하세요.")
            }
            if operation != "comment" && operation != "reply" {
                TextField(operation == "release" ? "기존 태그" : "제목", text: $query.title)
                    .disabled(operation == "edit" && !submission.info.github && query.section == "requests")
            }
            if !template.isEmpty {
                HStack {
                    Button("기본 양식 추가") { query.body += template }
                    Button("워크트리 양식 조회") { loadForms() }
                    if !forms.isEmpty {
                        Picker("로컬 양식", selection: $formID) {
                            ForEach(forms) { Text(verbatim: $0.path).tag($0.id) }
                        }.labelsHidden()
                    }
                }
                if let chosen = forms.first(where: { $0.id == formID }) {
                    HStack {
                        Text(chosen.advisory).foregroundStyle(.secondary)
                        if !chosen.body.isEmpty { Button("본문에 추가") { loadForms(adding: chosen.id) } }
                    }
                }
            }
            TextEditor(text: $query.body).font(.body.monospaced()).border(.secondary.opacity(0.4))
            Toggle("Fixes 등 이슈 자동 종료 문구 허용", isOn: $query.close)
        }
        Toggle("대상·공개 범위·개인 정보·서비스 실행 영향을 직접 검토했습니다", isOn: $query.reviewed)
    }

    private func wikiColumn(_ label: String, _ value: String) -> some View {
        VStack {
            Text(label)
            ScrollView { Text(verbatim: value).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }

    private func loadForms(adding id: String? = nil) {
        busy = true; warning = ""
        var lookup = submission.request
        lookup.treeKey = submission.info.tree.key
        lookup.treeSHA = submission.info.tree.sha
        Task { @MainActor in
            defer { busy = false }
            do {
                forms = try await lookup.call("templates", project: submission.project)
                formID = forms.first?.id ?? ""
                if let id {
                    guard let selected = forms.first(where: { $0.id == id }) else {
                        warning = "양식이 변경되었습니다. 새 판본을 확인하세요."; return
                    }
                    formID = id
                    query.body += (query.body.isEmpty ? "" : "\n\n") + selected.body
                } else if forms.isEmpty { warning = "이 워크트리에 읽을 수 있는 양식이 없습니다." }
            } catch { forms = []; warning = error.localizedDescription }
        }
    }
    private func loadWiki() {
        busy = true; warning = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                let page: ForgeWiki = try await query.call("wiki", project: submission.project)
                latest = page
                if base == nil { base = page; query.version = page.version; query.body = page.content }
                query.reviewed = false
            } catch { warning = error.localizedDescription }
        }
    }

    private func send(_ publish: Bool) {
        busy = true; warning = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                if publish, let preview {
                    query.ticket = preview.ticket
                    let receipt: ForgeReceipt = try await query.call("publish", project: submission.project)
                    published(receipt.message); dismiss()
                } else {
                    let value: ForgePreview = try await query.call("preview", project: submission.project)
                    preview = value
                }
            } catch {
                preview = nil; query.reviewed = false; warning = error.localizedDescription
            }
        }
    }
}
