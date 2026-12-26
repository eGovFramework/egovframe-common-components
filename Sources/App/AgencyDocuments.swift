import SwiftUI
import AppKit

struct ManualDispatchStatus: View {
    let release: AgencyRelease
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("제출본 식별자 · \(release.id.uuidString)").font(.caption.monospaced()).textSelection(.enabled)
            switch release.stage {
            case .uncertain:
                WBNotice("재제출 보류 · 공식 제출 내역에서 수신처·제목·시각을 대조하세요. 조회되지 않으면 담당 기관에 문의한 뒤 제출 또는 미제출 근거를 기록하세요.", tint: .orange)
            case .frozen, .notSent:
                Text("공식 채널에서 직접 제출하세요. 응답이 끊기면 다시 보내지 말고 ‘제출 결과 미확인’을 기록하세요.")
            case .sent:
                Text("기관의 접수증과 접수 번호를 확인하세요. 제출과 접수는 다릅니다.")
            case .received:
                Text("공식 접수 근거를 보관하세요. 접수는 최종 승인과 다릅니다.")
            case .rejected:
                Text("기존 제출본은 그대로 보관합니다. 보완 기한 안에 개정본을 검토하세요.")
            }
        }
    }
}

struct AgencyDocuments: View {
    let project: Inventory.Project
    @Environment(\.dismiss) private var dismiss
    @ViewState private var archive = AgencyArchive()
    @ViewState private var draft = AgencyDraft()
    @ViewState private var review: (release: AgencyRelease, folder: URL)?
    @ViewState private var replacement: AgencyForm?
    @ViewState private var renaming: AgencyFile?
    @ViewState private var attachmentName = ""
    @ViewState private var releaseID: UUID?
    @ViewState private var inspected = false
    @ViewState private var clean = false
    @ViewState private var ready = false
    @ViewState private var busy = false
    @ViewState private var message = ""
    @ViewState private var page = "작성"
    @ViewState private var note = ""
    @ViewState private var proof: AgencyFile?
    @ViewState private var deadline = Date()
    private var store: AgencyStore { AgencyStore(project: project.url) }
    private var selected: AgencyRelease? { archive.releases.first { $0.id == releaseID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("문서 작업대 · \(project.name)", systemImage: "doc.on.doc").font(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("닫기") { perform { try save(); dismiss() } }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            Text("이 Mac의 Application Support에만 보관 · 저장소·동기화·모델 전송 제외 · 전자결재나 발송은 하지 않습니다.")
                .font(.caption).foregroundStyle(.secondary).help(store.directory.path)
            Picker("단계", selection: $page) {
                ForEach(["작성", "서식과 붙임", "내부 검토", "제출함"], id: \.self) { Text($0) }
            }.labelsHidden().pickerStyle(.segmented)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if page == "제출함" { inbox }
                    else {
                        draftPicker
                        Divider()
                        switch page {
                        case "작성": editor
                        case "서식과 붙임": forms
                        default: checklist
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }.disabled(!ready)
            Divider()
            HStack {
                Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                Button("초안 저장") { perform { try save(); message = "이 Mac에 저장했습니다." } }.disabled(!ready)
            }
        }
        .padding(20).frame(minWidth: 710, idealWidth: 860, minHeight: 560, idealHeight: 730)
        .disabled(busy).interactiveDismissDisabled()
        .onAppear {
            perform {
                archive = try store.load()
                if let first = archive.drafts.first { draft = first }
                releaseID = archive.releases.last?.id
                ready = true
            }
        }
        .onChange(of: draft) { _, _ in review = nil; inspected = false; clean = false }
        .onChange(of: releaseID) { _, _ in note = ""; proof = nil; deadline = Date() }
        .task(id: draft) {
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            if ready { perform { try save() } }
        }
    }

    private var draftPicker: some View {
        HStack {
            Menu("초안 전환") {
                ForEach(archive.drafts) { item in
                    Button("\(item.recipient) · \(item.title.isEmpty ? item.kind.rawValue : item.title)") {
                        perform { try save(); draft = archive.drafts.first(where: { $0.id == item.id }) ?? item }
                    }
                }
            }.fixedSize()
            Menu("새 문서") {
                ForEach(AgencyDraft.Kind.allCases, id: \.self) { kind in
                    Button(kind.rawValue) { perform { try save(); draft = AgencyDraft(kind: kind); page = "작성" } }
                }
            }.fixedSize()
            Spacer()
            Text(draft.kind.rawValue).bold()
            Text(draft.recipient).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private var editor: some View {
        Group {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("수신처·독자")
                    TextField("기관·부서 또는 공개 대상", text: $draft.recipient)
                        .disabled(!draft.attachments.isEmpty || draft.form != nil || draft.previous != nil)
                }
                if draft.kind == .letter {
                    GridRow { Text("발신") ; TextField("발신 주체와 담당 연락처", text: $draft.sender) }
                }
                GridRow { Text("제목"); TextField("문서 제목", text: $draft.title) }
                GridRow { Text("대상 판본"); TextField("버전 또는 기준일", text: $draft.version).disabled(draft.evidence != nil) }
                if draft.previous != nil {
                    GridRow { Text("개정 사유"); TextField("보완 내용과 재발행 사유", text: $draft.reason) }
                }
            }
            if draft.kind != .letter {
                GroupBox("저장소 변경 근거 · 커밋된 파일만") {
                    VStack(alignment: .leading) {
                        HStack {
                            TextField("기준 태그·커밋", text: $draft.base)
                            Image(systemName: "arrow.right")
                            TextField("대상 태그·커밋", text: $draft.target)
                            TextField("모듈 경로 (선택)", text: $draft.scope)
                            Button("변경 수집") {
                                work {
                                    let evidence = try await AgencyTool.changes(project: project.url, draft: draft)
                                    draft.refresh(evidence)
                                    message = "\(evidence.rows.count)개 파일 대조 · 민감 경로 제외 · 시험 미실행"
                                }
                            }
                        }
                        Text("파일명·문서 소제목과 번호 매긴 절차에서 변경 후보를 찾습니다. 원문과 대조한 뒤 승인하세요.").font(.caption)
                        if let source = draft.evidence {
                            DisclosureGroup("근거 \(source.rows.count)건 · \(draft.collected?.formatted() ?? "")") {
                                VStack(alignment: .leading) {
                                    Text("\(project.id) · \(source.base) → \(source.target)").font(.caption.monospaced())
                                    ForEach(source.rows, id: \.path) { row in
                                        Text("\(row.kind) · \(row.action) · \(row.path) \(row.sections.joined(separator: ", "))")
                                    }
                                }.textSelection(.enabled)
                            }
                        }
                    }.padding(6)
                }
            }
            let pending = draft.sections.lazy.filter { $0.proposal != nil }.count
            if pending > 0 {
                WBNotice("새 제안 \(pending)건 · 현재 본문을 유지하고 있습니다. 단락별로 비교하고 선택한 뒤 검토를 마치세요.", tint: .orange)
            }
            ForEach($draft.sections) { $section in
                AgencyParagraph(section: $section)
            }
        }
    }

    @ViewBuilder private var forms: some View {
        if draft.kind == .letter {
            Text("기관이 배포한 빈 서식만 등록하세요. TXT·MD·HWPX·DOCX·XLSX의 {{필드명}}, HWPX 이름 있는 누름틀과 DOCX 일반 텍스트 컨트롤 중 단일 글자 영역만 편집합니다. 잠금·서명·복잡한 개체는 원본에서 외부 검토하세요.").font(.callout)
            Button("사용이 허가된 빈 서식 등록…") {
                guard let url = choose() else { return }
                work {
                    let file = try store.ingest(url)
                    let result = try await AgencyTool.render(store.bytes(file), ext: file.ext)
                    if let current = draft.form, current.original.hash == file.hash, current.fields == result.names {
                        if current.slots != result.slots {
                            draft.form?.slots = result.slots
                            draft.form?.confirmed = false
                        }
                        message = "같은 원본입니다. 기존 연결과 입력값을 유지했습니다."
                        return
                    }
                    let fields = draft.fields
                    let mapping = Dictionary(uniqueKeysWithValues: result.names.map { ($0, fields[$0] == nil ? "" : $0) })
                    var form = AgencyForm(original: file, fields: result.names, mapping: mapping, slots: result.slots)
                    if let saved = archive.reusableForm(for: draft.recipient, matching: form) {
                        form.mapping = saved.mapping
                        form.confirmed = true
                    }
                    if draft.form != nil { replacement = form }
                    else { register(form) }
                }
            }.disabled(draft.recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .confirmationDialog("서식을 교체할까요?", isPresented: Binding(
                get: { replacement != nil }, set: { if !$0 { replacement = nil } }
            ), presenting: replacement) { form in
                Button("새 서식으로 교체", role: .destructive) { register(form) }
                Button("취소", role: .cancel) {}
            } message: { form in
                Text("\(form.original.name) · \(form.original.hash)\n기존 서식의 직접 입력값과 지침은 초기화됩니다. 수신처·본문·붙임과 확정한 제출본은 유지합니다.")
            }
            if let form = Binding($draft.form) {
                AgencyMapping(form: form, draft: $draft)
                Button("읽기 전용 원본 사본 저장…") { copyFile(form.wrappedValue.original) }
            }
        }
        Divider()
        Text("\(draft.recipient) 전용 붙임 · 목록 순으로 각 1부").font(.headline)
        Text("수신처를 바꾸려면 새 문서를 만드세요. 기밀 운용지침·다른 기관 자료를 함께 넣지 마세요.").font(.caption)
        ForEach(draft.attachments) { file in
            HStack {
                fileLabel(file)
                Spacer()
                Button("위로", systemImage: "arrow.up") { draft.moveAttachment(file, by: -1) }
                    .labelStyle(.iconOnly).disabled(file == draft.attachments.first)
                Button("아래로", systemImage: "arrow.down") { draft.moveAttachment(file, by: 1) }
                    .labelStyle(.iconOnly).disabled(file == draft.attachments.last)
                Button("이름 변경") { attachmentName = file.name; renaming = file }
                Button("제외") { draft.attachments.removeAll { $0.id == file.id }; draft.attachmentVersion = "" }
            }
        }
        .alert("붙임 이름 변경", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { file in
            TextField("붙임 파일명", text: $attachmentName)
            Button("변경") { perform { try draft.renameAttachment(file, to: attachmentName) } }
            Button("취소", role: .cancel) {}
        } message: { _ in
            Text("원본 파일은 유지합니다. 공문의 붙임 목록과 내보낼 파일명이 함께 바뀝니다.")
        }
        Button("붙임 선택…") {
            guard let url = choose() else { return }
            perform {
                let file = try store.ingest(url)
                try draft.checkFiles(draft.attachments + [file])
                draft.attachments.append(file)
                draft.attachmentVersion = ""
            }
        }.disabled(draft.recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if !draft.attachments.isEmpty { TextField("모든 붙임에서 대조한 판본 (본문과 일치해야 함)", text: $draft.attachmentVersion) }
    }

    private func register(_ form: AgencyForm) {
        draft.form = form
        draft.values = [:]
        message = form.confirmed ? "같은 수신처와 원본에서 승인한 연결만 가져왔습니다." : "원본의 편집 영역과 연결을 확인하세요."
    }

    private func checkEvidence() async throws {
        if let previous = draft.evidence {
            let current = try await AgencyTool.changes(project: project.url, draft: draft)
            guard current == previous else { throw AgencyError("기준·대상 판본이 변경됐습니다. 변경 근거를 다시 수집하세요.") }
        }
    }

    private var checklist: some View {
        Group {
            Text("\(draft.title) · \(draft.version)").font(.headline)
            Text(draft.body).textSelection(.enabled)
            Text("붙임: \(draft.list)").textSelection(.enabled)
            TextField("내부 검토자", text: $draft.reviewer)
            TextField("내부 의견·근거 (제출본 제외)", text: $draft.comment, axis: .vertical)
            Button("검토본 생성 및 Finder에서 보기…") {
                guard let folder = choose(folder: true) else { return }
                work {
                    try save()
                    try await checkEvidence()
                    let candidate = try await store.preview(draft)
                    let result = try store.export(candidate, into: folder, review: true)
                    review = (candidate, result)
                    inspected = false; clean = false
                    NSWorkspace.shared.activateFileViewerSelecting([result])
                    message = "검토본만 저장했습니다. 실제 대상 뷰어에서 원본과 비교하세요."
                }
            }
            if let folder = review?.folder, let review = review?.release, review.draft == draft {
                if let form = draft.form, let count = review.checkedParts {
                    Text("입력 영역 \(form.slots?.count ?? 0)곳 · 결과 구성 파일 \(count)개 대조 완료. 쪽 배치와 잘림은 뷰어 확인이 필요합니다.")
                    AgencyFormComparison(form: form, values: draft.mapped)
                    Button("대조할 원본 사본 저장…") { copyFile(form.original) }
                }
                ForEach(review.files) { file in fileLabel(file) }
                Toggle("대상 뷰어에서 입력값·잠금·표·글꼴을 원본과 대조했습니다. 쪽 잘림과 지침 충돌이 없습니다.", isOn: $inspected)
                Toggle("수신처·붙임 순서·부수·버전·끝 표시와 숨김 정보·개인정보·메타데이터를 확인했습니다.", isOn: $clean)
                Button("이 파일 그대로 제출본 확정") {
                    work {
                        try save()
                        try await checkEvidence()
                        try store.verifyReview(review, at: folder)
                        var next = archive
                        next.releases.append(review)
                        next.drafts.removeAll { $0.id == draft.id }
                        try store.save(&next)
                        archive = next
                        draft = next.drafts.first ?? AgencyDraft()
                        releaseID = review.id
                        page = "제출함"
                        message = "제출본을 고정했습니다. 아직 발송되지 않았습니다."
                    }
                }.disabled(!inspected || !clean)
            }
        }
    }

    @ViewBuilder private var inbox: some View {
        if archive.releases.isEmpty { Text("아직 확정한 제출본이 없습니다.") }
        else {
            Picker("제출본", selection: $releaseID) {
                ForEach(archive.releases.reversed()) { item in
                    Text("\(item.draft.recipient) · \(item.draft.title) · \(item.date.formatted()) · \(item.stage.rawValue)").tag(Optional(item.id))
                }
            }
            if let item = selected {
                Text("\(item.draft.version) · 내부 검토: \(item.draft.reviewer) · \(item.draft.form?.channel ?? "직접 제출")").textSelection(.enabled)
                ForEach(item.files) { file in fileLabel(file) }
                ManualDispatchStatus(release: item)
                HStack {
                    Button("제출본 저장…") {
                        guard let folder = choose(folder: true) else { return }
                        perform {
                            let result = try store.export(item, into: folder, review: false)
                            NSWorkspace.shared.activateFileViewerSelecting([result])
                            message = "파일만 저장했습니다. 외부 제출은 직접 진행하세요."
                        }
                    }
                    .disabled(item.stage == .uncertain)
                    Button("본문 복사") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.draft.body, forType: .string) }
                        .disabled(item.stage == .uncertain)
                    Button("개정본 열기") { perform { try save(); draft = item.revision(); page = "작성" } }
                        .disabled(item.stage == .uncertain)
                    Link("문서24 공식 안내", destination: URL(string: "https://docu.gdoc.go.kr/cmm/info/useinfoContent4.do")!)
                }
                Divider()
                Text("수동 확인 기록 · 공식 응답 자동 조회 없음").font(.headline)
                ForEach(item.history) { event in
                    Text("\(event.date.formatted()) · \(event.stage.rawValue) · \(event.note)").textSelection(.enabled)
                    if let due = event.deadline { Text("보완 기한 \(due.formatted())") }
                    if let receipt = event.proof { Button("증빙 저장: \(receipt.name)") { copyFile(receipt) } }
                }
                if !item.transitions.isEmpty {
                    TextField("제출 경로와 확인 근거·접수 번호 또는 반려 사유", text: $note, axis: .vertical)
                    HStack {
                        Button(proof?.name ?? "증빙 선택…") { if let url = choose() { perform { proof = try store.ingest(url) } } }
                        if proof != nil { Button("증빙 제외") { proof = nil } }
                        if item.transitions.contains(.rejected) { DatePicker("반려 시 보완 기한", selection: $deadline) }
                    }
                    HStack {
                        ForEach(item.transitions, id: \.self) { stage in
                            Button("\(stage.rawValue) 기록") { record(item, stage) }
                                .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
        }
    }

    private func record(_ item: AgencyRelease, _ stage: AgencyRelease.Stage) {
        perform {
            try save()
            var next = archive
            guard let index = next.releases.firstIndex(where: { $0.id == item.id }) else { return }
            if let proof { _ = try store.bytes(proof) }
            try next.releases[index].record(stage, note: note, proof: proof, deadline: stage == .rejected ? deadline : nil)
            if stage == .rejected { next.drafts.append(next.releases[index].revision()) }
            try store.save(&next)
            archive = next
            note = ""; proof = nil
            if stage == .rejected, let revision = next.drafts.last { draft = revision; page = "작성" }
            message = stage == .uncertain ? "재제출 보류 · 공식 채널에서 제출 내역을 먼저 확인하세요." : "사용자 확인 기록을 저장했습니다."
        }
    }

    private func fileLabel(_ file: AgencyFile) -> some View {
        VStack(alignment: .leading) {
            Text("\(file.name) · \(file.size) 바이트")
            Text("SHA-256 \(file.hash)").font(.caption.monospaced()).foregroundStyle(.secondary)
        }.textSelection(.enabled)
    }
    private func choose(folder: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folder
        panel.canChooseDirectories = folder
        panel.canCreateDirectories = folder
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func copyFile(_ file: AgencyFile) {
        guard let folder = choose(folder: true) else { return }
        perform {
            let target = folder.appendingPathComponent(file.name)
            try store.bytes(file).write(to: target, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: target.path)
            NSWorkspace.shared.activateFileViewerSelecting([target])
        }
    }
    private func save() throws {
        guard ready else { return }
        var next = archive
        if let index = next.drafts.firstIndex(where: { $0.id == draft.id }) {
            guard next.drafts[index] != draft else { return }
            next.drafts[index] = draft
        } else {
            guard draft != AgencyDraft(id: draft.id) else { return }
            next.drafts.append(draft)
        }
        try store.save(&next)
        archive = next
    }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { message = error.localizedDescription }
    }
    private func work(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do { try await action() } catch { message = error.localizedDescription }
        }
    }
}

private struct AgencyParagraph: View {
    @Binding var section: AgencySection
    var body: some View {
        GroupBox {
            VStack(alignment: .leading) {
                Text(section.id).font(.headline).textSelection(.enabled)
                if section.proposal != nil {
                    Text("직전 생성본").font(.caption.bold())
                    Text(section.generated.isEmpty ? "없음" : section.generated).textSelection(.enabled)
                    Text("현재 본문 · 직접 수정 가능").font(.caption.bold())
                } else if !section.generated.isEmpty {
                    DisclosureGroup("직전 생성본") { Text(section.generated).textSelection(.enabled) }
                }
                TextEditor(text: $section.text)
                    .font(.body).frame(minHeight: 100).accessibilityLabel(section.id)
                if let proposal = section.proposal {
                    Text("새 제안").font(.caption.bold())
                    Text(proposal.isEmpty ? "이번 비교에서 제외된 단락입니다. 본문에서 삭제할지 선택하세요." : proposal).textSelection(.enabled)
                    HStack {
                        Button("내 수정 유지") { section.resolve(useProposal: false) }
                        Button(proposal.isEmpty ? "본문에서 삭제" : "새 제안 적용") { section.resolve(useProposal: true) }
                    }
                } else { Toggle("이 단락 검토 완료", isOn: $section.reviewed) }
            }.padding(6)
        }
    }
}

private struct AgencyMapping: View {
    @Binding var form: AgencyForm
    @Binding var draft: AgencyDraft
    var body: some View {
        Group {
            Text("\(form.original.name) · \(form.original.hash)").font(.caption.monospaced()).textSelection(.enabled)
            TextField("원본 URL·기관·부서·사업·공고/별지 번호", text: $form.source)
            TextField("적용일·폐지일·공개 범위·적용 지침과 충돌 해소 근거", text: $form.rules)
            TextField("공식 제출 경로", text: $form.channel)
            HStack {
                TextField("허용 확장자 (쉼표 구분)", text: $form.extensions)
                Stepper("최대 \(form.maxMB) MB", value: $form.maxMB, in: 1...100)
            }
            if form.slots == nil {
                WBNotice("편집 영역을 확인하려면 같은 원본을 다시 등록하세요. 기존 입력값은 유지됩니다.", tint: .orange)
            }
            let fields = draft.fields
            let keys = fields.keys.sorted()
            ForEach(form.fields, id: \.self) { field in
                HStack {
                    Text(field).textSelection(.enabled)
                    Picker("연결", selection: Binding(get: { form.mapping[field] ?? "" }, set: { form.mapping[field] = $0 })) {
                        Text("직접 입력").tag("")
                        ForEach(keys, id: \.self) { Text($0) }
                    }.fixedSize()
                    if let key = form.mapping[field], !key.isEmpty { Text(fields[key] ?? "").textSelection(.enabled) }
                    else { TextField("필수", text: Binding(get: { draft.values[field] ?? "" }, set: { draft.values[field] = $0 }), axis: .vertical) }
                }
            }
            if form.slots != nil {
                AgencyFormComparison(form: form, values: draft.mapped)
                Toggle("원본 판본과 각 편집 영역의 연결을 확인했습니다.", isOn: $form.confirmed)
            }
        }
    }
}

private struct AgencyFormComparison: View {
    let form: AgencyForm
    let values: [String: String]

    var body: some View {
        DisclosureGroup("원본 영역과 입력값 대조") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(form.fields, id: \.self) { field in
                    Text(field).bold()
                    let slots = (form.slots ?? []).filter { $0.name == field }
                    ForEach(slots.indices, id: \.self) { index in
                        let slot = slots[index]
                        Text("\(slot.location) · \(slot.original.isEmpty ? "빈 영역" : slot.original)").font(.caption)
                    }
                    Text("입력 → \(values[field] ?? "")")
                }
            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
