import SwiftUI

extension MenuGroup {
    var tint: Color {
        switch id {
        case 18: return .indigo
        case 7: return .teal
        case 8: return .orange
        case 2: return .blue
        case WorkPage.management.rawValue: return .secondary
        default: return .purple
        }
    }

    static func context(_ route: Int) -> String {
        if route == 15 || ProjectSection.contains(route) { return "프로젝트" }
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
        Button(label, systemImage: pinned ? "pin.fill" : "pin") { pins.toggle(route) }
            .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(pinned ? Color.indigo : Color.secondary)
            .help(label).accessibilityLabel(pages[route] + " · " + label)
    }
}

struct WorkbenchSidebar: View {
    @ObservedObject var model: Model
    @ObservedObject var portfolio: Portfolio
    @ObservedObject var pins: WorkbenchPins
    let artwork: NSImage
    let open: (Int,String?) -> Void

    @Environment(\.colorScheme) private var scheme
    // The split-view sidebar is a vibrant material. Use explicit contrast for custom rows.
    private var ink: Color { scheme == .dark ? .white : .black }
    private var secondaryInk: Color { ink.opacity(0.68) }

    private func section(_ name: String) -> some View {
        Text(name).font(.caption.weight(.semibold)).foregroundStyle(secondaryInk).textCase(nil)
    }

    private func groups(_ items: ArraySlice<MenuGroup>) -> some View {
        ForEach(items.indices, id: \.self) { index in
            let item = items[index]
            HStack(spacing: 9) {
                Image(systemName: item.symbol).frame(width: 18).foregroundStyle(secondaryInk).accessibilityHidden(true)
                Text(item.title).lineLimit(1).foregroundStyle(ink)
                Spacer(minLength: 2)
                if item.id == 8 && !model.attention.isEmpty {
                    Text("\(model.attention.count)").font(.caption.bold()).monospacedDigit()
                        .accessibilityLabel("확인 필요 \(model.attention.count)건")
                } else {
                    Text("⌘\(index + 1)").font(.caption).foregroundStyle(secondaryInk).accessibilityHidden(true)
                }
            }.padding(.vertical, 4).tag(item.id).help(item.title + " (⌘\(index + 1))")
                .listRowSeparator(.hidden)
        }
    }

