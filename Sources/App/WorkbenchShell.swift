import SwiftUI

extension MenuGroup {
    var tint: Color {
        switch id {
        case 18: return .accentColor
        case WorkPage.expert.rawValue: return .green
        case WorkPage.knowledgeSearch.rawValue: return .teal
        case 8: return .orange
        case 2: return .blue
        case WorkPage.management.rawValue: return .secondary
        default: return .secondary
        }
    }

    static func context(_ route: Int, remote: Bool = false) -> String {
        if route == 15 || ProjectSection.contains(route) { return "프로젝트" }
        if let area = agentAreas.first(where: { $0.routes.contains(route) }) {
            let environment = remote ? WorkPage.remoteLLM : .macLLM
            return [owner(of: route).title, environment.title, agent.title, area.title].joined(separator: " → ")
        }
        return ToolArea.containing(route)?.title ?? owner(of: route).title
    }
}

// Persist only route IDs. Project favorites remain owned by Portfolio.
@MainActor final class WorkbenchPins: ObservableObject {
    private let defaults: UserDefaults
    private let key = "pinnedScreens"
    @Published private(set) var routes: [Int] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for id in defaults.array(forKey: key) as? [Int] ?? [] where pages.indices.contains(id) && id != 15 {
            if !routes.contains(id) { routes.append(id) }
        }
    }

    func toggle(_ id: Int) {
        guard pages.indices.contains(id), id != 15 else { return }
        if let index = routes.firstIndex(of: id) { routes.remove(at: index) }
        else { routes.append(id) }
        defaults.set(routes, forKey: key)
    }
}

struct WBPinButton: View {
    @ObservedObject var pins: WorkbenchPins
    let route: Int
    var body: some View {
        let pinned = pins.routes.contains(route)
        let label = pinned ? "사이드바에서 고정 해제" : "사이드바에 고정"
        Button { pins.toggle(route) } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(pinned ? Color.indigo : Color.secondary)
        .help(label).accessibilityLabel(pages[route] + " · " + label)
    }
}

private struct WBKeyCap: View {
    let keys: String
    var body: some View {
        Text(verbatim: keys).font(.caption.weight(.medium)).monospacedDigit()
            .padding(.horizontal, 5).frame(minWidth: 28, minHeight: 18)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
            .fixedSize().accessibilityHidden(true)
    }
}

private struct PeerConnectionButton: View {
    @ObservedObject var sync: PeerSync
    let open: () -> Void

    var body: some View {
        let counts = sync.connectionCounts
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    Text("WorkBench 연결 \(counts.total)대").fixedSize()
                    Text("WorkBench \(counts.total)대").fixedSize()
                    Text("연결 \(counts.total)대")
                }.fontWeight(.semibold)
                Text(counts.breakdown).font(.caption2).fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption).monospacedDigit().multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("WorkBench 기기와 공유 설정 열기 · 현재 연결 \(counts.total)대 · \(counts.breakdown)")
        .accessibilityLabel("WorkBench 기기 연결 설정")
        .accessibilityValue("연결 \(counts.total)대 · \(counts.breakdown)")
    }
}

struct WorkbenchSidebar: View {
    @ObservedObject var model: Model
    @ObservedObject var portfolio: Portfolio
    @ObservedObject var pins: WorkbenchPins
    let artwork: NSImage
    let open: (Int,String?) -> Void

    @Environment(\.colorScheme) private var scheme
    @AppStorage(WBDensity.storageKey) private var densityStored = WBDensity.standard.rawValue
    private var density: WBDensity { WBDensity(stored: densityStored) }
    // The split-view sidebar is a vibrant material. Use explicit contrast for custom rows.
    private var ink: Color { scheme == .dark ? .white : .black }
    @Environment(\.colorSchemeContrast) private var contrast
    private var secondaryInk: Color { ink.opacity(contrast == .increased ? 0.92 : 0.78) }

    private func section(_ name: String) -> some View {
        Text(name).font(.callout.weight(.semibold)).foregroundStyle(secondaryInk)
            .textCase(nil).accessibilityAddTraits(.isHeader)
    }

