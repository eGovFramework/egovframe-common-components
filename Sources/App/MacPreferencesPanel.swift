import SwiftUI

@MainActor struct MacPreferencesPanel: View {
    let navigate: (Int) -> Void
    @EnvironmentObject private var model: Model
    @ObservedObject private var store = MacPreferencesStore.shared
    @AppStorage("macPreferences.favorites") private var stars = ""
    @ViewState private var query = ""
    @ViewState private var filter = Filter.all
    @ViewState private var preview: ChangeSet?
    @ViewState private var preset = false
    @ViewState private var layout = false
    @ViewState private var restart: MacSetting?
    @ViewState private var narrow = false
    @ViewState private var historyID: UUID?

    private enum Filter: String, CaseIterable {
        case all = "전체", stars = "즐겨찾기", permissions = "권한 확인 필요", history = "변경 기록"
    }

    static func select(matching text: String) {
        if let setting = MacSetting.matching(text) { MacPreferencesStore.shared.focus(setting) }
    }

    private var favorites: Set<MacSetting> {
        Set(stars.split(separator: ",").compactMap { MacSetting(rawValue: String($0)) })
    }

    private func observation(_ id: MacSetting) -> SettingObservation {
        if let label = id.descriptor.report {
            guard model.error.isEmpty, let row = model.rows.first(where: { $0[0] == label }) else {
                return .init(value: model.busy ? "점검 중…" : "확인 불가", source: "시스템 보호 설정", state: .unknown)
            }
            return .init(value: row[1], source: "최근 보호 설정 보고서", state: row[1].contains("불가") ? .unknown : .known,
                         checked: store.observations[id]?.checked ?? Date())
        }
        return store.observations[id] ?? .init(value: "조회 중…", source: "macOS", state: .unknown)
    }

    private var visible: [MacSetting] {
        let stars = favorites
        return MacSetting.allCases.filter { id in
            guard id.matches(query) else { return false }
            switch filter {
            case .all, .history: return true
            case .stars: return stars.contains(id)
            case .permissions: return id.group == .permission && observation(id).state != .known
            }
        }
    }

