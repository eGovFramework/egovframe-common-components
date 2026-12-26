import SwiftUI

struct KnowledgePanel: View {
    let section: Int
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let navigate: (Int) -> Void
    @ObservedObject private var library = KnowledgeStore.shared
    @ViewState private var basket = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section {
            if !library.error.isEmpty {
                WBNotice(library.error, symbol: "exclamationmark.triangle", tint: .orange)
                Button("다시 불러오기") { library.reload() }
            }
            HStack {
                if section == 2 || !library.enabled {
                    Toggle("지식관리 사용", isOn: Binding(get: { library.enabled }, set: library.enable))
                } else {
                    Label("연결 \(library.connected.count) / \(library.sources.count)", systemImage: "externaldrive")
                }
                Spacer()
                Button("북마크", systemImage: "book") { openWindow(id: "bookmarks") }
                ModelAccessButton()
                if library.enabled {
                    if !library.busy.isEmpty && section != 3 {
                        Button("작업 \(library.busy.count)개") { navigate(MenuGroup.knowledgeRoutes[3]) }
                    }
                    if !library.evidence.isEmpty {
                        Button("전문가 진단",systemImage:"checkmark.seal") { navigate(WorkPage.expert.rawValue) }
                    }
                    Button { basket = true } label: { Label("근거 바구니 \(library.evidence.count)", systemImage: "tray.full") }
                        .disabled(library.evidence.isEmpty)
                }
            }
            if section == 0 {
                PrincipleButton(store: store, projects: projects, label: "사례 비교", initial: .cases)
            }
        }
        .sheet(isPresented: $basket) {
            KnowledgeEvidencePanel(evidence: library.evidence, store: store, projects: projects,
                intent: library.searched?.intent ?? .question, feedback: library.feedback,
                validate: library.validate, remove: library.removeEvidence, navigate: navigate, linked: library.link)
        }
        .sheet(item: $library.preview) { hit in
            KnowledgeInspector(library: library, store: store, projects: projects, hit: hit, mark: library.mark(hit), navigate: navigate)
        }
        .onChange(of: library.evidence.isEmpty) { if library.evidence.isEmpty { basket = false } }
        if !library.enabled {
            WBNotice("검색·색인 작업과 예약을 중단했습니다. 원본과 이 Mac의 분류 기록은 그대로 남아 있습니다.")
        } else if library.sources.isEmpty && section != 2 {
            Section("첫 저장소 연결") {
                WBNotice("문서 폴더를 등록하면 모델 없이도 PDF, Markdown, 텍스트를 검색할 수 있습니다. 원본은 선택한 드라이브에 그대로 둡니다.")
                Button("저장소로 이동") { navigate(MenuGroup.knowledgeRoutes[2]) }.buttonStyle(.borderedProminent)
            }
        } else if section >= 2 {
            KnowledgeSources(library: library, jobs: section == 3)
        } else {
            KnowledgeSearch(library: library, store: store, projects: projects, browsing: section == 1,
                            filter: section == 1 ? $library.collectionFilter : $library.searchFilter).id(section)
        }
    }
}

private struct KnowledgeSearch: View {
    @ObservedObject var library: KnowledgeStore
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let browsing: Bool
    @Binding var filter: KnowledgeFilter
    @ViewState private var qmd = ""
    @ViewState private var qmdTask: Task<Void,Never>?
    @ViewState private var attempted = false