    // 고급 기능 OFF면 해당 그룹의 고급 라우트를 감춘다. 라우트가 모두 감춰지면 그룹도 감춘다.
    private func visibleGroups(_ groups:[MenuGroup], advanced:Bool) -> [MenuGroup] {
        advanced ? groups : groups.compactMap { group in
            let routes = group.routes.filter { !MenuGroup.hides($0) }
            guard !routes.isEmpty else { return nil }
            // 라벨을 라우트에 맞춰 다시 매핑한다(프로젝트 그룹은 프로젝트 서브섹션을 추가로 붙인다).
            var kept = group
            kept.routes = routes
            let source = routes.contains(18) ? group.destinations : group.routes.map { ($0, pages[$0]) }
            kept.labels = routes.map { route in
                source.first { $0.route == route }?.1 ?? pages[route]
            }
            return kept
        }
    }
    private func groups(_ items: [MenuGroup], selected: Int) -> some View {
        ForEach(items) { item in
            let active = item.id == selected
            let shortcut = item.shortcut.map { "⌘" + String($0) }
            let alerts = item.id == 8 ? model.attention.count : 0
            let title = alerts > 0 ? "\(item.title) · 확인 필요 \(alerts)건" : item.title
            HStack(spacing: 8) {
                Image(systemName: item.symbol).font(density.rowFont.weight(.medium))
                    .frame(width: 18).foregroundStyle(active ? Color.primary : item.tint)
                    .accessibilityHidden(true)
                Text(item.title).font(density.rowFont).fontWeight(active ? .semibold : .regular)
                    .lineLimit(1).layoutPriority(1)
                Spacer(minLength: 0)
                if alerts > 0 {
                    Text("\(alerts)").font(.callout.bold()).monospacedDigit()
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.orange.opacity(0.2), in: Capsule())
                } else if let shortcut {
                    WBKeyCap(keys: shortcut).foregroundStyle(active ? Color.primary : secondaryInk)
                }
            }
            .frame(minHeight: density.sidebarRow).contentShape(Rectangle()).tag(item.id)
            .help(title + (shortcut.map { " (\($0))" } ?? ""))
            .accessibilityElement(children: .ignore).accessibilityLabel(title)
            .accessibilityAddTraits(active ? .isSelected : [])
            .listRowSeparator(.hidden)
        }
    }

    private func pinnedLink(_ route: Int, selected: Bool) -> some View {
        let path = MenuGroup.context(route, remote: model.remoteLLM)
        let description = path + " → " + pages[route]
        return Button { model.navigate(route) } label: {
            HStack(spacing: 8) {
                Image(systemName: icons[route]).frame(width: 18).foregroundStyle(secondaryInk)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pages[route]).font(density.rowFont).lineLimit(1).truncationMode(.middle)
                    if MenuGroup.agent.routes.contains(route) {
                        Text(model.remoteLLM ? WorkPage.remoteLLM.title : WorkPage.macLLM.title)
                            .font(.caption).foregroundStyle(secondaryInk)
                    } else if let area = ToolArea.containing(route) {
                        Text(area.title).font(.caption).foregroundStyle(secondaryInk)
                    }
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").font(.caption.bold()) }
            }.frame(minHeight: density.pinnedRow).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(ink).help(description)
        .accessibilityLabel(description).accessibilityAddTraits(selected ? .isSelected : [])
        .listRowSeparator(.hidden).selectionDisabled()
        .contextMenu { Button("고정 해제") { pins.toggle(route) } }
    }

    private func projectLink(_ project: Inventory.Project, favorite: Bool) -> some View {
        Button { open(portfolio.startPage(project),project.path) } label: {
            HStack(spacing: 8) {
                Image(systemName: favorite ? "star.fill" : "clock").font(.caption)
                    .foregroundStyle(secondaryInk).frame(width: 18).accessibilityHidden(true)
                Text(verbatim: project.name).font(density.rowFont).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if project.path == model.projectPath {
                    Image(systemName:"checkmark").font(.caption).accessibilityLabel("현재 프로젝트")
                } else {
                    Text(project.scope).font(.caption).foregroundStyle(secondaryInk).fixedSize()
                }
            }.frame(minHeight: density.projectRow).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(ink).help(project.path)
            .listRowSeparator(.hidden).selectionDisabled()
            .contextMenu {
                Button(favorite ? "즐겨찾기 해제" : "즐겨찾기 추가") { portfolio.star(project) }
                Divider()
                ForEach(ProjectSection.routes, id: \.self) { route in
                    Button(pages[route], systemImage: icons[route]) { open(route,project.path) }
                }
            }
    }

    var body: some View {
        let selected = model.tab ?? Model.home
        let owner = selected == WorkPage.sprint.rawValue ? -1 : MenuGroup.sidebarID(selected)
        let starred = portfolio.starredProjects
        let recent = portfolio.recentProjects
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: artwork).resizable().frame(width: 34, height: 34).accessibilityHidden(true)
                Text("Maru WorkBench").font(.headline).lineLimit(1)
                Spacer(minLength: 0)
            }.foregroundStyle(ink).padding(.horizontal, 14).padding(.vertical, density == .dense ? 6 : 10)
            VStack(spacing: 4) {
                Button(action: model.showPalette) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").frame(width: 18)
                        Text("작업 검색")
                        Spacer(minLength: 0)
                        WBKeyCap(keys: "⌘K").foregroundStyle(secondaryInk)
                    }
                    .padding(.horizontal, 10).frame(height: density == .dense ? 30 : 34).contentShape(Rectangle())
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.separator))
                }.help("화면과 작업 검색 (⌘K)").accessibilityLabel("화면과 작업 검색")
                Button { model.navigate(WorkPage.sprint.rawValue) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: WorkPage.sprint.icon).frame(width: 18).foregroundStyle(.tint)
                        Text(WorkPage.sprint.title)
                        Spacer(minLength: 0)
                        WBKeyCap(keys: "⇧⌘S").foregroundStyle(secondaryInk)
                    }.padding(.horizontal, 10).frame(height: density == .dense ? 30 : 34).contentShape(Rectangle())
                        .background(Color.accentColor.opacity(selected == WorkPage.sprint.rawValue ? 0.17 : 0), in: RoundedRectangle(cornerRadius: 6))
                }.help("오늘의 일정과 메모 (⇧⌘S)").accessibilityLabel(WorkPage.sprint.title)
                    .accessibilityAddTraits(selected == WorkPage.sprint.rawValue ? .isSelected : [])
            }.buttonStyle(.plain).foregroundStyle(ink).padding(.horizontal, 12).padding(.bottom, 6)
            Divider()
            List(selection: Binding<Int?>(get: { owner == -1 ? nil : owner }, set: { id in
                if let id, id != selected { model.navigateMenu(id) }
            })) {
                Section { groups(visibleGroups(MenuGroup.workspaces, advanced: model.advanced), selected: owner) } header: { section("작업 공간") }
                Section { groups(visibleGroups(MenuGroup.machine, advanced: model.advanced), selected: owner) } header: { section("이 Mac") }
                if !pins.routes.isEmpty {
                    Section {
                        ForEach(pins.routes, id: \.self) { route in
                            pinnedLink(route, selected: route == selected)
                        }
                    } header: { section("고정한 화면") }
                }
                if !starred.isEmpty {
                    Section {
                        ForEach(starred) { project in projectLink(project, favorite: true) }
                    } header: { section("즐겨찾는 프로젝트") }
                }
                if !recent.isEmpty {
                    Section {
                        ForEach(recent) { project in projectLink(project, favorite: false) }
                    } header: { section("최근 프로젝트") }
                }
            }.listStyle(.inset).scrollContentBackground(.hidden)
            Divider()
            HStack(spacing: 2) {
                PeerConnectionButton(sync: .shared) {
                    model.peerTab = 0
                    model.navigate(WorkPage.peers.rawValue)
                }
                WBDensityMenu().foregroundStyle(secondaryInk)
                Button { model.navigate(WorkPage.setup.rawValue) } label: {
                    Label("초기 설정 마법사", systemImage: "slider.horizontal.3")
                        .labelStyle(.iconOnly).frame(width: 28, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).help("초기 설정 다시 열기")
                SettingsLink {
                    Label("설정…",systemImage:"gearshape").labelStyle(.iconOnly)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(secondaryInk).help("설정 (⌘,)")
            }.foregroundStyle(ink).padding(.leading, 12).padding(.trailing, 6).padding(.vertical, density == .dense ? 6 : 10)
        }.background(Color(nsColor: .windowBackgroundColor))
            .environment(\.wbDensity, density)
            .navigationSplitViewColumnWidth(min: 188, ideal: 218, max: 280)
    }
}

