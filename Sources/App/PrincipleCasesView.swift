import AppKit
import SwiftUI

@MainActor struct PrincipleCasesView: View {
    @Binding var study: PrincipleStudy
    @ObservedObject var library: KnowledgeStore
    let unavailable: Set<UUID>
    var reviewTools = false

    private typealias Citation = PrincipleCases.Citation
    @ViewState private var query = ""
    @ViewState private var match = PrincipleCases.Match.counter
    @ViewState private var page: PrincipleCases.Page?
    @ViewState private var offset = 0
    @ViewState private var basket: [Citation] = []
    @ViewState private var confirmed: [UUID: Citation] = [:]
    @ViewState private var replacing: UUID?
    @ViewState private var preview: KnowledgeEvidence?
    @ViewState private var previewScope: KnowledgeFilter?
    @ViewState private var request: Task<Void, Never>?
    @ViewState private var notice = ""
    @ViewState private var generation = 0
    @ViewState private var checking = false
    @Environment(\.scenePhase) private var phase

    private var scope: KnowledgeFilter { library.searched ?? library.searchFilter }
    private struct Validation: Equatable {
        let generation: Int
        let ids: [UUID]
        let unavailable: Set<UUID>
    }

    var body: some View {
        ScrollViewReader { reader in
            content.onChange(of: preview?.id) {
                if preview != nil { reader.scrollTo("excerpt", anchor: .top) }
            }
            .onChange(of: replacing) {
                if replacing != nil { reader.scrollTo("discovery", anchor: .top) }
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                discovery.id("discovery")
                if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
                if let preview { excerpt(preview).id("excerpt") }
                Divider()
                HStack {
                    Text("사례 비교").font(.headline)
                    if checking { ProgressView("원문 확인 중").controlSize(.small) }
                    Spacer()
                    Button("원문 다시 확인") { invalidate() }
                }
                if study.cases.isEmpty {
                    Text("바구니나 검색 결과에서 근거를 추가하세요. 성공·실패·변화 없음 사례와 같은 조건의 대조군이 필요합니다.")
                        .foregroundStyle(.secondary)
                } else { matrix }
                if reviewTools && !study.cases.isEmpty { Divider(); adjustments }
            }.padding().frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { query = scope.query }
        .onChange(of: scope) { invalidate(); query = scope.query }
        .onChange(of: library.catalog) { invalidate() }
        .onChange(of: library.connected) { invalidate() }
        .onChange(of: library.evidence) { invalidate() }
        // The store drops results on every filesystem notification, even
        // when that source had no integrated-search results to begin with.
        .onReceive(library.$results.dropFirst()) { _ in invalidate() }
        .onChange(of: phase) { invalidate() }
        .onChange(of: unavailable) {
            cancel(); preview = nil
            for id in unavailable { confirmed[id] = nil }
        }
        .onChange(of: study.id) { invalidate(); replacing = nil }
        .onDisappear { invalidate() }
        .task(id: Validation(generation: generation, ids: study.cases.map(\.id), unavailable: unavailable)) {
            await validate()
        }
    }

    private var discovery: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("근거 바구니 · 반례 찾기").font(.headline)
                Spacer()
                if request != nil {
                    ProgressView().controlSize(.small)
                    Button("취소") { cancel() }
                }
            }
            Text("통합 검색 범위 안에서 등록 색인의 본문만 대조합니다. 결과 단어는 후보를 찾는 단서이며 판정은 직접 기록하세요.")
                .font(.callout).foregroundStyle(.secondary)
            if replacing != nil {
                HStack {
                    Text("교체하면 이전 메모와 지지·반박 연결은 지워집니다.")
                    Button("교체 취소") { cancel(); replacing = nil }
                }
            }
            if basket.isEmpty && !checking { Text("현재 범위에서 확인된 바구니 근거가 없습니다.").font(.caption) }
            ForEach(basket) { citation in candidate(citation, fromBasket: true) }
            HStack {
                TextField("비교 주제어", text: $query, prompt: Text("예: 처리량"))
                    .onSubmit { search(0) }
                Picker("결과 단서", selection: $match) {
                    ForEach(PrincipleCases.Match.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Button("반례 찾기") { match = .counter; search(0, for: .counter) }
                Button("검색") { search(0) }
            }
            .onChange(of: query) { cancel(); page = nil; preview = nil }
            .onChange(of: match) { page = nil; preview = nil }
            if let page {
                ForEach(page.citations) { citation in candidate(citation, fromBasket: false) }
                if page.citations.isEmpty {
                    Text("이 범위에서 맞는 구절을 찾지 못했습니다. 반례가 없다는 뜻은 아닙니다. 주제어를 줄이거나 전체 본문에서 찾아보세요.")
                }
                if page.skipped { Text("철회·정정 또는 원문 미확인 구절은 제외했습니다.").font(.caption) }
                if offset > 0 || page.more {
                    HStack {
                        Button("이전 구절") { search(offset - 20) }.disabled(offset == 0)
                        Button("다음 구절") { search(offset + 20) }.disabled(!page.more)
                    }
                }
            }
        }
    }