    private func projectLink(_ project: Inventory.Project, favorite: Bool) -> some View {
        Button { open(portfolio.startPage(project),project.path) } label: {
            HStack(spacing: 8) {
                Image(systemName: favorite ? "star.fill" : "clock").font(.caption)
                    .foregroundStyle(secondaryInk).frame(width: 18).accessibilityHidden(true)
                Text(verbatim: project.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if project.path == model.projectPath {
                    Image(systemName:"checkmark").font(.caption).accessibilityLabel("현재 프로젝트")
                } else {
                    Text(project.scope).font(.caption2).foregroundStyle(secondaryInk)
                }
            }.frame(minHeight: 24).contentShape(Rectangle())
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
        let selected = model.tab ?? 18
        let starred = portfolio.starredProjects
        let recent = portfolio.recentProjects
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: artwork).resizable().frame(width: 38, height: 38).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("MARU").font(.caption.bold()).tracking(1.5).foregroundStyle(secondaryInk)
                    Text("WorkBench").font(.title3.bold()).foregroundStyle(ink)
                }
                Spacer()
            }.padding(.horizontal, 14).padding(.vertical, 12)
            Button(action: model.showPalette) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                    Text("작업 검색"); Spacer(); Text("⌘K").font(.caption)
                }.padding(.horizontal, 10).frame(height: 31).contentShape(Rectangle())
                    .foregroundStyle(ink).background(ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).padding(.horizontal, 12).padding(.bottom, 6).help("화면과 작업 검색 (⌘K)")
            Button {
                model.navigate(WorkPage.sprint.rawValue)
            } label: {
                HStack {
                    Label("스프린트",systemImage:WorkPage.sprint.icon)
                    Spacer()
                    Text("⇧⌘S").font(.caption).foregroundStyle(secondaryInk)
                }.frame(height:27).padding(.horizontal,10).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal,12).help("오늘의 일정과 메모")
            List(selection: Binding<Int?>(get: { MenuGroup.owner(of: selected).id }, set: { id in
                if let id, id != selected { model.navigate(id) }
            })) {
                Section { groups(MenuGroup.all.prefix(4)) } header: { section("작업 공간") }
                Section { groups(MenuGroup.all.dropFirst(4)) } header: { section("이 Mac") }
                if !pins.routes.isEmpty {
                    Section {
                        ForEach(pins.routes, id: \.self) { route in
                            Button { model.navigate(route) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: icons[route]).frame(width: 18).foregroundStyle(secondaryInk)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(pages[route]).lineLimit(1).truncationMode(.middle)
                                        if let area = ToolArea.containing(route) {
                                            Text(area.title).font(.caption).foregroundStyle(secondaryInk)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    if route == selected { Image(systemName: "checkmark").font(.caption) }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(ink).help(MenuGroup.context(route) + " · " + pages[route])
                                .listRowSeparator(.hidden).selectionDisabled()
                                .contextMenu { Button("고정 해제") { pins.toggle(route) } }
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
            HStack(spacing: 8) {
                Button { model.navigate(1) } label: {
                    HStack(spacing: 8) {
                        if model.busy { ProgressView().controlSize(.small) }
                        else { Image(systemName: "desktopcomputer").foregroundStyle(.secondary) }
                        Text(model.summary).lineLimit(2).font(.caption).multilineTextAlignment(.leading)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help("시스템 보호 설정 · " + model.summary)
                SettingsLink { Label("설정…",systemImage:"gearshape") }.buttonStyle(.plain)
                    .labelStyle(.iconOnly).foregroundStyle(secondaryInk).help("설정 (⌘,)")
            }.foregroundStyle(ink).padding(14)
        }.foregroundStyle(ink).background(Color(nsColor: .windowBackgroundColor))
            .navigationSplitViewColumnWidth(min: 188, ideal: 218, max: 280)
    }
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

    var body: some View {
        let hits = model.searchRoutes
        let target = hits.indices.contains(model.cursor) ? hits[model.cursor] : hits.first
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("화면, 도구 또는 작업 검색",text:$model.command)
                    .font(.title3).textFieldStyle(.plain).focused($focused)
                    .onAppear { focused = true }
                    .onKeyPress(.upArrow) { model.moveCursor(-1); return .handled }
                    .onKeyPress(.downArrow) { model.moveCursor(1); return .handled }
                    .onKeyPress(.pageUp) { model.moveCursor(-7); return .handled }
                    .onKeyPress(.pageDown) { model.moveCursor(7); return .handled }
                    .onSubmit { if let target { choose(target) } }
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
            }.padding(18)
            Divider()
            if hits.isEmpty {
                ContentUnavailableView {
                    Label("일치하는 화면이 없습니다",systemImage:"magnifyingglass")
                } description: {
                    Text("도구 이름이나 ‘운영환경 백업’처럼 짧은 단어로 검색하세요.")
                } actions: {
                    Button("검색 초기화") { model.showPalette(); focused = true }
                }
            } else {
                Text(model.searchScope.isEmpty && model.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "최근 화면 및 주요 작업" : "검색 결과 \(hits.count)개")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 10)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(hits, id: \.self) { route in
                                HStack(spacing: 10) {
                                    Button { choose(route) } label: {
                                        HStack(spacing: 10) {
                                            WBIcon(icons[route], tint: MenuGroup.owner(of: route).tint, size: 28)
                                            if let area = ToolArea.containing(route) {
                                                Text(area.title).font(.callout.weight(.semibold))
                                                    .foregroundStyle(.indigo).padding(.horizontal,7).padding(.vertical,3)
                                                    .background(.indigo.opacity(0.1),in:Capsule()).fixedSize()
                                            }
                                            Text(route == 15 ? "새 프로젝트" : pages[route]).fontWeight(.medium)
                                                .lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                            Text(MenuGroup.owner(of:route).title).font(.callout).foregroundStyle(.secondary)
                                            if route == target { Image(systemName:"return").accessibilityHidden(true) }
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityAddTraits(route == target ? .isSelected : [])
                                    if route != 15 { WBPinButton(pins: pins, route: route) }
                                }.padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(Color.indigo.opacity(route == target ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 8))
                                    .id(route)
                            }
                        }.padding(.horizontal, 10)
                    }.onChange(of: target) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
            Divider()
            HStack(spacing: 16) {
                Text("↑↓ 선택"); Text("PgUp·PgDn 이동"); Text("↩ 열기"); Text("Esc 닫기"); Spacer()
                Label("사이드바에 고정", systemImage: "pin")
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 12)
        }.frame(width: 540, height: 450).background(Color(nsColor:.windowBackgroundColor))
    }
}
