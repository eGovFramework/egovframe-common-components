import Foundation

struct BookmarkValue: Codable, Equatable {
    var title: String
    var address: String?
    var parent: UUID?
    var order: Int
    init(_ entry: BookmarkEntry) {
        title = entry.title; address = entry.address; parent = entry.parent; order = entry.order
    }

    static func merge(_ base: Self, _ left: Self, _ right: Self) -> Self? {
        var result = base
        func combine<T: Equatable>(_ key: WritableKeyPath<Self, T>) -> Bool {
            let a = left[keyPath: key], b = right[keyPath: key], old = base[keyPath: key]
            guard a == b || a == old || b == old else { return false }
            result[keyPath: key] = a == old ? b : a
            return true
        }
        guard combine(\.title), combine(\.address), combine(\.parent), combine(\.order) else { return nil }
        return result
    }
}

struct BookmarkLink: Identifiable, Codable, Equatable {
    var id = UUID()
    var left: UUID
    var right: UUID
    var bilateral: Bool
    var paused = false
    var matched: Date?
    // Each side keeps its own identity; only this pair knows the correspondence.
    var rightIDs: [UUID: UUID] = [:]
    var base: [UUID: BookmarkValue] = [:]
    var removed: Set<UUID> = []
}

enum BookmarkChoice: String, CaseIterable, Identifiable {
    case skip = "나중에 결정", merge = "독립 변경 합치기", left = "왼쪽 유지", right = "오른쪽 유지", both = "둘 다 보관", erase = "삭제 반영"
    var id: Self { self }
}

struct BookmarkChange: Identifiable {
    let id: UUID
    let base: BookmarkValue?
    let left: BookmarkValue?
    var right: BookmarkValue?
    var merged: BookmarkValue?
    var choice = BookmarkChoice.skip
    var reason = "충돌"
    var bilateral: Bool
    var options: [BookmarkChoice] {
        var choices: [BookmarkChoice] = [.skip]
        if merged != nil { choices.append(.merge) }
        if left != nil { choices.append(.left) }
        if bilateral && right != nil { choices.append(.right) }
        if bilateral && left != nil && right != nil { choices.append(.both) }
        if left == nil || (bilateral && right == nil) { choices.append(.erase) }
        return choices
    }
}

struct BookmarkReview: Identifiable {
    var id = UUID()
    var link: BookmarkLink
    var changes: [BookmarkChange] = []
    let a: BookmarkProfile
    let b: BookmarkProfile
    let revision: UUID
    var previousPaths: [UUID: String] {
        var paths: [UUID: String] = [:]
        for (id, value) in link.base {
            var parts = [value.title], parent = value.parent
            while let key = parent, let folder = link.base[key], parts.count <= 100 {
                parts.append(folder.title); parent = folder.parent
            }
            paths[id] = parts.reversed().joined(separator: " / ")
        }
        return paths
    }
    private struct Match: Hashable {
        let parent: UUID?
        let title: String
        let url: String?
    }

    init(_ library: BookmarkLibrary, link: BookmarkLink) throws {
        guard let a = library.profiles.first(where: { $0.id == link.left }),
              let b = library.profiles.first(where: { $0.id == link.right }),
              !link.paused, a.id != b.id, !a.once, !b.once, a.work == b.work,
              b.writable, !link.bilateral || a.writable,
              !a.entries.isEmpty, !b.entries.isEmpty,
              !library.links.contains(where: { $0.id != link.id &&
                  ([$0.left, $0.right].contains(a.id) || [$0.left, $0.right].contains(b.id)) }) else {
            throw BookmarkIssue("연결·쓰기 동의·개인/업무 구분을 확인하세요. 빈 응답 또는 이미 연결한 범위는 반영하지 않습니다.")
        }
        if let first = a.source, let second = b.source,
           first.store == second.store || (first.profile == second.profile &&
                (first.ancestors.contains(second.root) || second.ancestors.contains(first.root))) {
            throw BookmarkIssue("브라우저 자체 동기화 영역 또는 겹치는 폴더는 다시 연결하지 않습니다.")
        }
        self.a = a; self.b = b; self.revision = library.revision; self.link = link
        let left = Dictionary(uniqueKeysWithValues: a.entries.map { ($0.id, BookmarkValue($0)) })
        var reverse = Dictionary(uniqueKeysWithValues: link.rightIDs.map { ($0.value, $0.key) })
        var available: [Match: [UUID]] = [:]
        for item in a.ordered().reversed() where link.rightIDs[item.id] == nil {
            available[Match(parent: item.parent, title: item.title, url: item.address), default: []].append(item.id)
        }
        var right: [UUID: BookmarkValue] = [:]
        for item in b.ordered() {
            var value = BookmarkValue(item)
            value.parent = item.parent.flatMap { reverse[$0] }
            let key = Match(parent: value.parent, title: item.title, url: item.address)
            let id = reverse[item.id] ?? available[key]?.popLast() ?? UUID()
            reverse[item.id] = id
            self.link.rightIDs[id] = item.id
            right[id] = value
        }
        let duplicates = Set(left.values.compactMap(\.address)).intersection(right.values.compactMap(\.address))
        let hidden = Set((a.entries + b.entries).filter(\.sensitive).compactMap(\.address))
        var seen = Set<UUID>()
        let order = a.ordered().map(\.id) + b.ordered().compactMap { reverse[$0.id] } + Array(link.base.keys)
        for id in order where seen.insert(id).inserted {
            let l = left[id], r = right[id], old = link.base[id]
            if l == r && !(l != nil && link.removed.contains(id)) {
                self.link.base[id] = l
                if l == nil && old != nil { self.link.removed.insert(id) }
                continue
            }
            var change = BookmarkChange(id: id, base: old, left: l, right: r, bilateral: link.bilateral)
            if link.removed.contains(id) { change.reason = "삭제 이력 · 재확인" }
            else if [l?.address, r?.address].compactMap({ $0 }).contains(where: hidden.contains) { change.reason = "민감 주소 · 직접 선택" }
            else if old == nil && (l?.address ?? r?.address).map(duplicates.contains) == true { change.reason = "같은 주소 · 별도 항목" }
            else if old != nil && (l == nil || r == nil) { change.reason = "삭제 / 수정 확인" }
            else if l != nil && r == old { change.choice = .left; change.reason = old == nil ? "왼쪽 추가" : "왼쪽 변경" }
            else if link.bilateral && r != nil && l == old { change.choice = .right; change.reason = old == nil ? "오른쪽 추가" : "오른쪽 변경" }
            else if link.bilateral, let old, let l, let r, let merged = BookmarkValue.merge(old, l, r) {
                change.merged = merged; change.choice = .merge; change.reason = "독립 변경"
            } else if !link.bilateral { change.reason = "대상에만 있는 변경" }
            changes.append(change)
        }
    }