    private var groups: [[KnowledgeHit]] {
        let rows = library.sources.flatMap { library.results[$0.id] ?? [] }
        var indexes: [String: Int] = [:]
        var result: [[KnowledgeHit]] = []
        for hit in rows {
            let key = hit.text.isEmpty ? hit.id : "\(hit.sourceID):\(hit.revision):\(hit.offset)"
            if let i = indexes[key] { result[i].append(hit) }
            else { indexes[key] = result.count; result.append([hit]) }
        }
        return result
    }
    var body: some View {
        Section {
            HStack {
                if !browsing {
                    Picker("목적", selection: $filter.intent) {
                        ForEach(RetrievalIntent.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                }
                TextField("문서 검색", text: $filter.query, prompt: Text("파일명 또는 본문")).onSubmit(search)
                Button("검색", action: search).buttonStyle(.borderedProminent)
                Button("초기화") { filter = KnowledgeFilter(); search() }
            }
            if browsing { filters } else { DisclosureGroup("검색 범위와 필터") { filters } }
            if filter.intent != .find {
                Text("구절을 근거 바구니에 담아 \(filter.intent.rawValue)을 진행하세요. 검색은 생성 모델을 호출하지 않습니다.").font(.caption)
            }
            ForEach(library.sources) { source in
                if let status = library.retrievalStatus[source.id] { Text("\(source.name) · \(status)").font(.caption) }
                if source.usesHybrid, library.results[source.id] != nil,
                   let applied = library.searched, !applied.query.allSatisfy(\.isWhitespace) {
                    DisclosureGroup("\(source.name) · 검색 품질 평가") {
                        Text("검색 결과의 ‘정답으로 평가’ 또는 아래 무응답 기준으로 같은 판본을 세 번 검색합니다. 이번 연결 중 누적 · 생성 비용 없음.")
                        Button("정답 없는 질문으로 평가") { library.evaluate(source, expected: nil) }
                        if let report = library.evaluations[source.id] {
                            ForEach(RetrievalStage.allCases, id: \.self) { stage in
                                Text(report.summary(stage)).monospacedDigit()
                            }
                            Text("색인 \(ByteCountFormatter.string(fromByteCount: report.bytes, countStyle: .file)) · 앱 최대 메모리 \(ByteCountFormatter.string(fromByteCount: report.peakMemory, countStyle: .memory))")
                            Text("정확 ID·짧은 검색의 품질이나 지연이 개선되지 않으면 저장소 관리에서 이전 키워드 색인으로 복귀하세요.")
                        }
                    }.font(.caption)
                }
            }
            if let applied = library.searched {
                let labels = filterLabels(applied)
                if !labels.isEmpty {
                    HStack {
                        Text("적용 중 · \(labels.joined(separator: " · "))").font(.callout)
                        Spacer()
                        Button("필터 해제") { filter = KnowledgeFilter(query: filter.query); search() }
                    }
                }
                if applied != filter {
                    Text("변경한 조건은 검색하면 적용됩니다.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !filter.project.isEmpty && !filter.query.isEmpty {
                Button("선택한 프로젝트의 QMD 색인에서도 검색", action: findProject).disabled(qmdTask != nil)
            }
            if !qmd.isEmpty { LabeledContent("프로젝트 QMD") { Text(verbatim: qmd).textSelection(.enabled) } }
            if !library.searching.isEmpty || qmdTask != nil { ProgressView("검색 중…").controlSize(.small) }
            if library.connected.count < library.sources.count { WBNotice("연결이 끊겼거나 일시 정지한 저장소는 검색하지 않습니다.") }
        }
        .onAppear { search() }
        .onChange(of: filter) { qmdTask?.cancel(); qmdTask = nil; qmd = "" }
        .onDisappear { qmdTask?.cancel() }
        if browsing {
            let references = library.catalog.marks.filter { !$0.value.references.isEmpty }
            if !references.isEmpty {
                Section("연결된 작업의 원문") {
                    ForEach(references.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                        if let mark = references[id] {
                            ForEach(store.data.tasks.filter { mark.references[$0.id] != nil }) { task in
                                KnowledgeReferenceStatus(library: library, task: task, id: id, mark: mark)
                            }
                        }
                    }
                }
            }
        }
        let rows = groups
        Section(browsing ? "자료 보관함 · \(rows.count)건" : "검색 결과 · \(rows.count)건") {
            if attempted && rows.isEmpty && library.searching.isEmpty {
                WBNotice("일치하는 자료가 없습니다. 필터와 저장소의 색인 작업을 확인하세요.", symbol: "doc.text.magnifyingglass")
            }
            ForEach(rows, id: \.first?.id) { group in
                if let first = group.first {
                    row(first)
                    if group.count > 1 {
                        DisclosureGroup("같은 내용의 다른 원본 \(group.count - 1)개") {
                            ForEach(group.dropFirst()) { row($0) }
                        }
                    }
                }
            }
            ForEach(library.sources.filter { library.more.contains($0.id) }) { source in
                Button("\(source.name) 더 보기") { library.loadMore(source) }.disabled(library.searching.contains(source.id))
            }
        }
    }
    private func filterLabels(_ value: KnowledgeFilter) -> [String] {
        var labels: [String] = []
        if let id = value.source { labels.append(library.sources.first { $0.id == id }?.name ?? "이전 저장소") }
        if let scope = value.modelScope { labels.append(scope == .local ? "이 Mac 모델용" : "원격 승인 가능") }
        if !value.project.isEmpty { labels.append(projects.first { $0.path == value.project }?.name ?? "이전 프로젝트") }
        if let id = value.sprint { labels.append(store.data.sprints.first { $0.id == id }?.title ?? "이전 스프린트") }
        if !value.format.isEmpty { labels.append(value.format == "ocr" ? "이미지 OCR" : value.format.uppercased()) }
        if value.days > 0 { labels.append("최근 \(value.days)일") }
        if !value.collection.isEmpty { labels.append("컬렉션: \(value.collection)") }
        if !value.tag.isEmpty { labels.append("태그: \(value.tag)") }
        if value.favorite { labels.append("즐겨찾기만") }
        return labels
    }

    private func search() { attempted = true; library.search(filter) }
    private func findProject() {
        let input = filter
        qmd = ""
        qmdTask = Task {
            defer { if !Task.isCancelled { qmdTask = nil } }
            do {
                let text = try await KnowledgeProjectQuery.run(input.project, query: input.query)
                if !Task.isCancelled { qmd = text }
            } catch { if !Task.isCancelled { qmd = error.localizedDescription } }
        }
    }
    @ViewBuilder private var filters: some View {
        Picker("저장소", selection: $filter.source) {
            Text("전체 저장소").tag(UUID?.none)
            ForEach(library.sources) { Text($0.name).tag(Optional($0.id)) }
        }
        KnowledgeLinks(projects: projects, sprints: store.data.sprints, project: $filter.project, sprint: $filter.sprint, filtering: true)
        Picker("허용 범위", selection: $filter.modelScope) {
            Text("직접 열람 · 이 Mac").tag(KnowledgePolicy?.none)
            Text("이 Mac 모델용").tag(Optional(KnowledgePolicy.local))
            Text("원격 승인 가능한 자료만").tag(Optional(KnowledgePolicy.any))
        }
        Picker("파일 형식", selection: $filter.format) {
            Text("전체").tag(""); Text("PDF").tag("pdf"); Text("Markdown").tag("md"); Text("TXT").tag("txt")
            Text("DOCX").tag("docx"); Text("HWPX").tag("hwpx"); Text("PPTX").tag("pptx")
            Text("이미지 OCR").tag("ocr")
        }
        Picker("수정일", selection: $filter.days) {
            Text("전체 기간").tag(0)
            ForEach([7,30,90,365], id: \.self) { Text("최근 \($0)일").tag($0) }
        }
        Picker("컬렉션", selection: $filter.collection) {
            Text("전체").tag("")
            ForEach(Set(library.catalog.marks.values.map(\.collection)).subtracting([""]).sorted(), id: \.self) { Text($0).tag($0) }
        }
        TextField("전문 분야 · 저장소·문서 태그", text: $filter.tag).onSubmit(search)
        Toggle("즐겨찾기만", isOn: $filter.favorite)
        Button("필터 적용", action: search)
    }
    private func row(_ hit: KnowledgeHit) -> some View {
        let mark = library.mark(hit)
        let name = library.sources.first { $0.id == hit.sourceID }?.name ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { perform(hit) { _ in library.preview = hit } } label: {
                    Label(hit.relative, systemImage: "doc.text").lineLimit(2).truncationMode(.middle)
                }.buttonStyle(.link)
                Spacer()
                Button {
                    var next = mark
                    next.favorite.toggle()
                    library.setMark(hit, next)
                } label: { Image(systemName: mark.favorite ? "star.fill" : "star") }
                .accessibilityLabel(mark.favorite ? "즐겨찾기 해제" : "즐겨찾기에 추가")
            }
            if !hit.text.isEmpty { Text(verbatim: hit.text).lineLimit(3).textSelection(.enabled) }
            Text([name, hit.location, hit.modified.formatted(date: .abbreviated, time: .omitted), mark.collection, mark.tags].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("미리보기·분류") { perform(hit) { _ in library.preview = hit } }
                if let source = library.sources.first(where: { $0.id == hit.sourceID }), source.usesHybrid,
                   let applied = library.searched, !applied.query.allSatisfy(\.isWhitespace) {
                    Button("정답으로 평가") { library.evaluate(source, expected: hit) }
                }
                if !hit.text.isEmpty {
                    let added = library.evidence.contains { $0.id == hit.id }
                    Button(added ? "근거 빼기" : "근거 담기") {
                        if added { library.removeEvidence(hit.id) }
                        else { Task { do { try await library.addEvidence(hit) } catch { library.error = error.localizedDescription; search() } } }
                    }
                }
            }
        }.padding(.vertical, 4)
    }
    private func perform(_ hit: KnowledgeHit, action: @escaping (URL) -> Void) {
        Task {
            do { action(try await library.validatedURL(hit)) }
            catch { library.error = error.localizedDescription; search() }
        }
    }
}

private struct KnowledgeReferenceStatus: View {
    @ObservedObject var library: KnowledgeStore
    let task: SprintTask
    let id: UUID
    let mark: KnowledgeMark
    @ViewState private var status = ""
    var body: some View {
        let connected = library.connected[mark.sourceID] != nil
        HStack {
            Text(task.title).lineLimit(2)
            Spacer()
            if connected {
                Text(status).font(.caption)
                Button("원문 확인") {
                    guard let source = library.sources.first(where: { $0.id == mark.sourceID }) else { return }
                    status = "확인 중"
                    Task {
                        do {
                            let rows = try await KnowledgeIndex.search(source, query: "", limit: 1, documentIDs: [id])
                            guard let hit = rows.first else { status = "원문 없음 · 변경분 갱신 필요"; return }
                            guard hit.revision == mark.references[task.id] else { status = "변경됨"; return }
                            _ = try await library.validatedURL(hit)
                            status = "인용 판본 일치"
                            library.preview = hit
                        } catch { status = "원문 또는 접근 권한 확인 필요" }
                    }
                }
            } else { Text("이 Mac에서 저장소 연결 필요").font(.caption) }
        }
    }
}

private struct KnowledgeLinks: View {
    let projects: [Inventory.Project]
    let sprints: [Sprint]
    @Binding var project: String
    @Binding var sprint: UUID?
    let filtering: Bool
    var body: some View {
        Picker("프로젝트", selection: $project) {
            Text(filtering ? "전체" : "연결 안 함").tag("")
            ForEach(projects) { Text($0.name).tag($0.path) }
            if !project.isEmpty && !projects.contains(where: { $0.path == project }) { Text("이전 프로젝트").tag(project) }
        }
        Picker("스프린트", selection: $sprint) {
            Text(filtering ? "전체" : "연결 안 함").tag(UUID?.none)
            ForEach(sprints) { Text($0.title).tag(Optional($0.id)) }
            if let sprint, !sprints.contains(where: { $0.id == sprint }) { Text("이전 스프린트").tag(Optional(sprint)) }
        }
    }
}

private struct KnowledgeInspector: View {
    @ObservedObject var library: KnowledgeStore
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let hit: KnowledgeHit
    @ViewState var mark: KnowledgeMark
    let navigate: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var message = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(hit.relative).font(.headline).lineLimit(2)
            Form {
                Section(hit.location) {
                    if !hit.text.isEmpty {
                        Text(verbatim: hit.text).textSelection(.enabled)
                        PrincipleButton(store: store, projects: projects, label: "원리 후보", initial: .cases, seed: hit)
                    }
                    HStack {
                        Button("Finder에서 보기") { validate { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }
                        Button("출처 복사") { validate { _ in
                            let name = library.sources.first { $0.id == hit.sourceID }?.name ?? ""
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("\(name) · \(hit.relative) · \(hit.location) · \(hit.revision)", forType: .string)
                            message = "출처를 복사했습니다."
                        } }
                    }
                }
                Section("이 Mac의 분류") {
                    Toggle("즐겨찾기", isOn: $mark.favorite)
                    TextField("컬렉션", text: $mark.collection)
                    TextField("태그", text: $mark.tags)
                    TextField("메모", text: $mark.memo, axis: .vertical).lineLimit(3...8)
                    KnowledgeLinks(projects: projects, sprints: store.data.sprints, project: $mark.project, sprint: $mark.sprint, filtering: false)
                    ForEach(store.data.tasks.filter { mark.tasks.contains($0.id) }) { task in
                        Button("연결된 작업 · \(task.title)") {
                            store.selectedTask = task.id; store.selectedSprint = task.sprintID; store.section = .schedule
                            dismiss(); navigate(WorkPage.sprint.rawValue)
                        }
                    }
                }
            }.formStyle(.grouped)
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Text(message).font(.caption)
                Spacer()
                Button("분류 저장") { validate { _ in
                    if library.setMark(hit, mark) { dismiss(); library.repeatSearch() } else { message = library.error }
                } }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(minWidth: 510, idealWidth: 610, minHeight: 440, idealHeight: 580)
    }
    private func validate(_ action: @escaping (URL) -> Void) {
        Task {
            do { action(try await library.validatedURL(hit)) }
            catch { library.error = error.localizedDescription; dismiss(); library.repeatSearch() }
        }
    }
}

private struct KnowledgeProjectQuery: Decodable {
    let token: String?
    let message: String?
    nonisolated static func run(_ project: String, query: String) async throws -> String {
        let options = ["--tab", "index", "--folder", project, "--stdin"]
        func invoke(_ action: [String]) throws -> KnowledgeProjectQuery {
            let data = try queryData("studio", ["tokens"] + action + options, input: query)
            return try JSONDecoder().decode(Self.self, from: data)
        }
        let plan = try invoke(["plan", "qmd-search"])
        guard let token = plan.token else { throw KnowledgeIssue(plan.message ?? "프로젝트 문서 색인을 확인하세요.") }
        try Task.checkCancellation()
        let response = try invoke(["apply", "qmd-search", token])
        return response.message ?? "검색 결과가 없습니다."
    }
}
