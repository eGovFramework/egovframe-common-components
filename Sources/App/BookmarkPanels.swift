import SwiftUI

private struct BookmarkActions: View {
    var title: String
    var disabled = false
    var action: () throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var error = ""
    var body: some View {
        HStack {
            Text(error).foregroundStyle(.red).font(.callout)
            Spacer()
            Button("이번에는 건너뛰기") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(title) {
                do { try action(); dismiss() }
                catch let issue as BookmarkIssue { error = issue.localizedDescription }
                catch { self.error = "백업·저장 실패. 권한과 여유 공간을 확인하세요." }
            }.disabled(disabled)
        }
    }
}

private struct BookmarkScopePicker: View {
    var title: String
    var profile: BookmarkProfile
    var includeLinks = false
    var reveal = false
    @Binding var selected: UUID?
    var body: some View {
        let paths = profile.paths()
        Picker(title, selection: $selected) {
            Text("전체 · \(profile.scope)").tag(UUID?.none)
            ForEach(profile.ordered().filter { $0.folder || (includeLinks && (reveal || !$0.sensitive)) }) { item in
                Text(paths[item.id] ?? item.title).tag(Optional(item.id))
            }
        }
    }
}

struct BookmarkDraft: Identifiable {
    let id = UUID()
    var profile: BookmarkProfile
    var skipped = 0
}

struct BookmarkImportPanel: View {
    @ViewState var draft: BookmarkDraft
    var apply: (BookmarkProfile) throws -> Void
    @ViewState private var folder: UUID?
    var body: some View {
        let value = draft.profile.scoped(to: folder)
        VStack(alignment: .leading, spacing: 12) {
            Text("가져올 프로필·범위 확인").font(.title2.bold())
            Picker("브라우저", selection: $draft.profile.browser) {
                ForEach(value.source == nil ? ["Safari", "Chrome", "Firefox", "Edge", "Brave", "기타"] : ["Chrome", "Firefox", "Edge", "Brave"], id: \.self) { Text($0) }
            }
            TextField("프로필 표시 이름", text: $draft.profile.name)
            Toggle("업무용 · 개인용과 동기화 금지", isOn: $draft.profile.work)
            Toggle("한 번만 가져오기 · 폴더 연결 안 함", isOn: $draft.profile.once)
            if value.source == nil { BookmarkScopePicker(title: "허용할 폴더", profile: draft.profile, selected: $folder) }
            else { Text("확장이 승인한 범위: \(value.scope) · \(value.source?.store ?? "")") }
            Text("\(value.entries.count)개 · 민감 주소 \(value.entries.filter(\.sensitive).count)개 숨김 · 제외 \(draft.skipped)개 (구분선·지원하지 않는 주소 등)")
            Text("계층·제목·HTTP(S) 주소·순서만 가져옵니다. 아이콘·설명·날짜는 제외합니다.").font(.caption)
            let paths = value.paths()
            List(value.ordered()) { item in
                if item.sensitive { Text("민감 주소 숨김").foregroundStyle(.secondary) }
                else { Text(verbatim: (paths[item.id] ?? item.title) + "  " + (item.address ?? "")) }
            }
            BookmarkActions(title: "읽기 전용으로 가져오기", disabled: value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                var result = value
                if result.once { result.source = nil; for i in result.entries.indices { result.entries[i].origin = nil } }
                try apply(result)
            }
        }.padding(20).frame(width: 620, height: 530)
    }
}