    private func candidate(_ citation: Citation, fromBasket: Bool) -> some View {
        let selected = study.cases.contains { $0.reference == citation.reference && $0.id != replacing }
        return HStack(alignment: .top) {
            Text(verbatim: citation.label).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("원문 대조") { open(citation, scoped: true) }
            Button(selected ? "선택됨" : replacing == nil ? "사례 추가" : "교체") {
                let target = replacing
                perform {
                    let item = try await PrincipleCases.resolve(citation.reference, policy: citation.policy, in: library, filter: scope)
                    guard !fromBasket || library.evidence.contains(item) else { throw KnowledgeIssue("근거 바구니를 다시 확인하세요.") }
                    try PrincipleCases.select(item, replacing: target, in: &study)
                    replacing = nil
                    preview = nil
                }
            }.disabled(selected || request != nil)
        }
    }

    private func excerpt(_ item: KnowledgeEvidence) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: item.citation).font(.headline)
                Text(verbatim: item.hit.revision).font(.caption.monospaced())
                Text(RetrievalReview(item).summary).foregroundStyle(.secondary)
                Text(verbatim: item.hit.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack {
                    Button("Finder에서 원문 보기") {
                        perform {
                            let current = try await PrincipleCases.resolve(ExpertReference(item), policy: item.policy, in: library, filter: previewScope)
                            let url = try await library.validatedURL(current.hit)
                            try Task.checkCancellation()
                            if let filter = previewScope, let source = library.sources.first(where: { $0.id == current.hit.sourceID }) {
                                try library.authorize(source, filter: filter)
                            }
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                    Button("대조 닫기") { cancel(); preview = nil }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var matrix: some View {
        let visible = study.cases.filter { confirmed[$0.id] != nil && !unavailable.contains($0.id) }
        let groups = PrincipleCases.groups(visible)
        return VStack(alignment: .leading, spacing: 8) {
            Text("각 열의 메모는 해당 열의 원문 위치와 관측일에 연결됩니다. 같은 문서·복사본은 한 계보입니다. 재인용은 같은 원출처를 지정하세요.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Text("출처 · 판본").font(.headline)
                        ForEach($study.cases) { $item in
                            header($item).frame(width: 254, alignment: .leading)
                        }
                    }
                    row("계보") { item in lineage(item, visible: visible, groups: groups) }
                    row("관측일") { item in
                        DatePicker("관측일", selection: item.observed, displayedComponents: .date).labelsHidden()
                    }
                    row("근거 구분") { item in
                        Picker("근거 구분", selection: item.basis) {
                            ForEach(PrincipleBasis.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden()
                    }
                    row("결과 구분") { item in
                        Picker("결과 구분", selection: item.outcome) {
                            ForEach(PrincipleOutcome.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden()
                    }
                    memo("관측 조건", \.conditions)
                    memo("단계별 행동", \.action)
                    memo("결과 · 단위", \.result)
                    memo("비교 대상", \.comparison)
                    memo("실패·교란 요인", \.confounders)
                }.padding(.bottom, 10)
            }
        }
    }

    // 원문·권한을 방금 다시 확인한 사례만 보여 준다. 확인 전이거나 회수된 사례는 파생 내용을 모두 숨긴다.
    private var adjustments: some View {
        let ready = Set(study.cases.map(\.id)).filter { confirmed[$0] != nil && !unavailable.contains($0) }
        let labels = confirmed.filter { ready.contains($0.key) }.mapValues(\.label)
        return VStack(alignment: .leading, spacing: 18) {
            PrincipleReconcileView(study: $study, library: library, visible: ready, labels: labels, checking: checking)
            Divider()
            PrincipleSuggestionView(study: $study, library: library, visible: ready, labels: labels, checking: checking)
        }
    }

    private func header(_ item: Binding<PrincipleCase>) -> some View {
        let id = item.wrappedValue.id
        return VStack(alignment: .leading, spacing: 6) {
            if let citation = confirmed[id], !unavailable.contains(id) {
                Text(verbatim: citation.label).fixedSize(horizontal: false, vertical: true)
                Text(citation.policy.rawValue).font(.caption)
                Button("원문 대조") { open(citation, scoped: false) }
            } else {
                Text("원문 미확인 · 메모 숨김").foregroundStyle(.secondary)
                Button(replacing == id ? "교체할 근거 선택 중" : "다시 선택") { cancel(); replacing = id }
            }
            HStack {
                Toggle(item.wrappedValue.included ? "포함" : "제외", isOn: item.included)
                Spacer()
                Button("제거", role: .destructive) {
                    cancel(); preview = nil
                    if replacing == id { replacing = nil }
                    PrincipleCases.remove(id, from: &study)
                }
            }
        }
    }

    private func lineage(_ item: Binding<PrincipleCase>, visible: [PrincipleCase], groups: [[PrincipleCase]]) -> some View {
        let value = item.wrappedValue
        let group = groups.firstIndex { $0.contains(where: { $0.id == value.id }) } ?? 0
        let own = value.reference.documentID.uuidString
        return Menu("계보 \(group + 1) · " + (value.lineage == own ? "원문" : "재인용")) {
            Button("이 문서 기준") { item.lineage.wrappedValue = own }
            ForEach(visible) { other in
                if other.id != value.id, let citation = confirmed[other.id] {
                    Button(citation.label) { item.lineage.wrappedValue = other.lineage }
                }
            }
        }
    }

    private func row<Cell: View>(_ label: String, @ViewBuilder cell: @escaping (Binding<PrincipleCase>) -> Cell) -> some View {
        GridRow {
            Text(label).font(.callout)
            ForEach($study.cases) { $item in
                if confirmed[item.id] != nil && !unavailable.contains(item.id) {
                    cell($item).frame(width: 254, alignment: .leading).opacity(item.included ? 1 : 0.7)
                } else { Text("—").foregroundStyle(.secondary) }
            }
        }
    }

    private func memo(_ label: String, _ key: WritableKeyPath<PrincipleCase, String>) -> some View {
        row(label) { item in
            TextField("사용자 메모 · " + label, text: item[dynamicMember: key], axis: .vertical)
                .lineLimit(1...5).textFieldStyle(.roundedBorder)
        }
    }

    private func cancel() { request?.cancel(); request = nil }

    private func invalidate() {
        cancel(); preview = nil; page = nil; confirmed = [:]; basket = []; notice = ""
        generation += 1
    }

    private func validate() async {
        guard phase != .background else { return }
        checking = true
        defer { if !Task.isCancelled { checking = false } }
        var valid: [UUID: Citation] = [:]
        for item in study.cases where !unavailable.contains(item.id) {
            if let current = try? await PrincipleCases.resolve(item.reference, policy: item.policy, in: library) {
                valid[item.id] = Citation(current)
            }
            if Task.isCancelled { return }
        }
        confirmed = valid
        var choices: [Citation] = []
        for item in library.evidence {
            if let current = try? await PrincipleCases.resolve(ExpertReference(item), policy: item.policy, in: library, filter: scope),
               current == item { choices.append(Citation(current)) }
            if Task.isCancelled { return }
        }
        basket = choices
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        cancel(); notice = ""
        request = Task {
            defer { if !Task.isCancelled { request = nil } }
            do { try await action() }
            catch {
                guard !Task.isCancelled else { return }
                preview = nil; page = nil; confirmed = [:]; basket = []
                generation += 1
                notice = "검색어·권한과 원문 판본을 확인한 뒤 다시 선택하세요."
            }
        }
    }

    private func search(_ start: Int, for requested: PrincipleCases.Match? = nil) {
        page = nil; preview = nil
        var filter = scope
        filter.query = query
        let mode = requested ?? match
        perform {
            let result = try await PrincipleCases.search(in: library, filter: filter, match: mode, offset: start)
            try Task.checkCancellation()
            guard match == mode else { return }
            offset = start; page = result
        }
    }

    private func open(_ citation: Citation, scoped: Bool) {
        preview = nil
        perform {
            let filter = scoped ? scope : nil
            let current = try await PrincipleCases.resolve(citation.reference, policy: citation.policy, in: library, filter: filter)
            previewScope = filter
            preview = current
        }
    }
}