    var body: some View {
        Section {
            HStack {
                TextField("설정 검색 · 확장자, 잠자기, 전체 디스크", text: $query)
                    .textFieldStyle(.roundedBorder).labelsHidden()
                Button("Dock·Finder…") { layout = true }
                    .sheet(isPresented: $layout) { DesktopLayoutPanel() }
                Button("개발 준비…") { preset = true }
                Button("다시 확인", systemImage: "arrow.clockwise") { refresh() }.labelStyle(.iconOnly)
            }
            Picker("보기", selection: $filter) {
                ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if let change = store.requestedReview {
                change.summary
                HStack {
                    Button("취소") { store.requestedReview = nil }
                    Button("변경 검토…") {
                        store.requestedReview = nil
                        guard change.validate(at: Date()) == nil,
                              (try? MacPreferencesSystem.shared.read(change.setting).get()) == change.before else {
                            store.notice = "기한 또는 설정이 바뀌었습니다. 다시 읽고 재검토하세요."
                            store.refresh()
                            return
                        }
                        preview = ChangeSet(changes: [change])
                    }
                }
            }
            if !store.notice.isEmpty {
                HStack(alignment: .top) {
                    Text(store.notice).textSelection(.enabled)
                    Spacer()
                    Button("닫기", systemImage: "xmark") { store.notice = "" }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            ForEach(MacSetting.allCases.filter { store.restart.contains($0) }) { id in
                HStack {
                    Text("\(id.descriptor.restart ?? "") 재시작 후 화면에 반영될 수 있습니다.")
                    Spacer()
                    Button("나중에") { store.restart.remove(id) }
                    Button("재시작…") { restart = id }
                }
            }
        } footer: {
            Text("이 Mac의 현재 사용자만 대상입니다. 시스템 설정에서 돌아오면 다시 확인합니다.")
        }
        .onAppear {
            store.refresh()
            if let id = store.requestedHistory {
                store.requestedHistory = nil
                historyID = id
                query = ""
                filter = .history
            }
        }
        .onChange(of: filter) { _, value in if value != .history { historyID = nil } }
        .onDisappear { store.requestedReview = nil }
        .onWorkbenchRefresh { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in store.refresh() }
        .onChange(of: store.focusRevision) { _, _ in filter = .all; query = "" }
        .sheet(item: $preview) { batch in MacChangePreview(batch: batch, apply: store.apply) }
        .sheet(isPresented: $preset) { MacPreset(store: store) }
        .confirmationDialog("\(restart?.descriptor.restart ?? "")을 다시 시작할까요?", isPresented: Binding(get: { restart != nil }, set: { if !$0 { restart = nil } }), titleVisibility: .visible, presenting: restart) { item in
            Button("재시작", role: .destructive) { store.restartApp(item) }
            Button("취소", role: .cancel) {}
        } message: { _ in Text("열린 창이 닫히거나 파일 작업이 중단될 수 있습니다. 작업을 먼저 마쳐 주세요.") }

        if filter == .history {
            if historyID != nil { Button("전체 변경 기록 보기") { historyID = nil } }
            MacChangeHistory(store: store, query: query, preview: $preview, selectedID: historyID)
        } else {
            let items = visible
            Section {
                if let selected = items.contains(store.selection) ? store.selection : items.first {
                    let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 22))
                    layout {
                        if !narrow {
                            ScrollViewReader { proxy in
                                ScrollView { catalog(items, selected).padding(.trailing, 8) }
                                    .frame(width: 218, height: 410)
                                    .onChange(of: selected, initial: true) { _, value in proxy.scrollTo(value) }
                            }
                        }
                        MacSettingDetail(id: selected, current: observation(selected), navigate: navigate, preview: $preview)
                            .id(selected).frame(maxWidth: .infinity, alignment: .leading)
                        if narrow { catalog(items, selected) }
                    }
                    .background(GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.size.width, initial: true) { _, value in narrow = value < 560 }
                    })
                } else {
                    ContentUnavailableView("표시할 항목이 없습니다", systemImage: "magnifyingglass", description: Text("검색어나 보기 조건을 바꿔 보세요."))
                }
            }
        }
    }

    private func refresh() {
        store.refresh()
        if store.selection.descriptor.report != nil { model.refresh() }
    }

    private func catalog(_ items: [MacSetting], _ selected: MacSetting) -> some View {
        let starred = favorites
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(MacSetting.Group.allCases, id: \.self) { group in
                let entries = items.filter { $0.group == group }
                if !entries.isEmpty {
                    Text(group.rawValue).font(.headline)
                    ForEach(entries) { id in
                        HStack(spacing: 6) {
                            Button { store.selection = id } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(id.descriptor.title).fontWeight(id == selected ? .semibold : .regular)
                                    let status = observation(id)
                                    Text(status.value).lineLimit(1).truncationMode(.middle).font(.caption)
                                        .foregroundStyle(status.state == .needsPermission ? Color.orange : Color.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(id == selected ? .isSelected : [])
                            Button {
                                var updated = favorites
                                if !updated.insert(id).inserted { updated.remove(id) }
                                stars = updated.map(\.rawValue).sorted().joined(separator: ",")
                            } label: { Image(systemName: starred.contains(id) ? "star.fill" : "star") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("\(id.descriptor.title) 즐겨찾기 \(starred.contains(id) ? "해제" : "추가")")
                        }.padding(5).background(Color.accentColor.opacity(selected == id ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
                            .id(id)
                    }
                }
            }
        }.frame(width: narrow ? nil : 205)
    }
}

private struct MacSettingDetail: View {
    let id: MacSetting
    let current: SettingObservation
    let navigate: (Int) -> Void
    @Binding var preview: ChangeSet?
    @ViewState private var end = Date().addingTimeInterval(3600)
    @ViewState private var failed = false

    var body: some View {
        let item = id.descriptor
        VStack(alignment: .leading, spacing: 12) {
            Text(item.title).font(.title3.bold())
            Text(current.value).font(.headline).textSelection(.enabled)
            if current.state == .managed { Label("관리자 관리", systemImage: "lock") }
            if current.state == .needsPermission { Label("권한 확인 필요", systemImage: "hand.raised") }
            Text("\(current.source) · \(current.checked.formatted(date: .omitted, time: .standard)) 조회").font(.caption).foregroundStyle(.secondary)
            Divider()
            Text(item.impact).fixedSize(horizontal: false, vertical: true)
            if let original = current.original, item.canWrite {
                switch original {
                case .flag(let flag):
                    HStack {
                        if flag != true { Button("켜기…") { propose(original, .flag(true)) } }
                        if flag != false { Button("끄기…") { propose(original, .flag(false)) } }
                    }
                    Text("변경 기록에서 원래 값으로 복원합니다. 원래 없던 키는 삭제합니다.")
                case .awake(nil):
                    DatePicker("종료 시각", selection: $end, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.compact)
                    Button("깨어 있기…") { propose(original, .awake(end)) }
                case .awake(.some): Button("지금 해제…") { propose(original, .awake(nil)) }
                }
            } else if item.pane != nil {
                Text("시스템 설정에서 직접 확인하세요. 변경 전 값을 기록해 두면 같은 메뉴에서 되돌릴 수 있습니다.").foregroundStyle(.secondary)
            }
            Text("macOS \(item.minimumOS) 이상 · \(item.verification)").font(.caption).foregroundStyle(.secondary)
            Divider()
            if let owner = item.owner { Button("\(pages[owner]) 열기") { navigate(owner) } }
            if let pane = item.pane {
                Button("시스템 설정 열기") {
                    guard let url = URL(string: "x-apple.systempreferences:" + pane) else { failed = true; return }
                    failed = !NSWorkspace.shared.open(url)
                }
                if failed { Text("열 수 없습니다. 아래 경로를 따라 이동하세요.").foregroundStyle(.orange) }
            }
            Text(item.path).textSelection(.enabled)
            Button("경로 복사", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path, forType: .string)
            }
        }
    }

    private func propose(_ before: MacValue, _ after: MacValue) {
        preview = ChangeSet(changes: [MacChange(setting: id, before: before, after: after)])
    }
}
