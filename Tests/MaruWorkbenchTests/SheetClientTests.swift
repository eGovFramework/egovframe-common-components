import Foundation
import Testing
@testable import MaruWorkbench

struct SheetClientTests {
    // Supply malformed bytes over a real pipe without touching the user's ledger.
    private func reject(_ response: String, runId: String? = nil) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let script = home.appendingPathComponent("sheet.py")
        let source = """
        import json, sys
        request = json.loads(sys.stdin.buffer.readline())
        frame = r'''\(response)'''.replace('REQUEST_ID', request['requestId'])
        if frame.endswith('PADDING'):
            frame = frame[:-7] + ' ' * 1_048_576
        sys.stdout.buffer.write(frame.encode() + b'\\n')
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        let client = SheetClient(scriptURL: script, home: home)
        defer { client.close() }
        do {
            _ = try await client.status(runId: runId)
            Issue.record("손상된 응답을 상태로 사용했습니다.")
        } catch let failure as SheetClientError {
            #expect(failure.code == "CONTRACT_MISMATCH")
            #expect(failure.runId == nil)
            #expect(!failure.localizedDescription.contains("private-marker"))
        }
    }

    @Test(arguments: [
        #"{"v":1,"requestId":"REQUEST_ID","verb":"status","ok":true,"data":{"run":null,"r\u0075n":null}}"#,
        #"{"v":1.0,"requestId":"REQUEST_ID","verb":"status","ok":true,"data":{"run":null}}"#,
        #"{"v":1,"requestId":"REQUEST_ID","verb":"status","ok":true,"data":{}}"#,
        #"{"v":1,"requestId":"REQUEST_ID","verb":"status","ok":true,"data":{"run":null}}PADDING"#,
        #"{"v":1,"requestId":"REQUEST_ID","verb":"status","ok":true,"data":{"run":null,"display":[[[[[[[[[[[[[[[0]]]]]]]]]]]]]]]}}"#,
        #"{"v":1,"requestId":"REQUEST_ID","verb":"cancel","ok":true,"data":{"run":null}}"#,
        #"{"v":1,"requestId":"00000000-0000-4000-8000-000000000000","verb":"status","ok":true,"data":{"run":null}}"#,
        #"{"v":1,"requestId":"REQUEST_ID","verb":"status","ok":true,"data":{"run":null},"error":null}"#,
        #"{"v":1,"requestId":"REQUEST_ID","verb":"status","ok":false,"error":{"code":"private-marker","action":"active"}}"#,
        #"{"v":1,"requestId":"REQUEST_ID","verb":"status","ok":false,"error":{"code":"RUN_NOT_FOUND","action":"repair"}}"#
    ])
    func malformedOrUncorrelatedReplyCannotClearActiveSlot(_ frame: String) async throws {
        try await reject(frame)
    }

    @Test func nullIsNotAReceiptForASpecificRun() async throws {
        try await reject(#"{"v":1,"requestId":"REQUEST_ID","verb":"status","ok":true,"data":{"run":null}}"#,
                         runId: UUID().uuidString.lowercased())
    }

    @Test(arguments: ["null", #"{"passed":0,"failed":0,"skipped":2}"#, #"{"passed":1,"failed":1,"skipped":0}"#])
    func exitZeroCannotSubstituteForPassingEvidence(_ counts: String) async throws {
        let id = UUID().uuidString.lowercased()
        let run = """
        {"runId":"\(id)","planId":"10000000-0000-4000-8000-000000000000",\
        "projectId":"20000000-0000-4000-8000-000000000000","moduleId":"30000000-0000-4000-8000-000000000000",\
        "targetRevision":"sha256:\(String(repeating: "a", count: 64))","phase":"finished","terminationConfirmed":true,\
        "startedAt":"2026-12-27T01:02:03.000Z","finishedAt":"2026-12-27T01:02:04.000Z",\
        "outcome":"passed","reasonCode":null,"exitCode":0,"counts":\(counts),"scopeComplete":true}
        """
        try await reject(#"{"v":1,"requestId":"REQUEST_ID","verb":"status","ok":true,"data":{"run":\#(run)}}"#, runId: id)
    }
}
