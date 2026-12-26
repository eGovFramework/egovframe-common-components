import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct BookmarkWorkspace: View {
    @ViewState private var library = BookmarkLibrary()
    @ViewState private var profileID: UUID?
    @ViewState private var folderID: UUID?
    @ViewState private var selected: Set<UUID> = []
    @ViewState private var query = ""
    @ViewState private var reveal = false
    @ViewState private var duplicates = false
    @ViewState private var empty = false
    @ViewState private var grouped = false
    @ViewState private var status = "브라우저와 별개인 로컬 사본입니다. 자동 동기화는 꺼져 있습니다."
    @ViewState private var message = ""
    @ViewState private var draft: BookmarkDraft?
    @ViewState private var review: BookmarkReview?
    private struct RestoreRequest: Identifiable {
        let id = UUID()
        let files: [URL]
    }
    @ViewState private var restoreRequest: RestoreRequest?
    @ViewState private var editing: BookmarkEdit?
    private let disk = BookmarkDisk()
    private var profile: BookmarkProfile? { library.profiles.first { $0.id == profileID } }
    private var link: BookmarkLink? { library.links.first { $0.left == profileID || $0.right == profileID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            toolbar
            HSplitView {
                sidebar.frame(minWidth: 190, idealWidth: 235)
                results.frame(minWidth: 340)
                ScrollView { inspector.padding(10) }.frame(minWidth: 230, idealWidth: 290)
            }
            Text(status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .padding().frame(minWidth: 850, minHeight: 480)
        .onAppear { load() }
        .alert("북마크", isPresented: Binding(get: { !message.isEmpty }, set: { if !$0 { message = "" } })) { Button("확인") {} } message: { Text(message) }
        .sheet(item: $draft) { item in
            BookmarkImportPanel(draft: item) { value in
                try save { try $0.put(value) }
                choose(value.id); status = "\(value.label) · \(value.entries.count)개 로컬 사본 저장 · 브라우저와 일치 여부는 별도 확인"
            }
        }
        .sheet(item: $review) { item in
            BookmarkReviewPanel(review: item) { value, deletion in
                try save { try value.apply(to: &$0, allowDeletion: deletion) }
                selected = []; folderID = nil
                if value.refreshing {
                    status = "확장과 다시 비교했습니다. 남은 로컬 변경은 새 반영 파일로 내보내세요."
                } else {
                    status = "선택한 변경을 로컬 사본에 반영했습니다. 양쪽 브라우저에서 각각 반영 후 다시 읽으세요."
                }
            }
        }
        .sheet(item: $editing) { item in
            BookmarkEditPanel(edit: item) { value in
                try save { try $0.put(value) }; choose(value.id)
            }
        }
        .sheet(item: $restoreRequest) { request in
            BookmarkRestorePanel(files: request.files, disk: disk) { saved, id in
                try save { try $0.restore(saved, item: id) }
                choose(saved.id); status = "로컬 사본 복원 · 연결은 일시 중지했습니다. 다시 비교하세요."
            }
        }
    }

    private var toolbar: some View {
        HStack {
            Button("가져오기…", systemImage: "square.and.arrow.down") { open() }
            Menu("내보내기") {
                Button("선택 폴더 HTML…") { if let profile { export(profile, patch: false) } }
                Button("확장 반영 파일 · 승인 범위 전체…") { if let profile { export(profile, patch: true) } }
                    .disabled(profile?.source == nil || profile?.writable != true || profile?.pendingPatch != nil || folderID != nil)
            }.fixedSize().disabled(profile == nil)
            Menu("브라우저 확장") {
                Button("Chromium 시험용 확장 저장…") { extensionFiles(false) }
                Button("Firefox 시험용 확장 저장…") { extensionFiles(true) }
                Button("선택한 확장 폴더 다시 읽기…") { open(profile) }.disabled(profile?.source == nil)
            }.fixedSize()
            Button("백업·복원…") {
                perform {
                    let files = FileManager.default.fileExists(atPath: disk.directory.path) ? try disk.backups() : []
                    restoreRequest = RestoreRequest(files: files)
                }
            }
            if library.beforeRestore != nil {
                Button("복원 취소") {
                    guard confirm("방금 복원한 로컬 사본과 연결을 복원 직전 상태로 되돌립니다. 브라우저는 변경하지 않습니다.") else { return }
                    perform { library = try disk.undoRestore(library); choose(nil); status = "복원 직전 상태로 되돌렸습니다." }
                }
            }
            Button("다시 읽기", systemImage: "arrow.clockwise") { load() }.labelStyle(.iconOnly)
            Spacer()
            TextField("제목·주소·폴더·태그", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 270)
                .onChange(of: query) { selected = [] }
        }
    }

    private var sidebar: some View {
        List {
            Button("모든 프로필", systemImage: "books.vertical") { choose(nil) }.buttonStyle(.plain)
            ForEach(library.profiles) { p in
                Section {
                    Button { choose(p.id) } label: {
                        Label(p.label, systemImage: p.writable ? "folder" : "lock")
                            .foregroundStyle(p.id == profileID && folderID == nil ? Color.accentColor : .primary)
                    }.buttonStyle(.plain)
                    if p.id == profileID {
                        let nodes = BookmarkFolder.tree(p)
                        OutlineGroup(nodes, children: \.children) { node in
                            Button { choose(p.id, node.id) } label: {
                                Label(node.name, systemImage: "folder").foregroundStyle(node.id == folderID ? Color.accentColor : .primary)
                            }.buttonStyle(.plain)
                        }
                    }
                } header: { Text("\(p.work ? "업무" : "개인") · \(p.pendingPatch != nil ? "반영 확인 대기" : p.source == nil ? "수동 교환" : "확장 사본")") }
            }
        }.listStyle(.sidebar)
    }

    private struct Row: Identifiable {
        var profile: BookmarkProfile
        var item: BookmarkEntry
        var path: String
        var id: UUID { item.id }
    }

    private var rows: [Row] {
        var result: [Row] = [], addresses = Set<String>()
        let counts = duplicates ? Dictionary(grouping: library.profiles.flatMap { $0.entries.compactMap(\.address) }, by: { $0 }).mapValues(\.count) : [:]
        for p in library.profiles where profileID == nil || p.id == profileID {
            let paths = p.paths(), parents = Set(p.entries.compactMap(\.parent))
            for item in p.ordered(under: folderID) {
                if !reveal && item.sensitive { continue }
                if empty && (!item.folder || parents.contains(item.id)) { continue }
                if duplicates && (counts[item.address ?? ""] ?? 0) < 2 { continue }
                let path = item.parent.flatMap { paths[$0] } ?? p.scope
                if !query.isEmpty && ![item.title, item.address ?? "", item.tags, path, p.label].contains(where: { $0.localizedStandardContains(query) }) { continue }
                if grouped, let url = item.address, !addresses.insert(url).inserted { continue }
                result.append(Row(profile: p, item: item, path: path))
            }
        }
        return result
    }

    private var results: some View {
        VStack(alignment: .leading) {
            HStack {
                Toggle("중복 후보", isOn: $duplicates); Toggle("하나로 보기", isOn: $grouped); Toggle("빈 폴더", isOn: $empty)
            }.toggleStyle(.button).controlSize(.small)
            Toggle("민감 주소 표시 · 검색 포함", isOn: $reveal).onChange(of: reveal) { selected = [] }
            let visible = rows
            List(visible, selection: $selected) { row in
                VStack(alignment: .leading, spacing: 3) {
                    Label(row.item.title, systemImage: row.item.folder ? "folder" : "bookmark").lineLimit(1)
                    Text([row.item.address.flatMap { URL(string: $0)?.host }, row.profile.label, row.path, row.profile.writable ? "편집 사본" : "읽기 전용"].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }.tag(row.id)
            }.overlay {
                if visible.isEmpty { ContentUnavailableView(library.profiles.isEmpty ? "HTML 또는 확장 파일을 가져오세요" : "표시할 항목 없음", systemImage: "bookmark") }
            }
            .onChange(of: duplicates) { selected = [] }.onChange(of: grouped) { selected = [] }.onChange(of: empty) { selected = [] }
            Text("\(visible.count)개 · \(selected.count)개 선택").font(.caption)
        }.padding(.horizontal, 8)
    }

    @ViewBuilder private var inspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let p = profile {
                Text(p.label).font(.headline)
                Text("\(p.captured.formatted()) 사본 · \(p.once ? "한 번 가져오기" : p.writable ? "로컬 편집 허용" : "통합 조회만")").font(.caption)
                if p.source != nil {
                    if p.pendingPatch != nil {
                        Label("반영 확인 대기", systemImage: "clock")
                        Text("중단되었거나 파일 저장에 실패해도 같은 파일을 반복 적용하지 마세요. 확장에서 현재 폴더를 다시 저장한 뒤 비교하세요.").font(.callout)
                    }
                    Button("확장 결과·현재 폴더 비교…") { open(p) }
                }
                Button(p.writable ? "읽기 전용으로 전환" : "로컬 편집 허용") {
                    perform { try save { var value = p; value.writable.toggle(); try $0.put(value) } }
                }.disabled(link != nil || p.pendingPatch != nil)
                HStack {
                    Button("정리…") { editing = BookmarkEdit(profile: p, ids: selected, parent: folderID) }.disabled(!p.writable || selected.isEmpty)
                    Button("추가…") { editing = BookmarkEdit(profile: p, ids: [], parent: folderID) }.disabled(!p.writable)
                }.disabled(p.pendingPatch != nil)
                connection(p)
                Button("프로필 연결 해제", role: .destructive) {
                    guard confirm("로컬 목록에서만 제거합니다. 브라우저 원본과 백업은 유지됩니다.") else { return }
                    perform {
                        try save { list in list.links.removeAll { $0.left == p.id || $0.right == p.id }; list.profiles.removeAll { $0.id == p.id } }
                        choose(nil)
                    }
                }
                Divider()
            }
            if let id = selected.first, selected.count == 1, let row = rows.first(where: { $0.id == id }) {
                Text(row.item.title).font(.headline).textSelection(.enabled)
                Text(row.profile.label + " / " + row.path).foregroundStyle(.secondary)
                if let address = row.item.address {
                    Text(verbatim: address).textSelection(.enabled)
                    Button("브라우저 기본 프로필로 열기…") { launch(address, browser: row.profile.browser) }
                    Text("같은 주소의 사본").font(.subheadline.bold())
                    ForEach(library.profiles) { other in
                        ForEach(other.entries.filter { $0.address == address && $0.id != id }) { copy in
                            Button(other.label + " · " + copy.title) { choose(other.id); selected = [copy.id] }
                        }
                    }
                }
                Text([row.item.tags, row.item.note, row.item.project].filter { !$0.isEmpty }.joined(separator: "\n")).textSelection(.enabled)
            } else if profile == nil {
                Text("프로필을 선택해 폴더를 살펴보거나 연결하세요. Safari는 북마크 HTML만 수동 교환합니다. 확장은 시험 프로필에서만 사용하세요.")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func connection(_ p: BookmarkProfile) -> some View {
        if let link {
            let labels = [link.left, link.right].compactMap { id in library.profiles.first { $0.id == id }?.label }
            Text(labels.joined(separator: link.bilateral ? " ↔ " : " → "))
            Text("마지막 로컬 일치: \(link.matched?.formatted() ?? "없음")").font(.caption)
            Button("변경 비교…") { compare(link) }.disabled(link.paused || library.profiles.contains {
                ($0.id == link.left || $0.id == link.right) && $0.pendingPatch != nil
            })
            HStack {
                Button(link.paused ? "재개" : "일시 중지") {
                    perform { try save { if let i = $0.links.firstIndex(where: { $0.id == link.id }) { $0.links[i].paused.toggle() } } }
                }
                Button("대응 해제") { perform { try save { $0.links.removeAll { $0.id == link.id } } } }
            }
        } else if !p.once && p.pendingPatch == nil {
            Menu("승인 폴더 전체 비교") {
                ForEach(library.profiles.filter { $0.id != p.id && !$0.once && $0.pendingPatch == nil && $0.work == p.work }) { target in
                    Menu(target.label) {
                        Button("한 방향으로 반영") { compare(BookmarkLink(left: p.id, right: target.id, bilateral: false)) }
                        Button("양방향 동기화") { compare(BookmarkLink(left: p.id, right: target.id, bilateral: true)) }
                    }
                }
            }
        }
    }

    private func compare(_ link: BookmarkLink) { perform { review = try BookmarkReview(library, link: link) } }
    private func choose(_ profile: UUID?, _ folder: UUID? = nil) { profileID = profile; folderID = folder; selected = [] }
    private func load() { perform { library = try disk.load(); choose(nil) } }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { message = (error as? BookmarkIssue)?.localizedDescription ?? "파일을 처리하지 못했습니다. 형식·권한·저장 공간을 확인하세요." }
    }
    private func save(_ action: (inout BookmarkLibrary) throws -> Void) throws {
        var next = library; try action(&next); library = try disk.save(next, replacing: library)
    }
    private func confirm(_ text: String) -> Bool {
        let alert = NSAlert(); alert.messageText = text; alert.addButton(withTitle: "계속"); alert.addButton(withTitle: "취소")
        return alert.runModal() == .alertFirstButtonReturn
    }
    private func open(_ old: BookmarkProfile? = nil) {
        let panel = NSOpenPanel(); panel.allowedContentTypes = old == nil ? [.html, .json] : [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            let data = try BookmarkHTML.read(url)
            if url.pathExtension.lowercased() == "json" {
                let snapshot = try JSONDecoder().decode(BookmarkSnapshot.self, from: data)
                if let old {
                    review = try BookmarkReview(library, refreshing: old, from: snapshot)
                } else {
                    let value = BookmarkProfile(browser: "Chrome", name: "", scope: snapshot.folder, entries: try snapshot.imported(), source: snapshot)
                    draft = BookmarkDraft(profile: value)
                }
            } else {
                let result = try BookmarkHTML.parse(data)
                draft = BookmarkDraft(profile: BookmarkProfile(browser: "Safari", name: "", scope: "전체", entries: result.entries), skipped: result.skipped)
            }
        }
    }
    private func export(_ profile: BookmarkProfile, patch: Bool) {
        perform {
            let value = profile.scoped(to: folderID)
            let data: Data, detail: String
            var operation: UUID?
            if patch, let snapshot = profile.source {
                try library.checkScope(profile)
                let file = try snapshot.patch(profile)
                let count = file.delta
                guard count.changed + count.deleted > 0 else {
                    status = "마지막으로 읽은 브라우저 사본과 변경 차이가 없습니다."
                    return
                }
                operation = file.operation
                detail = "확장 반영 시 추가·수정·이동 \(count.changed)개 · 삭제 \(count.deleted)개. 삭제 전 주소를 포함한 직전 사본도 저장합니다. 시험 프로필에서만 사용하세요."
                data = try JSONEncoder().encode(file)
            } else {
                detail = "태그·메모·프로젝트·계정 정보는 포함하지 않습니다."
                data = try BookmarkHTML.export(value)
            }
            guard confirm("\(value.label) · \(value.entries.count)개 중 민감 주소 \(value.entries.filter(\.sensitive).count)개 포함 · 평문입니다. \(detail)") else { return }
            let panel = NSSavePanel(); panel.allowedContentTypes = patch ? [.json] : [.html]; panel.nameFieldStringValue = patch ? "Workbench-patch.json" : "Bookmarks.html"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            if let operation {
                var pending = profile
                pending.pendingPatch = operation
                try save { try $0.put(pending) }
            }
            try data.write(to: url, options: .atomic); status = "내보내기 완료 · 브라우저에서 가져온 뒤 다시 확인하세요."
        }
    }
    private func extensionFiles(_ firefox: Bool) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            try BookmarkExtension.installFiles(in: url, firefox: firefox)
            status = firefox ? "about:debugging에서 임시 부가 기능으로 manifest.json을 선택하세요. 시험용 · 수동 비교만 지원" : "확장 관리 → 개발자 모드 → 압축해제된 확장 로드에서 Workbench-Chromium 선택 · 시험용"
        }
    }
    private func launch(_ address: String, browser: String) {
        let bundles = ["Chrome": "com.google.Chrome", "Safari": "com.apple.Safari", "Firefox": "org.mozilla.firefox", "Brave": "com.brave.Browser", "Edge": "com.microsoft.edgemac"]
        guard let bundle = bundles[browser], let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle), let url = BookmarkEntry.webURL(address) else { message = "선택한 브라우저를 찾을 수 없습니다."; return }
        guard confirm("연결한 프로필로 열 수 없습니다. 대신 \(browser)의 현재 기본 프로필로 여시겠습니까?") else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { _, error in
            if error != nil { DispatchQueue.main.async { message = "브라우저에서 열지 못했습니다." } }
        }
    }
}

private struct BookmarkFolder: Identifiable {
    let id: UUID
    let name: String
    let children: [BookmarkFolder]?
    static func tree(_ profile: BookmarkProfile) -> [BookmarkFolder] {
        let groups = Dictionary(grouping: profile.entries.filter(\.folder), by: \.parent)
        func children(_ parent: UUID?) -> [BookmarkFolder]? {
            groups[parent]?.sorted { $0.order < $1.order }.map { BookmarkFolder(id: $0.id, name: $0.title, children: children($0.id)) }
        }
        return children(nil) ?? []
    }
}
