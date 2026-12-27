import AppKit
import Foundation
import Testing
@testable import MaruWorkbench

struct RenewalWorkspaceTests {
    @Test @MainActor func noticeSprintRoundTrip() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store=SprintStore(directory:root)
        store.reload()
        let notice=OperationItem(id:"abc",title:"판본 확인",status:"미검토",detail:"공개 원문",warning:true,url:"https://www.boho.or.kr/",revision:"1234",count:nil)
        try OperationTask.add(notice,store:store,group:"notice")
        store.reload()
        let task=try #require(store.data.tasks.first)
        let note=try #require(store.data.notes.first)
        #expect(task.sourceIDs == [note.id])
        #expect(note.localOnly && note.latest.body.contains("1234"))
        #expect(throws:SprintIssue.self) { try OperationTask.add(notice,store:store,group:"notice") }
        #expect(store.data.tasks.count==1)
    }

    @Test func deliveryReceiptPreservesEachRetryGenerationInMixedBatch() throws {
        let batch = """
        [{"id":"a","title":"알림","status":"긴급","detail":"","warning":true,"count":2,"recoveryTicket":"old"},
         {"id":"b","title":"알림","status":"일반","detail":"","warning":false,"count":1},
         {"id":"c","title":"알림","status":"일반","detail":"","warning":false,"count":2,"recoveryTicket":"new"}]
        """
        let rows = try JSONDecoder().decode([OperationItem].self, from: Data(batch.utf8))
        let receipt = OperationsEvent.deliveryReceipt(rows, route: "ntfy", routes: ["local", "ntfy"])
        #expect(receipt["counts"] as? [String: Int] == ["a": 2, "b": 1, "c": 2])
        #expect(receipt["recoveryTickets"] as? [String: String] == ["a": "old", "c": "new"])
        #expect(receipt["route"] as? String == "ntfy")
    }

    @Test func topicScopedMessageIdentities() throws {
        let one = NtfyTransport(session:.shared,url:try NotificationChannel.endpoint("https://example.org/one"),token:nil)
        let two = NtfyTransport(session:.shared,url:try NotificationChannel.endpoint("https://example.org/two"),token:nil)
        let refreshed = NtfyTransport(session:.shared,url:one.url,token:"other")
        #expect(one.eventKey("id") != two.eventKey("id"))
        #expect(one.eventKey("id") == refreshed.eventKey("id"))
        #expect(one.eventKey("id") != one.eventKey("id2"))
    }

    @Test func topicBoundaries() throws {
        for invalid in ["http://example.org/private", "https://example.org/a/b", "https://host/topic?token=1", "https://name@host/topic", "https://host/t%2Fother"] {
            #expect(throws: SprintIssue.self) { try NotificationChannel.endpoint(invalid) }
        }
        #expect(try NotificationChannel.endpoint("https://example.org/t-private").path == "/t-private")
    }

    @Test func sbomRetainsVersionsNotDuplicateRows() throws {
        let json = #"{"packages":[{"name":"a","versionInfo":"1"},{"name":"a","versionInfo":"2"},{"name":"a","versionInfo":"2"}]}"#
        #expect(Set(try InventoryComponent.read(Data(json.utf8)).map(\.id)) == ["a@1","a@2"])
    }

    @Test func authoredContentDoesNotInjectMarkup() {
        var value=VisualBrief()
        value.headline="<script>alert(1)</script>"
        value.url="javascript:alert(1)"
        value.ink="white;}body{display:none"
        for layout in ["편집형","대비형"] {
            let html=value.html(layout)
            #expect(!html.contains("<script>"))
            #expect(!html.contains(value.url))
            #expect(!html.contains(value.ink))
        }
        value.ink="#FFFFFF"
        #expect(value.contrast==1)
        #expect(!value.canPublish)
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["MARU_UI_REVIEW"]=="1")) @MainActor
    func webKitOutput() async throws {
        _=NSApplication.shared
        var value=VisualBrief()
        value.headline="문서전";value.brand="마루";value.action="신청";value.url="https://example.org/"
        value.copy="14일 본관에서 만나요.";value.audience="관람객"
        for width in [390,768,1440] {
            let data=try await VisualOutput.render(value,format:"png",width:width)
            let image=try #require(NSImage(data:data))
            #expect(image.size.width >= CGFloat(width))
        }
        for medium in ["포스터","발표자료"] {
            value.medium=medium;value.layout="대비형"
            let data=try await VisualOutput.render(value,format:"pdf",width:768)
            let doc=try #require(CGPDFDocument(CGDataProvider(data:data as CFData)!))
            #expect(doc.numberOfPages==1)
            #expect(doc.page(at:1)?.getBoxRect(.mediaBox).size == value.pageSize)
        }
    }
}
