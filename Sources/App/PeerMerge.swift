import Foundation

enum PeerMerge {
    static func merge(base: PeerRecord?, local: PeerRecord?, remote: PeerRecord?) throws -> PeerRecord? {
        for case let item? in [base, local, remote] { try validate(item) }
        return try mergeValidated(base:base,local:local,remote:remote)
    }

    // Receive has already validated both wire endpoints before handling conflicts.
    static func mergeValidated(base: PeerRecord?, local: PeerRecord?, remote: PeerRecord?) throws -> PeerRecord? {
        guard let identity = base ?? local ?? remote else { return nil }
        for case let item? in [base, local, remote] {
            guard item.id == identity.id, item.kind == identity.kind, item.scope == identity.scope else {
                throw SprintIssue("자료의 종류 또는 소속 스프린트가 다릅니다.")
            }
        }
        guard let base else {
            guard local == nil || remote == nil else { throw SprintIssue("공통 기준이 없는 같은 식별자의 항목입니다.") }
            return local ?? remote
        }
        if local == remote || remote == base { return local }
        if local == base { return remote }
        guard var result = local, let remote else { throw SprintIssue("한쪽에서 삭제하고 다른 쪽에서 수정했습니다.") }
        let keys = Set(base.fields.keys).union(result.fields.keys).union(remote.fields.keys)
        for key in keys.sorted() {
            let before = base.fields[key], here = result.fields[key], there = remote.fields[key]
            if here == there || there == before { continue }
            if here == before {
                result.fields[key] = there
            } else if let before, let here, let there {
                switch key {
                case "tags", "roles":
                    let original = try strings(before), left = try strings(here), right = try strings(there)
                    let removed = original.subtracting(left.intersection(right))
                    result.fields[key] = try encoded(left.union(right).subtracting(removed))
                case "body", "goal", "criteria", "next", "memo":
                    result.fields[key] = try mergeText(before, here, there)
                default: throw SprintIssue("같은 필드를 양쪽에서 다르게 수정했습니다.")
                }
            } else { throw SprintIssue("필드 삭제와 수정이 겹칩니다.") }
        }
        // Independently valid endpoints can produce an inverted interval or unsafe joined text.
        try validate(result)
        return result
    }

    private struct Edit<Token: Equatable>: Equatable {
        let range: Range<Int>
        let replacement: ArraySlice<Token>
    }

    // Convert offsets in two different versions to disjoint spans in the common base.
    // Bound the quadratic diff on untrusted input. Large rewrites remain one conservative hunk.
    private static func edits<T: Equatable>(_ base: [T], _ version: [T], byLine: Bool) -> [Edit<T>] {
        var first = 0, end = base.count, limit = version.count
        while first < end, first < limit, base[first] == version[first] { first += 1 }
        while first < end, first < limit, base[end - 1] == version[limit - 1] { end -= 1; limit -= 1 }
        if first == end, first == limit { return [] }
        guard first < end, first < limit, end - first + (limit - first) <= 2_048 else {
            return [Edit(range: first..<end, replacement: version[first..<limit])]
        }
        let diff = version[first..<limit].difference(from: base[first..<end])
        var removed = IndexSet(), added = IndexSet()
        for change in diff {
            switch change {
            case let .remove(offset, _, _): removed.insert(first + offset)
            case let .insert(offset, _, _): added.insert(first + offset)
            }
        }
        var i = first, j = first, result = [Edit<T>]()
        while i < end || j < limit {
            let start = i, from = j
            while removed.contains(i) { i += 1 }
            while added.contains(j) { j += 1 }
            if byLine && i - start == j - from {
                for k in 0..<(i - start) {
                    result.append(Edit(range: (start + k)..<(start + k + 1), replacement: version[(from + k)...(from + k)]))
                }
            } else if i > start || j > from {
                result.append(Edit(range: start..<i, replacement: version[from..<j]))
            }
            i += 1
            j += 1
        }
        return result
    }

    private static func combine<T: Equatable>(_ base: [T], _ left: [T], _ right: [T],
                                              refine: ((ArraySlice<T>, ArraySlice<T>, ArraySlice<T>) throws -> [T])? = nil) throws -> [T] {
        let changes = (edits(base, left, byLine: refine != nil) + edits(base, right, byLine: refine != nil)).sorted {
            ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound)
        }
        var output = [T](), position = 0, i = 0
        while i < changes.count {
            let change = changes[i]
            guard position <= change.range.lowerBound else { throw SprintIssue("본문을 고친 위치가 겹칩니다.") }
            output.append(contentsOf: base[position..<change.range.lowerBound])
            i += 1
            if i < changes.count, changes[i].range == change.range {
                let other = changes[i]
                i += 1
                if change == other { output.append(contentsOf: change.replacement) }
                else if let refine, !change.range.isEmpty, !change.replacement.isEmpty, !other.replacement.isEmpty {
                    output += try refine(base[change.range], change.replacement, other.replacement)
                } else { throw SprintIssue("본문의 같은 부분을 다르게 수정했습니다.") }
            } else { output.append(contentsOf: change.replacement) }
            position = change.range.upperBound
        }
        output.append(contentsOf: base[position...])
        return output
    }

    private static func mergeText(_ base: String, _ left: String, _ right: String) throws -> String {
        func lines(_ text: String) -> [Substring] {
            var rows = [Substring](), start = text.startIndex
            for i in text.indices where text[i].isNewline {
                let next = text.index(after: i)
                rows.append(text[start..<next])
                start = next
            }
            if start != text.endIndex { rows.append(text[start...]) }
            return rows
        }
        let merged = try combine(lines(base), lines(left), lines(right)) { before, here, there in
            let characters = try combine(Array(before.joined()), Array(here.joined()), Array(there.joined()))
            return [String(characters)[...]]
        }
        return merged.joined()
    }
}
