#!/bin/bash
# Compile the app's actual Swift routes and decoder with a test entry point.
set -euo pipefail
cd "$(dirname "$0")/../.."
cli=${1:-"$PWD/MARU WorkBench.app/Contents/Resources/maru"}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
sed '/^@main struct Maru:App/,$d' Sources/App/Maru.swift > "$temp/Board.swift"
cp Sources/App/Studio.swift "$temp/Studio.swift"
cat >> "$temp/Studio.swift" <<'SWIFT'

@main struct ScreenTests {
    private static func checkInventoryWatch() {
        let watch = InventoryWatch(groups:["/work/si"],external:["/other/tool"],markers:["package.json"],
                                   extensions:[".swift",".csproj"],home:"/home")
        let created = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsFile)
        let removed = UInt32(kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemIsDir)
        let modified = UInt32(kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile)
        for root in ["/work/si/app","/other/tool"] {
            for file in ["main.swift","Sources/main.swift","Sources/App/Main.swift","Sources/App/App.csproj"] {
                precondition(watch.relevant(root+"/"+file,flags:created))
                precondition(!watch.relevant(root+"/"+file,flags:modified))
            }
            for folder in ["Sources","Sources/App"] { precondition(watch.relevant(root+"/"+folder,flags:removed)) }
            for file in ["Sources/App/Deep/Main.swift","Sources/App/notes.txt","Sources/.build/Main.swift","Other/Main.swift"] {
                precondition(!watch.relevant(root+"/"+file,flags:created))
            }
        }
        print("Sources folder watch scope PASS")
    }
    private static func checkDisplayCache() async throws {
        final class Clock: @unchecked Sendable { var now:TimeInterval = 0 }
        let clock = Clock()
        let cache = WorkbenchCache(clock:{clock.now})
        let old = Data("first".utf8), fresh = Data("updated".utf8)
        let inventory = ["inventory"]
        _ = try cache.read("studio",inventory) { old }
        let hit = try cache.read("studio",inventory) { fresh }
        precondition(hit == old)
        clock.now = 15
        let expired = try cache.read("studio",inventory) { fresh }
        precondition(expired == fresh)
        _ = try cache.read("studio",["projects","apply","node"]) { Data() }
        let changed = try cache.read("studio",inventory) { old }
        precondition(changed == old)
        for args in [["plan","a"],["apply","x"],["read"]] {
            _ = try cache.read("ssh",args) { old }
            let next = try cache.read("ssh",args) { fresh }
            precondition(next == fresh)
        }
        for (command,args,ttl) in [("runtime",["status"],60),("ssh",["list"],60),
                                   ("package-catalog",["list","si"],300),("service-center",["si","database"],15),
                                   ("baseline",["llm","probe"],30),("studio",["fleet","status","--catalog"],300)] {
            let valid = Data(#"{"probed":true}"#.utf8)
            _ = try cache.read(command,args) { valid }
            clock.now += Double(ttl-1)
            let beforeExpiry = try cache.read(command,args) { old }
            clock.now += 1
            let reloaded = try cache.read(command,args) { fresh }
            precondition(beforeExpiry == valid && reloaded == fresh)
        }
        let installing = Data(#"{"changing":true}"#.utf8)
        _ = try cache.read("ops",["plan","si"]) { installing }
        let finished = try cache.read("ops",["plan","si"]) { fresh }
        precondition(finished == fresh)
        cache.invalidate()
        let entered = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0)
        let first = Task.detached {
            try cache.read("runtime",["status"]) { entered.signal();release.wait();return old }
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { entered.wait(); continuation.resume() }
        }
        let other = Task.detached { try cache.read("runtime",["status"]) { fresh } }
        for _ in 0..<500 where cache.stats.joined == 0 {try await Task.sleep(nanoseconds:1_000_000)}
        cache.invalidate()
        let after = try cache.read("runtime",["status"]) { fresh }
        release.signal()
        let a = try await first.value, b = try await other.value
        let kept = try cache.read("runtime",["status"]) { old }
        precondition(a == old && b == old && after == fresh && kept == fresh)
        print("Display TTL, mutation bypass, simultaneous requests and in-flight invalidation PASS")
    }
    @MainActor private static func wait(_ model:StudioModel) async throws {
        for _ in 0..<500 {
            if !model.busy { return }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        throw NSError(domain:"MARUTest",code:1)
    }
    @MainActor private static func checkModelSelection(_ model:StudioModel) async throws {
        model.tokenTab = "lab"
        model.load()
        try await wait(model)
        let available = model.models
        precondition(model.rows.contains{$0.buttons.contains{$0.id=="lab-compare"}} == (available.count >= 2),model.message)
        if available.count >= 2 {
            let a = available[0].id, b = available[1].id
            model.chooseModel(a,second:false)
            model.chooseModel(b,second:true)
            model.load()
            try await wait(model)
            precondition(model.modelA == a && model.modelB == b)
            model.plan("lab-compare")
            try await wait(model)
            precondition(model.confirming && model.canApply && model.preview.contains("10~15"),model.message)
            model.chooseModel(b,second:false)
            precondition(!model.confirming && !model.canApply && model.preview.isEmpty)
        } else {
            model.plan("lab-compare")
            precondition(!model.busy && !model.confirming)
            model.plan("lab-sources")
            try await wait(model)
            precondition(model.confirming && model.canApply,model.message)
            model.load()
            precondition(!model.confirming && !model.canApply && model.preview.isEmpty)
            try await wait(model)
        }
        model.tokenTab = "solve"
        model.name = "sample\nERROR: example"
        model.load()
        try await wait(model)
        precondition(!model.confirming && model.rows.contains{$0.buttons.contains{$0.id=="solve-ask"}} == !model.models.isEmpty,model.message)
        if let first = model.models.first {
            model.chooseModel(first.id,second:false)
            model.plan("solve-ask")
            try await wait(model)
            precondition(model.reviewingQuestion && !model.confirming && model.canApply && model.preview.contains("sample"),model.message)
            model.name = "changed"
            precondition(!model.canApply)
            model.updateModels([])
            precondition(!model.reviewingQuestion && model.preview.isEmpty)
        } else {
            model.plan("solve-ask")
            precondition(!model.busy && !model.reviewingQuestion)
        }
        // Exercise model changes even when the isolated home has no OMP accounts.
        let data = Data(#"{"models":[{"id":"one/shared","label":"Shared · one"},{"id":"two/shared","label":"Shared · two"}]}"#.utf8)
        let remote = try JSONDecoder().decode(StudioResult.self,from:data).models!
        model.updateModels(remote)
        precondition(!model.canPlan("solve-ask") && !model.actionOptions("solve-ask").contains("--model-a"))
        model.chooseModel("two/shared",second:false)
        precondition(model.canPlan("solve-ask"))
        model.tokenTab = "lab"
        model.chooseModel("two/shared",second:true)
        precondition(!model.canPlan("lab-compare"))
        model.chooseModel("one/shared",second:true)
        model.updateModels(remote.reversed())
        precondition(model.canPlan("lab-compare"))
        precondition(model.actionOptions("lab-compare") == ["--tab","lab","--model-a","two/shared","--model-b","one/shared"])
        model.tokenTab = "solve"
        precondition(model.actionOptions("solve-ask") == ["--tab","solve","--model-a","two/shared","--stdin"])
        model.updateModels([])
        precondition(!model.canPlan("solve-ask") && model.modelA.isEmpty && model.modelB.isEmpty)
        model.tokenTab = "lab"
        precondition(!model.canPlan("lab-compare"))
        model.updateModels(remote + [.init(id:"apple/on-device",label:"Apple"),.init(id:"local/brain-uncensored",label:"Brain")])
        precondition(model.modelA == "local/brain-uncensored" && model.modelB == "apple/on-device")
        print("OMP model selection, shared options and approval guards PASS ·",available.count,"available")
    }
    @MainActor private static func checkRepair(_ model:StudioModel) async throws {
        let a = model.modelA, b = model.modelB
        model.tokenTab = "repair"
        model.repair = .sample
        model.load()
        try await wait(model)
        precondition(model.rows.contains{$0.title == "원격 LLM 코드 생성과 자체 수정"},model.message)
        precondition(model.actionOptions("repair-run") == ["--tab","repair","--stdin"] && !model.canPlan("repair-delegate"))
        if model.offersRepair("repair-run") {
            model.plan("repair-run")
            try await wait(model)
            precondition(model.reviewingQuestion && model.canApply && model.reviewModel.contains("원격 LLM"),model.message)
            model.repair.problem += "!"
            precondition(!model.reviewingQuestion && !model.canApply && model.preview.isEmpty)
        }
        // Exercise button eligibility and request construction locally, without invoking a model.
        model.rows = [.init(title:"",detail:"",buttons:[.init(id:"repair-run",label:"")],kind:nil,role:nil,alias:nil,status:nil,checked:nil,ready:nil,warning:nil,findings:nil)]
        model.updateModels([.init(id:a,label:"OMP")])
        model.chooseModel(a,second:true)
        precondition(model.fallbackID.isEmpty && !model.canPlan("repair-delegate"))
        let test = #"{"input":{"x":[null,true,"한글"]},"expected":null}"#
        model.repair = RepairDraft(problem:" \n",tests:"[\(test)]")
        precondition(!model.canPlan("repair-run"))
        model.repair.problem = "문제\n두 번째 줄"
        let data = Data(model.repairInput.text.utf8)
        let request = try JSONSerialization.jsonObject(with:data) as! [String:Any]
        let cases = request["tests"] as! [[String:Any]]
        let input = cases[0]["input"] as! [String:Any]
        precondition(request["problem"] as? String == model.repair.problem && cases[0]["expected"] is NSNull)
        precondition((input["x"] as! [Any])[2] as? String == "한글")
        model.repair.problem += String(repeating:"x",count:8192-data.count)
        precondition(model.canPlan("repair-run") && model.repairInput.text.utf8.count == 8192)
        model.repair.problem += "가"
        precondition(!model.canPlan("repair-run"))
        model.repair.problem = "문제"
        for invalid in ["[","[]","{}","[1]",#"[{"input":null}]"#,#"[{"expected":0}]"#,
                        "["+Array(repeating:test,count:33).joined(separator:",")+"]"] {
            model.repair.tests = invalid
            precondition(!model.canPlan("repair-run"))
        }
        model.repair.tests = "["+Array(repeating:test,count:32).joined(separator:",")+"]"
        model.rows[0] = .init(title:"",detail:"",buttons:model.rows[0].buttons + [
            .init(id:"repair-delegate",label:""),.init(id:"repair-clear",label:"")],kind:nil,role:nil,alias:nil,status:nil,checked:nil,ready:nil,warning:nil,findings:nil)
        precondition(model.canPlan("repair-run") && !model.canPlan("repair-delegate"))
        model.chooseModel(a,second:true)
        precondition(model.canPlan("repair-delegate") && model.modelA == a && model.modelB == b)
        precondition(model.actionOptions("repair-delegate") == ["--tab","repair","--model-b",a,"--stdin"])
        precondition(model.actionOptions("repair-run") == ["--tab","repair","--stdin"])
        model.updateModels([])
        precondition(!model.canPlan("repair-delegate") && model.canPlan("repair-run"))
        model.repair = RepairDraft()
        precondition(model.canPlan("repair-clear") && model.actionOptions("repair-clear") == ["--tab","repair"])
        precondition(model.modelA == a && model.modelB == b)
        print("Coding input, byte limits and independent fallback selection PASS")
    }
    @MainActor static func main() async throws {
        let homeURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:homeURL) }
        for tool in ["herdr","omp"] {
            precondition(LaunchTerminal.terminal.arguments(for:tool) == [tool,"terminal"])
            precondition(LaunchTerminal.ghostty.arguments(for:tool) == [tool,"ghostty"])
        }
        let taskInput = TaskPanelDraft()
        for name in ["","main","-task","My Task","한글","a/b","bad\n",String(repeating:"a",count:64)] {
            taskInput.name = name
            precondition(!taskInput.canStart)
        }
        for name in ["a","5-test",String(repeating:"x",count:63)] {
            taskInput.name = name
            precondition(taskInput.canStart)
        }
        let policyFile = homeURL.appendingPathComponent("lulu-policy.json")
        let prefs = homeURL.appendingPathComponent("preferences.plist")
        let policyDraft = LuLuDraft()
        policyDraft.refresh(policyFile:policyFile,preferences:prefs)
        precondition(policyDraft.status == nil && !FileManager.default.fileExists(atPath:policyFile.path))
        try LuLuPolicy.prepareForEditing(policyFile)
        let desired = try LuLuPolicy.read(policyFile)
        precondition(desired.newConnections == .allow && !desired.createRules)
        for action in [0,1] {
            let values: [String:Any] = ["disabled":false,"blockMode":false,"passiveMode":true,"passiveModeRules":0,"passiveModeAction":action]
            try PropertyListSerialization.data(fromPropertyList:values,format:.xml,options:0).write(to:prefs)
            precondition(desired.status(prefs) == (action == 0 ? .matched : .different))
        }
        for (disabled,blocking,status) in [(true,false,LuLuPolicy.Status.disabled),(false,true,.blocking),(false,false,.different)] {
            let settings = ["disabled":disabled,"blockMode":blocking,"passiveMode":false]
            try PropertyListSerialization.data(fromPropertyList:settings,format:.xml,options:0).write(to:prefs)
            policyDraft.refresh(policyFile:policyFile,preferences:prefs)
            precondition(policyDraft.status == status)
        }
        try JSONEncoder().encode(LuLuPolicy(newConnections:.ask,createRules:false)).write(to:policyFile)
        policyDraft.refresh(policyFile:policyFile,preferences:prefs)
        precondition(policyDraft.status == .matched)
        try FileManager.default.removeItem(at:prefs)
        policyDraft.refresh(policyFile:policyFile,preferences:prefs)
        precondition(policyDraft.status == .unavailable)
        try Data("{}".utf8).write(to:policyFile)
        policyDraft.refresh(policyFile:policyFile,preferences:prefs)
        precondition(policyDraft.status == nil)
        precondition((try? LuLuPolicy.read(policyFile)) == nil)
        let source = homeURL.appendingPathComponent(".config/ghostty/themes/Maru")
        try FileManager.default.createDirectory(at:source.deletingLastPathComponent(),withIntermediateDirectories:true)
        let keys = ["background","foreground","cursor-color","cursor-text","selection-background","selection-foreground"] + (0...15).map { "palette = "+String($0) }
        try keys.map { $0+" = #141f27" }.joined(separator:"\n").write(to:source,atomically:true,encoding:.utf8)
        try MaruTheme.apply(home:homeURL)
        let dirURL = homeURL.appendingPathComponent("Library/Application Support/MARU WorkBench/terminal")
        let profileData = try Data(contentsOf:dirURL.appendingPathComponent("Maru.plist"))
        let settings = try PropertyListSerialization.propertyList(from:profileData,format:nil) as! [String:Any]
        precondition(settings.keys.filter{$0.hasPrefix("ANSI")}.count == 16)
        let overlay = try String(contentsOf:dirURL.appendingPathComponent("Maru.conf"),encoding:.utf8)
        precondition(overlay.contains("palette = 15=#141f27") && overlay.contains("font-family = Menlo"))
        let wifi = try JSONDecoder().decode(SSHResult.self,from:Data(#"{"peers":[{"node":"wifi:demo","ip":"192.168.1.2","host":"demo","online":true,"port":2222},{"node":"peer","ip":"100.100.1.2","host":"mini","online":true}]}"#.utf8))
        precondition(wifi.peers?.first?.wireless == true && wifi.peers?.first?.port == 2222 && wifi.peers?.last?.wireless == false)
        let access = AccessModel()
        let snapshot = try JSONDecoder().decode(SSHResult.self,from:Data(query("ssh",["list"]).utf8))
        precondition(snapshot.local != nil && snapshot.tunnel != nil)
        access.target = "old"
        access.remote = ["old"]
        access.resetRemote()
        precondition(access.target.isEmpty && access.remote.isEmpty)
        print("SSH inventory and revocation selection reset PASS")
        let linked = try JSONDecoder().decode(AIEndpoint.self,from:Data(#"{"base":"http://127.0.0.1:8080/v1","device":"local","models":["model"],"auth":true}"#.utf8))
        precondition(linked.models == ["model"] && linked.auth)
        let routes = ["fleet","agents","delivery","security","knowledge","control"]
        precondition(Portfolio.updated(["a","b","c"],"b") == ["b","a","c"])
        precondition(Portfolio.updated(["a","b","c","d","e"],"f") == ["f","a","b","c","d"])
        checkInventoryWatch()
        try await checkDisplayCache()
        let partial = Model()
        partial.refresh { command,_ in
            switch command {
            case "report","network": throw NSError(domain:"Fixture",code:1)
            default: preconditionFailure("Unexpected startup command "+command)
            }
        }
        for _ in 0..<100 where partial.busy { try await Task.sleep(nanoseconds:10_000_000) }
        precondition(!partial.busy && !partial.error.isEmpty && partial.diagnostics == nil)
        partial.loadReadiness { command,_ in
            precondition(command == "readiness")
            return "@chezmoi-dotfiles"
        }
        for _ in 0..<100 where partial.loadingReadiness { try await Task.sleep(nanoseconds:10_000_000) }
        precondition(partial.readiness == "@chezmoi-dotfiles")
        let dashboard = Model()
        precondition(dashboard.attention.isEmpty && dashboard.summary == "점검 대기")
        dashboard.report = "| 이름 | 상태 |\n| --- | --- |\n| A | 활성 |\n| B | 비활성 |\n| C | 조회 불가 |"
        precondition(dashboard.attention.map{$0[0]} == ["B","C"])
        precondition(dashboard.summary == "비활성 1  ·  조회 불가 1")
        dashboard.report = "| 이름 | 상태 |\n| --- | --- |\n| XProtect | 업데이트 필요 |"
        precondition(dashboard.summary == "업데이트 필요 1" && dashboard.attention.count == 1)
        dashboard.report = "| 이름 | 상태 |\n| --- | --- |\n| clamscan | 실행 확인 |"
        precondition(dashboard.summary == "1개 항목 확인 완료" && dashboard.attention.isEmpty)
        dashboard.showPalette()
        dashboard.moveCursor(1)
        precondition(dashboard.cursor == 1)
        dashboard.command = "clamav"
        dashboard.moveCursor(2)
        precondition(dashboard.cursor == 0)
        dashboard.command = "zzz-no-route"
        dashboard.moveCursor(-1)
        precondition(dashboard.cursor == 0)
        dashboard.navigate(15)
        precondition(dashboard.creating && dashboard.tab == 18)
        dashboard.creating = false
        dashboard.navigate(21)
        dashboard.travel(back:true)
        precondition(dashboard.tab == 18 && !dashboard.palette)
        dashboard.travel(back:false)
        precondition(dashboard.tab == 21)
        dashboard.travel(back:true)
        dashboard.navigate(1)
        precondition(dashboard.upcoming.isEmpty)
        precondition(MenuGroup.results(" JDK ").first == 11 && MenuGroup.results(" ").first == 18)
        let draft = ProjectDraft()
        draft.group = "si"
        draft.kind = "egov"
        precondition(draft.command == ["delivery","plan","si-egov","--stdin"])
        draft.group = "personal"
        precondition(draft.kind == "java" && !draft.templates.contains("egov"))
        draft.name = "../invalid"
        precondition(!draft.valid)
        for (fault,parent) in [("health","splash"),("mmproj","qwen4"),("brain-workbench","qwen4"),("trend","")] {
            let rows = ["apple-silicon","splash","health","qwen4","mmproj","brain-workbench","trend","tailscale"].map {
                EnvironmentCheck.Item(id:$0,category:"environment",state:$0 == fault ? "missing":"ready",
                                      detail:"",label:nil,required:!["trend","tailscale"].contains($0),conditional:nil)
            }
            let report = EnvironmentCheck(rows:rows,settings:nil,source:"bundled",profile:"llm",revision:"",token:"",
                                          saved:nil,previous:nil,notice:nil,probed:true,changes:[])
            let required = report.dashboard.filter(\.required)
            precondition(required.map(\.id) == ["apple-silicon","splash","qwen4"])
            precondition(required.filter{$0.state != "ready"}.map(\.id) == (parent.isEmpty ? [] : [parent]))
        }
        let groups = MenuGroup.all
        precondition(MenuGroup.scope(25) == "보안")
        precondition(MenuGroup.matches("SSH 설정")==[17] && MenuGroup.matches("인터넷 계정")==[9])
        let accountData = #"{"accounts":[{"id":"a","label":"Mail","provider":"IMAP","services":[{"id":"mail","label":"메일","active":null,"count":null,"unit":"건","note":""}]}],"notice":"","issue":"일부 서비스 확인 필요"}"#
        let partialAccounts = try JSONDecoder().decode(InternetAccounts.self,from:Data(accountData.utf8))
        precondition(partialAccounts.issue != nil && partialAccounts.accounts.first?.services.first?.amount == "미확인")
        let empty = try JSONDecoder().decode(InternetAccounts.self,from:Data(#"{"accounts":[],"notice":""}"#.utf8))
        precondition(empty.accounts.isEmpty && empty.issue == nil)
        precondition(ReportDocument.warning("갱신 실패 2회") && !ReportDocument.warning("미완료 0회 · 갱신 실패 0회"))
        precondition(ReportDocument.warning("3건 발견") && !ReportDocument.warning("23개 구성요소"))
        let blocks=ReportDocument.parse("# 점검\n| 항목 | 결과 |\n| --- | --- |\n| 방화벽 | 활성 |\n~~~\n# 원문\n~~~")
        guard blocks.count==4,case .code("# 원문")=blocks.last else {preconditionFailure("Markdown 표 또는 코드 구분 실패")}
        let service=InternetAccounts.Service(id:"mail",label:"메일",unit:"건",note:"",active:true,count:0)
        precondition(service.amount=="0건")
        precondition(InternetAccounts.Service(id:"mail",label:"메일",unit:"건",note:"",active:true,count:nil).amount=="미확인")
        precondition(groups.flatMap{$0.destinations.map(\.route)}.sorted() == pages.indices.filter{$0 != 15})
        precondition(groups.first { $0.id == WorkPage.macLLM.rawValue }?.routes.contains(7) == true)
        precondition(MenuGroup.matches("LLM 환경 에이전트 세션 권한") == [WorkPage.permissions.rawValue])
        precondition(MenuGroup.matches("지식관리시스템") == MenuGroup.knowledgeRoutes)
        let details=Model()
        details.navigate(24,path:"/example/a")
        details.navigate(21)
        details.navigate(7,path:"/example/b")
        details.travel(back:true)
        precondition(details.tab==21 && details.projectPath=="/example/a")
        details.travel(back:true)
        precondition(details.tab==24 && details.projectPath=="/example/a")
        details.travel(back:false)
        details.navigate(18)
        precondition(details.projectPath == nil && details.upcoming.isEmpty)
        details.showPalette()
        precondition(details.searchRoutes.prefix(2).elementsEqual([21,24]))
        details.command = " 백업  운영환경 "
        precondition(details.searchRoutes.contains(WorkPage.backup.rawValue))
        details.command = "  SSH    GitLab  "
        precondition(details.searchRoutes == [17])
        precondition(MenuGroup.parent(21)==18 && MenuGroup.parent(28)==28)
        precondition(MenuGroup.matches("모바일 채팅")==[WorkPage.spaces.rawValue])
        let github = GitHubModel()
        github.update("GitHub CLI\ttest-user\n@agents-workbench\n브랜치\tfeature/ui\n미해결 충돌 파일\t2\nPush 대상\t미설정 또는 불일치")
        precondition(github.account=="test-user" && github.repositories.first?.name=="agent-workbench")
        precondition(github.repositories.first?.conflicts==2 && github.repositories.first?.initial==true)
        github.update("GitHub CLI\t인증 또는 연결 확인 필요")
        precondition(github.account.isEmpty && github.repositories.isEmpty)
        for (term,leaf,section) in [("원격 저장소",WorkPage.remote.rawValue,"프로젝트"),("Git 계정",6,"프로젝트"),("필수 저장소",5,"관리")] {
            precondition(MenuGroup.matches(term)==[leaf])
            dashboard.navigate(leaf)
            precondition(groups.first{$0.routes.contains(MenuGroup.parent(leaf))}?.title == section)
        }
        for area in ToolArea.tools + [ToolArea.llm] {
            for route in area.routes {
                if let tab=EnvironmentTab.at(route) { precondition(tab.profile==area.id) }
                precondition(MenuGroup.matches(area.title).contains(route))
            }
        }
        dashboard.travel(back:true)
        precondition(dashboard.tab==6)
        dashboard.travel(back:false)
        precondition(dashboard.tab==5)
        for term in ["eGovFrame JAR","mmproj","Splash API","MARU Trend"] {
            precondition(MenuGroup.matches(term).contains { EnvironmentTab.at($0) != nil })
        }
        precondition(groups.allSatisfy{$0.labels.count == $0.routes.count && $0.routes.first == $0.id})
        precondition(MenuGroup.matches("clamav") == [8])
        precondition(MenuGroup.matches("SSH").contains(17))
        precondition(MenuGroup.matches("원격 SSH").contains(WorkPage.llm.rawValue))
        precondition(MenuGroup.matches("Brain").isEmpty && MenuGroup.matches("Home-Server").isEmpty)
        precondition(MenuGroup.matches("자바없는메뉴").isEmpty)
        for id in pages.indices {
            precondition(MenuGroup.matches(pages[id]).contains(id))
            precondition((StudioPage.at(id) != nil) == ((12...17).contains(id) || (20...26).contains(id)))
        }
        precondition(pages.count==icons.count && MenuGroup.matches("QMD")==[26])
        for term in ["Muse","ChatGPT dots","Claude Duet"] { precondition(MenuGroup.matches(term)==[7]) }
        for (index,key) in routes.enumerated() {
            let route = StudioPage.at(20+index)!
            precondition(route.key == key && route.title == pages[20+index] && route.icon == icons[20+index])
            let dir = URL(fileURLWithPath:CommandLine.arguments[1])
            let buffer = try Data(contentsOf:dir.appendingPathComponent(key+".json"))
            let reply = try JSONDecoder().decode(StudioResult.self,from:buffer)
            let rows = reply.rows!
            precondition(!rows.isEmpty)
            let ids = rows.flatMap{$0.buttons.map{$0.id}}
            precondition(Set(ids).count==ids.count)
            print(route.title,rows.count,"rows",ids.count,"actions")
        }
        let manager = Operations()
        let activePlan = #"{"changing":true,"rows":[{"id":"proton-mail","kind":"앱","status":"설치 가능","target":"/Applications/Proton Mail.app","install":true,"remove":false}],"profile":"personal","token":"","selections":[],"repos":[],"batches":[],"backups":[],"errors":[]}"#
        manager.prepare("personal",["proton-mail","not-in-policy"])
        try manager.display(Data(activePlan.utf8))
        precondition(manager.selected == ["proton-mail"] && !manager.removing)
        manager.selected = ["proton-mail","unknown"]
        try manager.display(Data(activePlan.utf8))
        precondition(manager.plan?.changing == true && manager.selected == ["proton-mail"])
        await manager.watchChanges()
        for _ in 0..<500 where manager.busy {try await Task.sleep(nanoseconds:10_000_000)}
        precondition(manager.plan?.changing == false && !manager.busy,manager.error)
        print("Concurrent operation auto-refresh PASS")
        let model = StudioModel()
        let home = ProcessInfo.processInfo.environment["MARU_TEST_HOME"]!
        let custom = home+"/한글 프로젝트"
        try FileManager.default.createDirectory(atPath:custom,withIntermediateDirectories:true)
        let location = Locations()
        location.update(["set",custom])
        for _ in 0..<500 where location.busy {try await Task.sleep(nanoseconds:10_000_000)}
        precondition(location.current?.root == custom,location.error)
        draft.group = "si"
        draft.kind = "node"
        draft.name = "new-api"
        draft.plan()
        for _ in 0..<500 where draft.busy {try await Task.sleep(nanoseconds:10_000_000)}
        precondition(draft.confirmation && draft.details.contains(custom+"/si/new-api"),draft.error)
        draft.create {name in precondition(name=="new-api")}
        for _ in 0..<500 where draft.busy {try await Task.sleep(nanoseconds:10_000_000)}
        precondition(FileManager.default.fileExists(atPath:custom+"/si/new-api/package.json"),draft.error)
        let project = custom+"/si/sample"
        for key in routes {
            model.select(key)
            try await wait(model)
            precondition(!model.rows.isEmpty, key+" "+model.message)
        }
        model.select("tokens")
        try await wait(model)
        try await checkModelSelection(model)
        try await checkRepair(model)
        model.tokenTab = "solve"
        let existing = custom+"/si/new-api"
        model.folder = existing
        let solve = model.actionOptions("solve-ask")
        precondition(solve.contains("--stdin") && solve.contains(existing) && !solve.contains("--model-b"))
        model.select("delivery")
        try await wait(model)
        model.name = "sample"
        model.plan("si-spring")
        try await wait(model)
        precondition(model.confirming && model.preview.contains(project), model.message)
        precondition(!FileManager.default.fileExists(atPath:project))
        model.confirming = false
        model.apply()
        try await wait(model)
        precondition(FileManager.default.fileExists(atPath:project+"/pom.xml"),model.message)
        model.select("containers",project)
        try await wait(model)
        precondition(model.section == "files" && model.rows.contains{$0.title == "프로젝트 파일"},model.message)
        precondition(StudioModel.removesContainer("Docker-rm-id") && !StudioModel.removesContainer("deploy-rm-0"))
        let configDraft = FileDraft()
        for verb in ["read","check","save"] {
            configDraft.run(verb,project,"compose.yaml")
            for _ in 0..<500 where configDraft.busy { try await Task.sleep(nanoseconds:10_000_000) }
            precondition(!configDraft.busy && configDraft.ready,configDraft.notice)
            if verb == "check" { precondition(configDraft.comparison?.contains("+services:") == true,configDraft.notice) }
        }
        precondition(FileManager.default.fileExists(atPath:project+"/compose.yaml"),configDraft.notice)
        print("Container file preview, save and routing PASS")
        model.select("knowledge",project)
        try await wait(model)
        model.name = "Java"
        model.plan("find")
        try await wait(model)
        precondition(model.confirming,model.message)
        model.confirming = false
        model.apply()
        try await wait(model)
        precondition(model.message.contains("README.md"),model.message)
        model.plan("find")
        model.select("agents",project)
        model.select("knowledge",project)
        try await wait(model)
        precondition(!model.confirming && model.preview.isEmpty)
        model.apply()
        precondition(!model.busy)
        model.select("agents",project)
        model.select("security",project)
        try await wait(model)
        precondition(model.rows.contains{$0.kind=="report" && $0.buttons.contains{$0.id=="report-7"}},model.message)
        for args in [["-c","user.name=Test","-c","user.email=test@example.invalid","commit","--allow-empty","-m","first"],["worktree","add","-b","feature/login",custom+"/si/별도 작업"]] {
            let git = Process()
            git.executableURL = URL(fileURLWithPath:"/usr/bin/git")
            git.arguments = ["-C",project,"-c","core.hooksPath=/dev/null"] + args
            git.environment = ["HOME":home,"PATH":"/usr/bin:/bin"]
            try git.run()
            git.waitUntilExit()
            precondition(git.terminationStatus == 0)
        }
        let inventory = try JSONDecoder().decode(Inventory.self,from:Data(query("studio",["inventory"]).utf8))
        precondition(Set(inventory.projects.map{$0.path}) == [custom+"/si/new-api",project],String(describing:inventory.projects.map{$0.name+" "+String($0.worktrees.count)}))
        let parent = inventory.projects.first{$0.path == project}!
        precondition(parent.linkedCount == 1 && parent.worktrees.first?.primary == true)
        precondition(parent.matches("feature/login") && parent.matches("별도 작업"))
        print("Project worktree grouping and search PASS")
        location.update(["reset"])
        for _ in 0..<500 where location.busy {try await Task.sleep(nanoseconds:10_000_000)}
        precondition(location.current?.root == home+"/Developer" && FileManager.default.fileExists(atPath:project))
        print("Project settings, creation, inventory and reset PASS")
        var checks = 0
        for key in ["security","access","java","database","containers"] {
            model.select(key)
            try await wait(model)
            let installs = model.rows.flatMap{$0.buttons}.filter{$0.id.hasPrefix("install-")}
            for button in installs {
                model.plan(button.id)
                try await wait(model)
                precondition(model.confirming && (model.preview.contains("/Applications/") || model.preview.contains("/opt/homebrew/")),button.id+" "+model.message)
                model.confirming = false
                checks += 1
            }
        }
        print("Swift installation previews",checks,"PASS")
        print("6 Swift models, approval, stdin, creation, retrieval and rapid switching PASS")
    }
}
SWIFT
for key in fleet agents delivery security knowledge control; do
    "$cli" studio "$key" status > "$temp/$key.json"
done
# Maru.swift와 Studio.swift는 위에서 만든 검사용 사본으로 대신한다.
views=()
for file in Sources/App/*.swift; do
    case "$file" in */Maru.swift|*/Studio.swift) ;; *) views+=("$file") ;; esac
done
swiftc -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "${TMPDIR:-/tmp}/maru-cache" "$temp/Board.swift" "$temp/Studio.swift" "${views[@]}" -o "$temp/routes"
mkdir "$temp/home"
export MARU_TEST_HOME="$(cd "$temp/home" && pwd -P)"
export MARU_TEST_CLI="$cli"
cat > "$temp/maru" <<'LAUNCH'
#!/bin/bash
export HOME="$MARU_TEST_HOME"
exec "$MARU_TEST_CLI" "$@"
LAUNCH
chmod 700 "$temp/maru"
"$temp/routes" "$temp"