struct BookmarkEdit: Identifiable {
    let id = UUID()
    let profile: BookmarkProfile
    let ids: Set<UUID>
    var parent: UUID?
    var title = "", address = "", tags = "", note = "", project = ""
    var folder = false, move = false, remove = false
    var index = 1
    init(profile: BookmarkProfile, ids: Set<UUID>, parent: UUID?) {
        self.profile = profile; self.ids = ids; self.parent = parent
        if ids.count == 1, let item = profile.entries.first(where: { ids.contains($0.id) }) {
            title = item.title; address = item.address ?? ""; tags = item.tags; note = item.note; project = item.project
            folder = item.folder; self.parent = item.parent; index = item.order + 1
        } else { index = profile.entries.filter { $0.parent == parent }.count + 1 }
    }
    var affected: Set<UUID> {
        var all = ids
        for item in profile.ordered() where item.parent.map(all.contains) == true { all.insert(item.id) }
        return all
    }
    func result() throws -> BookmarkProfile {
        guard profile.writable, profile.pendingPatch == nil else { throw BookmarkIssue("읽기 전용이거나 확장 반영 확인 대기 중입니다.") }
        var updated = profile
        let scope = affected
        if remove {
            updated.entries.removeAll { scope.contains($0.id) }
            updated.normalizeOrder()
            return updated
        }
        var moving = ids
        if ids.isEmpty {
            let item = BookmarkEntry(parent: parent, order: 0, title: title)
            updated.entries.append(item); moving.insert(item.id)
        }
        if move || ids.isEmpty {
            guard parent.map(scope.contains) != true else { throw BookmarkIssue("선택한 폴더 자신이나 하위 폴더로 이동할 수 없습니다.") }
            var siblings = profile.ordered().filter { $0.parent == parent && !moving.contains($0.id) }.map(\.id)
            let ordered = ids.isEmpty ? Array(moving) : profile.ordered().filter { moving.contains($0.id) }.map(\.id)
            siblings.insert(contentsOf: ordered, at: min(max(1, index) - 1, siblings.count))
            let indices = Dictionary(uniqueKeysWithValues: siblings.enumerated().map { ($0.element, $0.offset) })
            for i in updated.entries.indices {
                if let order = indices[updated.entries[i].id] { updated.entries[i].parent = parent; updated.entries[i].order = order }
            }
        }
        for i in updated.entries.indices where moving.contains(updated.entries[i].id) {
            if !title.isEmpty { updated.entries[i].title = title }
            if moving.count == 1 {
                updated.entries[i].address = folder ? nil : address
                updated.entries[i].tags = tags; updated.entries[i].note = note; updated.entries[i].project = project
            }
        }
        try updated.validate()
        if move || ids.isEmpty { updated.normalizeOrder() }
        return updated
    }
}

struct BookmarkEditPanel: View {
    @ViewState var edit: BookmarkEdit
    var apply: (BookmarkProfile) throws -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(edit.profile.label).font(.headline)
            if !edit.ids.isEmpty { Toggle("선택 항목과 하위 항목 삭제 · 총 \(edit.affected.count)개", isOn: $edit.remove) }
            if !edit.remove {
                TextField(edit.ids.count > 1 ? "일괄 이름 변경 (비우면 유지)" : "제목", text: $edit.title)
                if edit.ids.isEmpty { Toggle("새 폴더", isOn: $edit.folder) }
                if edit.ids.count < 2 {
                    if !edit.folder { TextField("https://", text: $edit.address) }
                    TextField("WorkBench 태그", text: $edit.tags); TextField("메모", text: $edit.note); TextField("프로젝트", text: $edit.project)
                }
                if !edit.ids.isEmpty { Toggle("이동 또는 순서 변경", isOn: $edit.move) }
                if edit.move || edit.ids.isEmpty {
                    BookmarkScopePicker(title: "위치", profile: edit.profile, selected: $edit.parent)
                    TextField("순서 (1부터)", value: $edit.index, format: .number)
                }
            }
            BookmarkActions(title: edit.remove ? "백업 후 로컬 삭제" : "로컬 사본에 저장", disabled: edit.ids.isEmpty && edit.title.isEmpty) { try apply(edit.result()) }
        }.padding(20).frame(width: 490)
    }
}

