import Foundation

struct ForgeDraftBinding: Equatable {
    /// Wraps a String (shared storage, no copy) and compares exact UTF-8 bytes, not canonical equivalence.
    private struct U: Equatable {
        let s: String
        init(_ s: String) { self.s = s }
        static func == (a: U, b: U) -> Bool { a.s.utf8.elementsEqual(b.s.utf8) }
    }
    private let remote, path, section, object, version, revision: U
    private let operation, title, body, slug, thread, threadVersion, cursor, field, fieldVersion: U
    private let page, number: Int
    private let close: Bool

    init(_ r: ForgeRequest) {
        remote = U(r.remote); path = U(r.path); section = U(r.section)
        object = U(r.object); version = U(r.version); revision = U(r.revision)
        operation = U(r.operation); title = U(r.title); body = U(r.body); slug = U(r.slug)
        thread = U(r.thread); threadVersion = U(r.threadVersion); cursor = U(r.cursor)
        field = U(r.field); fieldVersion = U(r.fieldVersion)
        page = r.page; number = r.number; close = r.close
    }
}
