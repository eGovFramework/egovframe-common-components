import SwiftUI

struct PeerConflictAssistant: View {
    @ObservedObject var sync: PeerSync
    let conflict: PeerConflict
    let fieldNames: [String: String]
    @Binding var draft: PeerRecord?
    @ViewState private var models: [SprintModelTarget] = []
    @ViewState private var modelID = ""
    @ViewState private var field = ""
    @ViewState private var related = false
    @ViewState private var preview: PeerConflictReview?
    @ViewState private var suggestion: SprintProposal.Patch?
    @ViewState private var message = ""
    @ViewState private var job: Task<Void, Never>?
    @ViewState private var replace = false

    private var current: Bool { sync.online && sync.conflicts.contains(conflict) }

    var body: some View {
        Section("AI 병합 제안 · 선택 사항") {
            Text("이 Mac에 등록된 로컬 모델만 사용합니다. 원본의 허용된 필드만 보내며 편집본·초안·기기 정보는 보내지 않습니다. 제안은 자동 저장·실행하지 않습니다.")
                .foregroundStyle(.secondary)
            if !sync.online { Text("오프라인에서는 모델 요청을 할 수 없습니다.").foregroundStyle(.orange) }
            Group {
                Button("로컬 모델 목록 조회") { run(nil) }
                if !models.isEmpty {
                    Picker("처리 모델", selection: $modelID) {
                        Text("선택하세요").tag("")
                        ForEach(models) { Text(verbatim: $0.label).tag($0.id) }
                    }.onChange(of: modelID) { clear() }
                    Picker("검토 목적", selection: $field) {
                        Text("중복·작업·일정·의존성 검토").tag("")
                        ForEach(["title", "goal", "body", "criteria", "next"], id: \.self) { key in
                            if draft?.fields[key] != nil { Text("\(fieldNames[key] ?? key) 병합 문안").tag(key) }
                        }
                    }.onChange(of: field) { clear() }
                    Toggle("같은 범위에 공유한 다른 작업·일정도 포함 (최대 32건)", isOn: $related)
                        .onChange(of: related) { clear() }
                    Button("보낼 내용 미리 보기") {
                        clear()
                        do { preview = try prepare() }
                        catch { message = error.localizedDescription }
                    }.disabled(modelID.isEmpty)
                }
            }.disabled(!current || job != nil)
            if let preview {
                Text(verbatim: "이 Mac · \(preview.target.label)\n추가 작업·일정 \(preview.included)건 · 제외 \(preview.omitted)건 · \(preview.prompt.utf8.count)바이트")
                Text(verbatim: preview.prompt).font(.callout).textSelection(.enabled)
                Button("위 내용만 한 번 전송 승인·제안 요청") {
                    guard current, (try? prepare()) == preview else {
                        clear(); message = "자료나 권한이 바뀌었습니다. 보낼 내용을 다시 확인하세요."; return
                    }
                    run(preview)
                }.disabled(!current || job != nil)
            }
            if let job {
                HStack {
                    ProgressView().controlSize(.small)
                    Button("요청 중단") { job.cancel() }
                }
            }
            if !message.isEmpty { Text(verbatim: message).foregroundStyle(.secondary) }
            if let suggestion {
                Text("AI 제안 · 미반영").font(.headline)
                Text(verbatim: suggestion.after).textSelection(.enabled)
                Text(verbatim: "차이 · \(suggestion.reason)\n기대 효과 · \(suggestion.effect)\n작업·완료 조건 · \(suggestion.criteria)\n위험 · \(suggestion.risk)\n확인 질문 · \(suggestion.question)").textSelection(.enabled)
                if !field.isEmpty {
                    Button("제안을 편집본에 옮기기…") { replace = true }
                        .alert("편집본의 \(fieldNames[field] ?? field) 값을 바꿀까요?", isPresented: $replace) {
                            Button("취소", role: .cancel) {}
                            Button("문안만 옮기기") {
                                draft?.fields[field] = suggestion.after
                                message = "편집본에 옮겼습니다. 내용을 검토한 후 편집본으로 해결하세요."
                            }
                        }
                }
            }
        }
        .onDisappear { job?.cancel() }
        .onChange(of: current) { if !current { job?.cancel(); clear() } }
    }

    private func prepare() throws -> PeerConflictReview {
        guard current, let target = models.first(where: { $0.id == modelID }) else {
            throw SprintIssue("연결 상태와 선택한 모델을 확인하세요.")
        }
        return try PeerConflictReview(conflict: conflict, field: field.isEmpty ? nil : field,
                                      related: related ? sync.reviewRecords(conflict) : [], target: target)
    }

    private func clear() { preview = nil; suggestion = nil; message = "" }

    private func run(_ approved: PeerConflictReview?) {
        guard job == nil, current else { return }
        clear()
        if approved == nil { models = []; modelID = "" }
        job = Task { @MainActor in
            defer { job = nil }
            do {
                guard current else { return }
                if let approved, try prepare() != approved { throw SprintIssue("검토 범위 변경") }
                let result = try await PeerConflictReview.send(approved: approved)
                try Task.checkCancellation()
                guard current else { return }
                if let approved {
                    guard let answer = result.answer, try prepare() == approved else { throw SprintIssue("모델 응답 또는 범위 변경") }
                    suggestion = try approved.suggestion(answer)
                } else {
                    models = (result.models ?? []).filter { $0.local && $0.id.hasPrefix("maru-") }
                    if models.isEmpty { message = "사용할 로컬 모델이 없습니다. 이 Mac의 모델 설정을 확인하세요." }
                }
            } catch {
                message = Task.isCancelled ? "중단했습니다. 이미 보낸 자료는 회수할 수 없습니다." : "모델 설정·응답 형식 또는 검토 자료가 달라졌는지 확인하세요. 자동 재시도하지 않았습니다."
            }
        }
    }
}