    func candidates(for change: BookmarkChange) -> [BookmarkChange] {
        guard change.base == nil, change.right == nil, let address = change.left?.address,
              !link.removed.contains(change.id), link.rightIDs[change.id] == nil else { return [] }
        return changes.filter {
            $0.base == nil && $0.left == nil && $0.right?.address == address && !link.removed.contains($0.id)
        }
    }

    // Pair only after the user identifies the two originals. Until then they are
    // independent records even if the complete, case-sensitive URLs are equal.
    mutating func pair(_ first: UUID, with second: UUID) {
        guard let index = changes.firstIndex(where: { $0.id == first }),
              let other = candidates(for: changes[index]).first(where: { $0.id == second }) else { return }
        let original = link.rightIDs.removeValue(forKey: second)
        link.rightIDs[first] = original
        changes[index].right = other.right
        changes[index].choice = .skip
        changes[index].reason = "원본 합치기 · 유지할 쪽 선택"
        changes.removeAll { $0.id == second }
    }

    func apply(to library: inout BookmarkLibrary, allowDeletion: Bool) throws {
        guard library.revision == revision else { throw BookmarkIssue("비교 이후 자료가 바뀌었습니다. 다시 비교하세요.") }
        var updated = link, left = Dictionary(uniqueKeysWithValues: a.entries.map { ($0.id, $0) })
        var right = Dictionary(uniqueKeysWithValues: b.entries.map { ($0.id, $0) })
        func rightID(_ id: UUID) -> UUID {
            if let known = updated.rightIDs[id] { return known }
            let new = UUID(); updated.rightIDs[id] = new; return new
        }
        func write(_ id: UUID, _ value: BookmarkValue) {
            func editing(_ item: BookmarkEntry?, _ id: UUID, _ parent: UUID?) -> BookmarkEntry {
                var item = item ?? BookmarkEntry(id: id, order: value.order, title: value.title)
                item.title = value.title; item.address = value.address; item.order = value.order; item.parent = parent
                return item
            }
            if updated.bilateral { left[id] = editing(left[id], id, value.parent) }
            let target = rightID(id)
            right[target] = editing(right[target], target, value.parent.map(rightID))
            updated.base[id] = value; updated.removed.remove(id)
        }
        for change in changes where change.choice != .skip {
            guard change.options.contains(change.choice) else { throw BookmarkIssue("적용 방향을 확인하세요.") }
            let id = change.id
            switch change.choice {
            case .skip: break
            case .erase:
                guard allowDeletion else { throw BookmarkIssue("삭제 전파는 별도 승인이 필요합니다.") }
                if updated.bilateral { left[id] = nil }
                right[rightID(id)] = nil
                updated.base[id] = nil; updated.removed.insert(id)
            case .left: if let value = change.left { write(id, value) }
            case .right: if let value = change.right { write(id, value) }
            case .merge: if let value = change.merged { write(id, value) }
            case .both:
                if let l = change.left, let r = change.right {
                    let copy = UUID()
                    if let original = updated.rightIDs.removeValue(forKey: id) { updated.rightIDs[copy] = original }
                    write(id, l); write(copy, r)
                }
            }
        }
        var first = a, second = b
        // Preserve source order for ties (insertions from both sides at one index).
        // Use the same logical order for both profiles, never their unrelated UUIDs.
        var logical = a.ordered().map(\.id)
        let present = Set(logical)
        let reverse = Dictionary(uniqueKeysWithValues: updated.rightIDs.map { ($0.value, $0.key) })
        logical += b.ordered().compactMap { reverse[$0.id] }.filter { !present.contains($0) }
        let known = Set(logical)
        logical += left.keys.filter { !known.contains($0) }
        first.entries = logical.compactMap { left[$0] }
        second.entries = logical.compactMap { updated.rightIDs[$0].flatMap { right[$0] } }
        try first.validate(); try second.validate()
        if !changes.contains(where: { $0.choice == .skip }) { updated.matched = Date() }
        if updated.bilateral { try library.put(first) }
        try library.put(second)
        library.links.removeAll { $0.id == updated.id }; library.links.append(updated)
    }
}