// 결과 한 건의 미리보기 요청. 시트가 열려 있는 동안에는 새 요청을 받지 않는다.
private struct RehearsalRequest: Identifiable, Equatable {
    let id = UUID()
    let route: Int
    let query: String
}

// 같은 검색어·영역·이동 기록이면 계산을 다시 하지 않는다. 방향키로 선택만 옮길 때 검색을 반복하지 않기 위한 것이다.
private final class SearchMemo {
    private var key: String?
    private var hits: [Int] = []
    private var notes: [Int: ActionNote]?

    func resolve(_ key: String, _ compute: () -> [Int]) -> [Int] {
        if self.key != key {
            hits = PerformanceMonitor.shared.timedSearch(compute)
            notes = nil
            self.key = key
        }
        return hits
    }

    func note(for route: Int, query: String) -> ActionNote? {
        guard !query.isEmpty else { return nil }
        if notes == nil { notes = ActionCatalog.notes(for: query) }
        return notes?[route]
    }

    func reset() { key = nil }
}

struct WorkbenchPalette: View {
    @EnvironmentObject private var sprint: SprintStore
    private func choose(_ route: Int) {
        if route == WorkPage.macPreferences.rawValue { MacPreferencesPanel.select(matching: model.command) }
        if route == WorkPage.sprint.rawValue { sprint.open(matching:model.command) }
        model.navigate(route)
    }
    @ObservedObject var model: Model
    @ObservedObject var pins: WorkbenchPins
    @FocusState private var focused: Bool
    @AppStorage(WBDensity.storageKey) private var densityStored = WBDensity.standard.rawValue
    @ViewState private var rehearsal: RehearsalRequest?
    @ViewState private var memo = SearchMemo()
    @ViewState private var indexRevision = 0
    private var density: WBDensity { WBDensity(stored: densityStored) }