struct BookmarkReviewPanel: View {
    @ViewState var review: BookmarkReview
    var apply: (BookmarkReview, Bool) throws -> Void
    @ViewState private var deletion = false
    @ViewState private var reveal = false
    private func describe(_ value: BookmarkValue?, _ paths: [UUID: String]) -> String {
        guard let value else { return "없음" }
        let entry = BookmarkEntry(order: value.order, title: value.title, address: value.address)
        if !reveal && entry.sensitive { return "민감 주소 숨김" }
        return "\(value.parent.flatMap { paths[$0] } ?? "최상위") / \(value.title) · \(value.order + 1)\n\(value.address ?? "폴더")"
    }
    var body: some View {
        let left = review.a.paths(), right = review.b.paths(), previous = review.previousPaths
        let mapped = review.link.rightIDs.compactMapValues { right[$0] }
        let deletions = review.changes.filter { $0.choice == .erase }
        let skipped = review.changes.contains { $0.choice == .skip }
        let headers = review.refreshing ? ["직전 브라우저 사본", "왼쪽 · 로컬 편집", "오른쪽 · 현재 브라우저", "적용할 변경"] : ["마지막 합의본", "현재 왼쪽", "현재 오른쪽", "적용할 변경"]
        VStack(alignment: .leading, spacing: 12) {
            if review.refreshing {
                Text("\(review.a.label) · 확장 재조회").font(.headline)
                Text("로컬 편집과 다시 읽은 폴더를 비교합니다. 모두 결정해야 새 기준을 저장합니다. 브라우저에는 쓰지 않습니다.")
            } else {
                Text(review.a.label + (review.link.bilateral ? " ↔ " : " → ") + review.b.label).font(.headline)
                Text("마지막 로컬 일치: \(review.link.matched?.formatted() ?? "최초 비교") · 실제 브라우저 쓰기 아님")
            }
            HStack {
                Toggle("민감 주소 표시", isOn: $reveal)
                Spacer(); Button("모두 건너뛰기") { for i in review.changes.indices { review.changes[i].choice = .skip } }
            }
            HStack { ForEach(headers, id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .leading) } }
            List($review.changes) { $change in
                HStack(alignment: .top) {
                    Text(verbatim: describe(change.base, previous)).frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: describe(change.left, left)).frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: describe(change.right, mapped)).frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading) {
                        Text(change.reason).font(.caption)
                        if change.left != nil && change.right == nil && change.base == nil {
                            let candidates = review.candidates(for: change)
                            if !candidates.isEmpty {
                                Menu("원본 합치기…") {
                                    ForEach(candidates) { candidate in
                                        Button(describe(candidate.right, mapped)) { review.pair(change.id, with: candidate.id) }
                                    }
                                }
                            }
                        }
                        Picker("선택", selection: $change.choice) { ForEach(change.options) { Text($0.rawValue).tag($0) } }.labelsHidden()
                    }.frame(maxWidth: .infinity)
                }.textSelection(.enabled)
            }.overlay { if review.changes.isEmpty { Text("변경 없음") } }
            Text("선택 \(review.changes.filter { $0.choice != .skip }.count)개 · 삭제 \(deletions.count)개 · 자동 반영하지 않습니다.")
            if !deletions.isEmpty {
                Toggle("선택한 삭제 승인 · 왼쪽 \(deletions.filter { $0.left != nil }.count)개 · 오른쪽 \(deletions.filter { $0.right != nil }.count)개", isOn: $deletion)
            }
            BookmarkActions(title: review.refreshing ? "백업 후 비교 결과 저장" : "선택한 변경만 적용",
                            disabled: (!deletions.isEmpty && !deletion) || (review.refreshing && skipped)) { try apply(review, deletion) }
        }.padding(20).frame(width: 830, height: 510)
            .onChange(of: deletions.map(\.id)) { deletion = false }
    }
}

struct BookmarkRestorePanel: View {
    let files: [URL]
    let disk: BookmarkDisk
    var apply: (BookmarkProfile, UUID?) throws -> Void
    @ViewState private var file: URL?
    @ViewState private var saved: BookmarkLibrary?
    @ViewState private var profileID: UUID?
    @ViewState private var item: UUID?
    @ViewState private var reveal = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("변경 전 백업 복원").font(.headline)
            Text("백업 이후 새로 추가한 항목은 유지합니다. 복원 직전에도 백업합니다.")
            Picker("변경 시점", selection: $file) {
                Text(files.isEmpty ? "저장된 백업 없음" : "선택").tag(URL?.none)
                ForEach(files, id: \.self) { url in
                    let time = Double(url.lastPathComponent.split(separator: "-").dropFirst().first ?? "") ?? 0
                    Text(Date(timeIntervalSince1970: time).formatted(date: .abbreviated, time: .standard)).tag(Optional(url))
                }
            }.onChange(of: file) {
                saved = file.flatMap { try? disk.load($0) }; profileID = nil; item = nil
            }
            if file != nil && saved == nil { Text("백업을 읽을 수 없습니다.").foregroundStyle(.red) }
            if let saved {
                Picker("프로필", selection: $profileID) {
                    Text("선택").tag(UUID?.none)
                    ForEach(saved.profiles) { p in Text(p.label).tag(Optional(p.id)) }
                }.onChange(of: profileID) { item = nil; reveal = false }
            }
            let profile = saved?.profiles.first { $0.id == profileID }
            if let profile {
                if profile.entries.contains(where: \.sensitive) {
                    Toggle("민감 주소가 있는 항목의 제목 표시", isOn: $reveal).onChange(of: reveal) { item = nil }
                }
                BookmarkScopePicker(title: "폴더·항목", profile: profile, includeLinks: true, reveal: reveal, selected: $item)
            }
            BookmarkActions(title: "로컬 복원", disabled: profile == nil) { if let profile { try apply(profile, item) } }
        }.padding(20).frame(width: 530)
    }
}
