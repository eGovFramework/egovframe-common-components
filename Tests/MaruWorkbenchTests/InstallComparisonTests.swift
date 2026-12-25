import Foundation
import Testing
@testable import MaruWorkbench

struct InstallComparisonTests {
    @Test func onlyVerifiedActionableAbsencesCanBeSelected() throws {
        let data = Data(#"""
        {
          "profile":"personal", "token":"snapshot", "repos":[], "batches":[], "backups":[], "errors":[],
          "rows":[
            {"id":"gone","presence":"missing","install":true,"remove":false,"status":"설치 가능","kind":"CLI","target":"gone"},
            {"id":"offline","presence":"unknown","install":false,"remove":false,"status":"확인 불가","kind":"CLI","target":"offline"},
            {"id":"existing","presence":"installed","version":"2","install":false,"remove":true,"status":"MARU 관리","kind":"CLI","target":"existing"},
            {"id":"extra","presence":"installed","version":"1","install":false,"remove":true,"status":"MARU 관리","kind":"CLI","target":"extra"},
            {"id":"external","presence":"installed","version":"2","install":false,"remove":false,"status":"외부 관리","kind":"CLI","target":"external"}
          ],
          "selections":[
            {"id":"latest","total":4,"missing":["gone"],"skipped":["offline","retired"],"packages":["gone","offline","retired","existing"],"versions":{"existing":"1"}},
            {"id":"legacy","total":1,"missing":[],"skipped":[],"packages":["existing"]}
          ]
        }
        """#.utf8)
        let plan = try JSONDecoder().decode(InstallPlan.self, from: data)
        let latest = plan.comparison(with: plan.selections[0])
        #expect(latest.missing == ["gone"])
        #expect(latest.changed == ["existing"])
        #expect(latest.unknown == ["offline", "retired"])
        #expect(latest.added == ["extra"])
        let legacy = plan.comparison(with: plan.selections[1])
        #expect(legacy.changed.isEmpty)
        #expect(legacy.unknown == ["existing"])
    }
}
