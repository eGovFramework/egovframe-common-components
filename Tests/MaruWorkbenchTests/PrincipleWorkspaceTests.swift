import Combine
import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct PrincipleWorkspaceTests {
    @Test func independentReviewCannotBeSelfSignedOrDelegatedToBot() {
        #expect(!PrincipleHypothesis.independent(reviewer: "Ａlice", author: "A LI CE"))
        #expect(!PrincipleHypothesis.independent(reviewer: "하 루", author: "작성자"))
        #expect(!PrincipleHypothesis.independent(reviewer: "MARU", author: "작성자"))
        #expect(PrincipleHypothesis.independent(reviewer: "검토자", author: "작성자"))
    }

    @Test func revisionsCannotOverwriteAnotherWindowOrReplaceUnreadableHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = PrincipleArchiveFile(directory: directory)
        let first = PrincipleWorkspace(file: file), stale = PrincipleWorkspace(file: file)
        first.update { $0.enable("local", true) }
        stale.update { $0.enable("second", true) }
        #expect(!stale.issue.isEmpty)
        #expect(try file.read().projects == ["local"])
        let path = directory.appendingPathComponent("reviews.json")
        let damaged = Data("{invalid".utf8)
        try damaged.write(to: path)
        let reopened = PrincipleWorkspace(file: file)
        #expect(!reopened.readError.isEmpty)
        reopened.update { $0.enable("local", true) }
        #expect(try Data(contentsOf: path) == damaged)
    }

    @Test func realPassagesToLocalSprintThenCorrectedNoticeCannotReviveAfterRestart() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("documents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try await KnowledgePaths.$overrideRoot.withValue(base.appendingPathComponent("catalog")) {
            let rows = ["공지A 독립 장비 6건/시간", "공지B 독립 장비 7건/시간", "공지C 공유 장비 4건/시간 실패"]
            for (i, text) in rows.enumerated() { try Data(text.utf8).write(to: folder.appendingPathComponent("notice-\(i).md")) }
            let source = KnowledgeSource(name: "검사", folder: try await KnowledgeVolume.register(folder), policy: .local)
            var catalog = KnowledgeCatalog()
            try catalog.put(source)
            let progress = try await KnowledgeIndex.update(source) { _ in }
            catalog.records[source.id] = KnowledgeRecord(completed: Date(), progress: progress)
            try KnowledgeCatalogFile(directory: KnowledgePaths.root).write(catalog, replacing: KnowledgeCatalog())
            let library = KnowledgeStore()
            library.refresh()
            for await pending in library.$reconnecting.values where !pending.contains(source.id) { break }
            let hits = try await KnowledgeIndex.search(source, query: "장비", limit: 10)
            try #require(hits.count == 3)
            let expertFolder = base.appendingPathComponent("expert")
            let expert = ExpertSession(directory: expertFolder)
            let target = ExpertTarget(domain: .network, project: "이 Mac", projectID: "", commit: "", build: "", environment: "시험")
            let rules = ExpertEngine.rules(.network)
            let facts = rules.rules.map { ExpertFact(target: target, ruleID: $0.id, state: .pass, observed: "테스트 대상", date: Date()) }
            let report = ExpertEngine.evaluate(target: target, rules: rules, facts: facts, at: Date())
            var archive = ExpertArchive()
            try archive.append(report)
            try ExpertArchiveFile(directory: expertFolder).save(archive, replacing: ExpertArchive())
            let model = PrincipleWorkspace()
            model.update { $0.enable("local", true) }
            model.attach(report)
            model.study.problem.goal = "검토 통과량"
            model.study.problem.baseline = "4"; model.study.problem.objective = "6"
            model.study.problem.unit = "건/시간"; model.study.problem.period = "1시간"
            model.study.problem.constraints = "시험만"; model.study.problem.exclusions = "운영"
            for hit in hits {
                var item = PrincipleCase(.init(hit: hit, sourceName: source.name, policy: source.policy))
                let negative = hit.text.contains("실패")
                item.basis = .measurement; item.outcome = negative ? .failure : .success
                item.action = "동시 실행"; item.conditions = negative ? "공유 장비" : "독립 장비"
                item.comparison = "단일 실행"; item.confounders = "캐시"; item.result = negative ? "4건/시간" : "6건/시간"
                model.study.cases.append(item)
            }
            model.study.hypothesis = PrincipleEngine.suggest(model.study)
            model.study.hypothesis.author = "A"; model.study.hypothesis.reviewer = "B"; model.study.hypothesis.differences = "없음"
            await model.save(expert, library)
            let entry = try #require(model.entry)
            try #require(entry.assessment.decision == .trial, "\(entry.assessment.reasons)")
            let flow = PrincipleExperimentFlow(study: entry.study, assessment: entry.assessment, store: SprintStore(directory: base.appendingPathComponent("tasks")), project: "")
            func authorize() async throws { try await model.authorize(entry.study, project: "", expert: expert, library: library) { true } }
            await #expect(throws: KnowledgeIssue.self) { try await model.authorize(entry.study, project: "", expert: expert, library: library) { false } }
            let plan = PrincipleExperiment.Plan(scope: "시험", control: "단일", method: "통과량", threshold: "6", stop: "비용 초과", rollback: "단일 설정")
            try await flow.apply(.approve(plan), authorize: authorize, recorded: { _,_,_ in })
            let approved = try #require(flow.current)
            try await flow.apply(.start(approved), authorize: authorize, recorded: { _,_,_ in })
            let active = try #require(flow.current)
            let corrected = folder.appendingPathComponent("notice-0.md")
            try Data("공지A 정정".utf8).write(to: corrected)
            await model.refresh(expert, library, all: true)
            #expect(model.unavailable.count == 1)
            await #expect(throws: KnowledgeIssue.self) { try await authorize() }
            try await flow.apply(.stop(active, "정정"), authorize: authorize, recorded: { _,_,_ in })
            let next = PrincipleWorkspace()
            next.reconcile(flow.store.data)
            let first = next.archive.queue.items
            next.reconcile(flow.store.data)
            #expect(next.archive.queue.items == first && first.contains { $0.resultTask == active.taskID })
            next.load(entry.study)
            try Data(rows[0].utf8).write(to: corrected)
            await next.refresh(expert, library)
            #expect(next.assessment.decision != .trial)
            let lost = try #require(next.unavailable.first)
            PrincipleCases.remove(lost, from: &next.study)
            #expect(next.study.hypothesis == PrincipleHypothesis())
            #expect(flow.store.data.tasks.count == 1)
            #expect(try ExpertArchiveFile(directory: expertFolder).read() == archive)
            next.update { $0.enable("local", false) }
            #expect(PrincipleWorkspace().archive.head(entry.study.id)?.expired == true)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARU_UI_REVIEW"] == "1"))
    func heldOutRealIndexesAndPolicyGates() async throws {
        for domain in ExpertDomain.allCases {
            let result = try await PrincipleEvaluation.run(domain, split: .evaluation)
            let failed = result.samples.filter { !$0.passed }
            print("PR08 \(domain.rawValue): \(result.samples.count - failed.count)/\(result.samples.count) · \(failed.first?.id ?? "OK")")
            #expect(result.eligible, "\(domain.rawValue) \(failed.first?.assessment.reasons ?? [])")
        }
    }
}