    private var trimmedQuery: String { model.command.trimmingCharacters(in: .whitespacesAndNewlines) }

    // A registered shortcut can outlive the search that created it.
    private var results: [Int] {
        let key = [model.searchScope, model.command, String(model.previous.count),
                   String(model.tab ?? -1), String(indexRevision)].joined(separator: "\u{1F}")
        return memo.resolve(key) { model.searchRoutes }
    }

    private func selectedRoute(in hits: [Int]) -> Int? {
        hits.indices.contains(model.cursor) ? hits[model.cursor] : hits.first
    }

    // 미리보기는 명시적으로 누른 결과에만 연다. 이 단계에서는 어떤 것도 쓰거나 실행하지 않는다.
    private func preview(_ route: Int) {
        guard rehearsal == nil, pages.indices.contains(route) else { return }
        rehearsal = RehearsalRequest(route: route, query: trimmedQuery)
    }

    private func rebuildIndex() {
        ActionCatalog.rebuild()
        memo.reset()
        indexRevision += 1
        focused = true
    }

    private func result(_ route: Int, selected: Bool) -> some View {
        let owner = MenuGroup.owner(of: route)
        let context = MenuGroup.context(route, remote: model.remoteLLM)
        let path = ToolArea.containing(route) == nil ? context : owner.title + " → " + context
        let title = route == 15 ? "새 프로젝트" : pages[route]
        let note = memo.note(for: route, query: trimmedQuery)
        var spoken = title + " · " + path
        var tooltip = path + " → " + title
        if let note {
            spoken += " · " + note.summary
            tooltip += "\n" + note.evidence
        }
        return HStack(spacing: 8) {
            Button { choose(route) } label: {
                HStack(spacing: 11) {
                    WBIcon(icons[route], tint: owner.tint, size: density.iconSize)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        Text(path).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        if let note {
                            Label(note.title + " · " + note.summary, systemImage: note.kind.symbol)
                                .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                                .help(note.evidence)
                        }
                    }
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "return").accessibilityHidden(true) }
                }.frame(minHeight: density.resultRow).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(tooltip)
            .accessibilityLabel(spoken).accessibilityAddTraits(selected ? .isSelected : [])
            Button { preview(route) } label: {
                Image(systemName: "eye").frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help("변경 전후 미리보기 · 아무것도 저장하거나 실행하지 않습니다")
            .accessibilityLabel(title + " · 미리보기")
            if route != 15 { WBPinButton(pins: pins, route: route) }
        }
        .padding(.horizontal, 10).padding(.vertical, density.resultInset)
        .background(.indigo.opacity(selected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 9))
        .id(route)
    }

    var body: some View {
        let hits = results
        let target = selectedRoute(in: hits)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("화면, 도구 또는 작업 검색",text:$model.command)
                    .font(.title3).textFieldStyle(.plain).focused($focused)
                    .accessibilityHint("위아래 화살표로 선택하고 Return으로 열기. 명령 키와 Return으로 미리보기")
                    .onAppear { focused = true }
                    .onKeyPress(.upArrow) { model.moveCursor(-1); return .handled }
                    .onKeyPress(.downArrow) { model.moveCursor(1); return .handled }
                    .onKeyPress(.pageUp) { model.moveCursor(-7); return .handled }
                    .onKeyPress(.pageDown) { model.moveCursor(7); return .handled }
                    .onSubmit { if let current = selectedRoute(in: results) { choose(current) } }
                if !model.command.isEmpty {
                    Button("검색어 지우기",systemImage:"xmark.circle.fill") { model.command = ""; focused = true }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Picker("검색 영역",selection:$model.searchScope) {
                    Text("전체 영역").tag("")
                    ForEach(MenuGroup.scopes,id:\.self) { Text($0).tag($0) }
                }.labelsHidden().fixedSize().accessibilityLabel("검색 영역")
                    .onChange(of:model.searchScope) { _,_ in focused = true }
                Button("닫기") { model.palette = false }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 18).padding(.vertical, 14)
            Divider()
            if hits.isEmpty {
                ContentUnavailableView {
                    Label(trimmedQuery.isEmpty ? "일치하는 화면이 없습니다" : "‘\(trimmedQuery)’에 해당하는 화면이나 동작이 없습니다",
                          systemImage:"magnifyingglass")
                } description: {
                    Text("가까운 다른 화면을 추측해 보여 주지 않습니다. 도구 이름이나 ‘운영환경 백업’처럼 짧은 단어로 다시 검색하거나, 검색이 오래된 것 같으면 재구성하세요.")
                } actions: {
                    Button("검색 초기화") { model.showPalette(); focused = true }
                    Button("검색 재구성", systemImage: "arrow.triangle.2.circlepath", action: rebuildIndex)
                        .help(ActionCatalog.status)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 10) {
                    Text(model.searchScope.isEmpty && trimmedQuery.isEmpty ? "최근 화면 및 주요 작업" : "검색 결과")
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if ActionCatalog.isStale {
                        Label("검색 색인이 오래되었습니다", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    Button("검색 재구성", systemImage: "arrow.triangle.2.circlepath", action: rebuildIndex)
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                        .help("동작 사전을 다시 만듭니다 · " + ActionCatalog.status)
                        .accessibilityLabel("검색 재구성")
                    Button("선택 항목 미리보기", systemImage: "eye") {
                        if let current = selectedRoute(in: results) { preview(current) }
                    }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(target == nil)
                        .help("선택한 항목의 변경 전후 미리보기 (⌘↩) · 저장하거나 실행하지 않습니다")
                        .accessibilityLabel("선택 항목 미리보기")
                    Text("\(model.cursor + 1) / \(hits.count)").monospacedDigit()
                        .accessibilityLabel("총 \(hits.count)개 중 \(model.cursor + 1)번째")
                }.font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.vertical, 8)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(hits, id: \.self) { route in
                                result(route, selected: route == target)
                            }
                        }.padding(.horizontal, 10)
                    }.onChange(of: target) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    Text("↑↓ 선택"); Text("PgUp·PgDn 이동"); Text("↩ 열기"); Text("⌘↩ 미리보기"); Text("Esc 닫기"); Spacer()
                    Label("사이드바에 고정", systemImage: "pin")
                }
                HStack(spacing: 14) {
                    Text("↑↓ 선택"); Text("↩ 열기"); Text("⌘↩ 미리보기"); Text("Esc 닫기"); Spacer()
                }
            }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 10)
        }.frame(width: 560, height: 490).background(Color(nsColor:.windowBackgroundColor))
            .environment(\.wbDensity, density)
            .sheet(item: $rehearsal) { request in
                ActionRehearsal(route: request.route, query: request.query)
            }
            // 시트가 닫히면 입력란으로 돌아와 같은 결과 위치에서 계속한다.
            .onChange(of: rehearsal) { _, value in if value == nil { focused = true } }
    }
}
