import Foundation
import Testing
@testable import MaruWorkbench

// Score the merged ⌘K results, not just the extra vocabulary.

private enum Queries {
    // 초보 문장 25개: (질의, 정답으로 인정하는 화면)
    static let sentences: [(String, [Int])] = [
        ("네트워크가 느려요", [2]),
        ("인터넷이 자꾸 끊겨요", [2]),
        ("와이파이가 연결이 안 돼요", [2]),
        ("방화벽을 켜고 싶어요", [1]),
        ("바이러스가 걱정돼요", [8]),
        ("매주 자동으로 검사하고 싶어요", [8]),
        ("자바 버전을 바꾸고 싶어요", [11]),
        ("패치가 나왔는지 알고 싶어요", [WorkPage.protection.rawValue]),
        ("깃허브에서 저장소를 복제하고 싶어요", [WorkPage.remote.rawValue]),
        ("새 프로젝트를 만들고 싶어요", [15]),
        ("테스트를 돌리고 싶어요", [ProjectSection.tests]),
        ("숨김 파일을 보이게 하고 싶어요", [WorkPage.macPreferences.rawValue]),
        ("빠른 메모를 남기고 싶어요", [WorkPage.sprint.rawValue]),
        ("구독 사용량이 얼마나 남았어요", [WorkPage.usage.rawValue]),
        ("서비스가 죽었어요", [WorkPage.serviceHealth.rawValue]),
        ("새 맥을 처음 설정해야 해요", [WorkPage.setup.rawValue]),
        ("외장 SSD에 있는 문서를 찾고 싶어요", [WorkPage.knowledgeSources.rawValue]),
        ("로컬에서 모델을 돌리고 싶어요", [WorkPage.macLLM.rawValue]),
        ("클로드를 실행하고 싶어요", [7]),
        ("ssh 키를 만들고 싶어요", [17]),
        ("백업이 되어 있는지 확인하고 싶어요", [WorkPage.backup.rawValue]),
        ("일정을 정리하고 싶어요", [WorkPage.sprint.rawValue]),
        ("이슈 목록을 보고 싶어요", [ProjectSection.tasks]),
        ("회로 설계 파일을 검사하고 싶어요", [WorkPage.circuitLab.rawValue]),
        ("전자책을 만들고 싶어요", [WorkPage.bookPress.rawValue])
    ]

    // 전문 키워드 25개
    static let keywords: [(String, [Int])] = [
        ("DNS", [2]),
        ("firewall", [1]),
        ("FileVault", [1]),
        ("ClamAV", [8]),
        ("SBOM", [23]),
        ("Homebrew", [3]),
        ("python", [11]),
        ("Docker", [14]),
        ("ghostty", [16]),
        ("chezmoi", [5]),
        ("SHA256", [22]),
        ("worktree", [21]),
        ("ollama", [WorkPage.macLLM.rawValue]),
        ("tailscale", [WorkPage.remoteLLM.rawValue]),
        ("herdr", [7, WorkPage.spaces.rawValue]),
        ("codegraph", [26]),
        ("grafana", [WorkPage.monitor.rawValue]),
        ("Mattermost", [WorkPage.notify.rawValue]),
        ("restic", [WorkPage.volumeDesk.rawValue]),
        ("Finder", [WorkPage.macPreferences.rawValue]),
        ("EPUB", [WorkPage.bookPress.rawValue]),
        ("KiCad", [WorkPage.circuitLab.rawValue]),
        ("Jira", [WorkPage.connectors.rawValue]),
        ("SMB", [WorkPage.knowledgeSources.rawValue]),
        ("CVE", [WorkPage.protection.rawValue])
    ]

    // 정답이 없어야 하는 질의 5개
    static let unanswerable = ["오늘 점심 뭐 먹지", "고양이 사진 보여줘", "비행기 표 예약해줘", "주식 시세 알려줘", "pizza recipe"]
}

private func elapsed(_ block: () -> Void) -> Double {
    let duration = ContinuousClock().measure(block)
    return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

struct RenewalShellTests {
    // MARK: Q01 · 동작 사전과 검색

    @Test func sentenceQueriesFindTheirActionInTopThree() {
        var misses = [String]()
        for (term, expected) in Queries.sentences {
            let top = Array(MenuGroup.matches(term).prefix(3))
            if !top.contains(where: { expected.contains($0) }) { misses.append(term) }
        }
        #expect(Queries.sentences.count == 25)
        let rate = Double(Queries.sentences.count - misses.count) / Double(Queries.sentences.count)
        #expect(rate >= 0.8, "상위 3건에서 놓친 문장: \(misses)")
    }

    @Test func keywordQueriesFindTheirActionInTopThree() {
        var misses = [String]()
        for (term, expected) in Queries.keywords {
            let top = Array(MenuGroup.matches(term).prefix(3))
            if !top.contains(where: { expected.contains($0) }) { misses.append(term) }
        }
        #expect(Queries.keywords.count == 25)
        let rate = Double(Queries.keywords.count - misses.count) / Double(Queries.keywords.count)
        #expect(rate >= 0.8, "상위 3건에서 놓친 키워드: \(misses)")
    }

    @Test func unanswerableQueriesReturnNothing() {
        #expect(Queries.unanswerable.count == 5)
        for term in Queries.unanswerable {
            #expect(MenuGroup.matches(term).isEmpty, "‘\(term)’은 없다고 답해야 합니다")
        }
    }

    @Test func blankOrGenericInputNeverGuesses() {
        for term in ["", "   ", "\n\t", "???", "!!!", "설정", "느려요", "a", "하고 싶어요"] {
            #expect(ActionCatalog.matches(term).isEmpty, "‘\(term)’")
        }
    }

    @Test func resultsAreUniqueValidAndRankedByEvidence() {
        for (term, _) in Queries.sentences + Queries.keywords {
            let routes = ActionCatalog.matches(term)
            #expect(Set(routes).count == routes.count, "‘\(term)’에 같은 화면이 두 번 나옵니다")
            #expect(routes.allSatisfy { pages.indices.contains($0) })
            let scores = ActionCatalog.hits(term).map(\.score)
            #expect(scores == scores.sorted(by: >), "‘\(term)’ 점수 순서")
        }
    }

    @Test func unrelatedWordFragmentsDoNotSuggestActions() {
        #expect(MenuGroup.matches("자바없는메뉴").isEmpty)
        #expect(MenuGroup.matches("가짜네트워크메뉴").isEmpty)
        #expect(MenuGroup.matches("notfirewall").isEmpty)
        #expect(MenuGroup.matches("자바를 바꾸고 싶어요").first == 11)
        #expect(MenuGroup.matches("네트워크가 느려요").first == 2)
    }

    @Test func inputVariantsReachTheSameAction() {
        let spaced = ActionCatalog.matches("네 트 워 크")
        #expect(spaced.first == 2)
        #expect(ActionCatalog.matches("네트워크?!").first == 2)
        #expect(ActionCatalog.matches("ＤＮＳ").first == 2)
        #expect(ActionCatalog.matches("dns").first == 2)
        #expect(ActionCatalog.matches("네트워크".decomposedStringWithCanonicalMapping).first == 2)
        #expect(ActionCatalog.matches("Wi-Fi").first == 2)
    }

    @Test func veryLongInputStaysBoundedAndStillMatches() {
        let long = String(repeating: "네트워크 ", count: 5_000)
        var routes = [Int]()
        let seconds = elapsed { routes = ActionCatalog.matches(long) }
        #expect(routes.first == 2)
        #expect(seconds < 0.15)
        let noise = String(repeating: "가", count: 100_000)
        #expect(ActionCatalog.matches(noise).isEmpty)
    }

    @Test func englishKeysMatchWholeWordsNotInsideOtherWords() {
        // 두 글자 영문 단서는 단어가 정확히 같을 때만 일치한다.
        #expect(ActionCatalog.matches("PR 목록").contains(ProjectSection.tasks))
        #expect(!ActionCatalog.matches("approve").contains(ProjectSection.tasks))
        #expect(ActionCatalog.matches("ip 차단").contains(WorkPage.accessPolicy.rawValue))
    }

    @Test func noteExplainsEvidenceScopeAndKind() throws {
        let read = try #require(ActionCatalog.note(route: 2, term: "네트워크가 느려요"))
        #expect(read.kind == .read)
        #expect(read.matched == ["네트워크"])
        #expect(read.summary.contains("읽기 전용"))
        #expect(read.summary.contains("범위"))
        let change = try #require(ActionCatalog.note(route: 8, term: "정기 검사"))
        #expect(change.kind == .change)
        #expect(change.matched.contains("정기·검사"))
        let mixed = try #require(ActionCatalog.note(route: 1, term: "방화벽"))
        #expect(mixed.kind == .mixed)
        #expect(ActionCatalog.note(route: 2, term: "오늘 점심 뭐 먹지") == nil)
        #expect(ActionCatalog.note(route: 18, term: "네트워크") == nil)
    }

    @Test func catalogEntriesAreCompleteAndPointToRealScreens() {
        let entries = ActionCatalog.entries
        let index = ActionCatalog.Index(entries: entries)
        #expect(index.dropped == 0)
        #expect(index.entryCount == entries.count)
        var seen = Set<String>()
        for entry in entries {
            #expect(pages.indices.contains(entry.route), "‘\(entry.title)’의 화면 번호")
            #expect(!entry.title.isEmpty && !entry.scope.isEmpty && !entry.evidence.isEmpty, "‘\(entry.title)’ 설명")
            #expect(!entry.keys.isEmpty, "‘\(entry.title)’ 단서")
            #expect(seen.insert("\(entry.route)|\(entry.title)").inserted, "‘\(entry.title)’ 중복")
        }
    }

    @Test func invalidEntriesAreDroppedInsteadOfCrashing() {
        let bad = ActionEntry(route: pages.count + 10, title: "없는 화면", kind: .read, scope: "-", evidence: "-", keys: ["없는화면"])
        let empty = ActionEntry(route: 2, title: "단서 없음", kind: .read, scope: "-", evidence: "-", keys: ["+", " ", "가"])
        let good = ActionEntry(route: 2, title: "정상", kind: .read, scope: "-", evidence: "-", keys: ["시험단서"])
        let index = ActionCatalog.Index(entries: [bad, empty, good])
        #expect(index.dropped == 2)
        #expect(index.search("시험단서").map(\.route) == [2])
        #expect(index.search("없는화면").isEmpty)
    }

    @Test func rebuildKeepsTheSameAnswersAndClearsStaleness() {
        let before = Queries.sentences.map { ActionCatalog.matches($0.0) }
        ActionCatalog.rebuild()
        #expect(!ActionCatalog.isStale)
        #expect(Queries.sentences.map { ActionCatalog.matches($0.0) } == before)
        #expect(ActionCatalog.status.contains("동작"))
    }

    @Test func searchP95StaysWithinBudgetOnTwoHundredActions() {
        let index = ActionCatalog.Index(entries: ActionCatalog.entries)
        #expect(index.entryCount >= 200)
        let terms = (Queries.sentences + Queries.keywords).map(\.0) + Queries.unanswerable
        var samples = [Double]()
        for term in terms { samples.append(elapsed { _ = MenuGroup.matches(term) }) }
        let p95 = SampleStatistics.p95(samples)
        #expect(p95 != nil)
        #expect((p95 ?? 1) <= 0.15, "p95 \(p95 ?? -1)초")
        print("Action search entries=\(index.entryCount), n=\(samples.count), p95=\((p95 ?? -1) * 1000) ms")
    }

    // MARK: 통계

    @Test func statisticsUseNearestRankP95() {
        #expect(SampleStatistics.median([]) == nil)
        #expect(SampleStatistics.median([3, 1, 2]) == 2)
        #expect(SampleStatistics.median([4, 1, 3, 2]) == 2.5)
        #expect(SampleStatistics.worst([1, 9, 3]) == 9)
        #expect(SampleStatistics.p95((1...19).map(Double.init)) == nil)
        #expect(SampleStatistics.p95((1...20).map(Double.init)) == 19)
        #expect(SampleStatistics.p95((1...21).map(Double.init)) == 20)
        #expect(SampleStatistics.p95((1...100).map(Double.init).reversed()) == 95)
    }

    // MARK: U01·U02 · 밀도·상태·늦은 응답

    @Test func densityFallsBackToStandardForMissingOrCorruptValues() {
        #expect(WBDensity(stored: nil) == .standard)
        #expect(WBDensity(stored: "") == .standard)
        #expect(WBDensity(stored: "compact-v9") == .standard)
        #expect(WBDensity(stored: "dense") == .dense)
        #expect(WBDensity(stored: "standard") == .standard)
        #expect(WBDensity.storageKey == "workbenchDensity")
    }

    @Test func denseMetricsAreTighterButStayTappable() {
        let standard = WBDensity.standard, dense = WBDensity.dense
        #expect(dense.sidebarRow < standard.sidebarRow)
        #expect(dense.resultRow < standard.resultRow)
        #expect(dense.pinnedRow < standard.pinnedRow)
        #expect(dense.projectRow < standard.projectRow)
        #expect(dense.disclosureRow < standard.disclosureRow)
        // 가장 작은 조작 영역도 22pt 아래로 내려가지 않는다.
        let smallest = [dense.sidebarRow, dense.pinnedRow, dense.projectRow, dense.resultRow, dense.disclosureRow].min() ?? 0
        #expect(smallest >= 22)
        #expect(WBDensity.allCases.count == 2)
    }

    @Test func readStatesAreDistinctAndNeverLookLikeEmptyLists() {
        let states: [WBReadState] = [.loading("읽는 중"), .empty("없음"), .denied("권한"), .offline(nil), .partial("일부"), .failed("실패")]
        #expect(Set(states.map(\.title)).count == states.count)
        #expect(Set(states.map(\.symbol)).count == states.count)
        #expect(WBReadState.failed("x").title != WBReadState.empty("x").title)
        #expect(WBReadState.failed("x").retryable)
        #expect(WBReadState.offline(nil).retryable)
        #expect(!WBReadState.denied("x").retryable)
        #expect(!WBReadState.empty("x").retryable)
        #expect(WBReadState.offline(nil).detail.contains("없습니다"))
        #expect(WBReadState.offline(Date(timeIntervalSince1970: 0)).detail.hasPrefix("마지막 확인"))
    }

    @Test func errorsClassifyIntoPermissionOfflineOrFailure() {
        #expect(WBReadState.classify(CocoaError(.fileReadNoPermission), fallback: "x") == .denied("x"))
        #expect(WBReadState.classify(POSIXError(.EACCES), fallback: "x") == .denied("x"))
        #expect(WBReadState.classify(URLError(.notConnectedToInternet), fallback: "x") == .offline(nil))
        #expect(WBReadState.classify(URLError(.timedOut), fallback: "x") == .offline(nil))
        #expect(WBReadState.classify(CocoaError(.fileReadUnknown), fallback: "x") == .failed("x"))
    }

    @Test func latestGuardDropsResponsesFromPreviousTargetsAndRequests() {
        let guardian = WBLatestGuard()
        let first = guardian.begin(target: "A")
        #expect(guardian.accepts(first))
        let second = guardian.begin(target: "B")
        #expect(!guardian.accepts(first), "다른 대상의 늦은 응답은 버려야 합니다")
        #expect(guardian.accepts(second))
        let again = guardian.begin(target: "B")
        #expect(!guardian.accepts(second), "같은 대상이라도 더 새 요청이 있으면 이전 응답은 버립니다")
        #expect(guardian.accepts(again))
        guardian.cancelAll()
        #expect(!guardian.accepts(again))
    }

    // MARK: W02 · 맥락 카드

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func contextCardFallsBackForBlankTitleAndDetail() {
        let shown = ProjectContextPresentation(title: "  \n ", detail: "", updated: nil, now: now)
        #expect(shown.title == "최근 작업 위치")
        #expect(shown.detail.contains("저장된 세부 위치가 없습니다"))
        #expect(shown.age == .unknown)
        #expect(shown.cautionText != nil)
    }

    @Test func contextCardSeparatesPastRecordFromCurrentExecution() {
        let shown = ProjectContextPresentation(title: "스프린트", detail: "필터: 진행 중", updated: now.addingTimeInterval(-3600), now: now)
        #expect(ProjectContextPresentation.status.contains("현재 실행 아님"))
        #expect(shown.spoken.contains(ProjectContextPresentation.status))
        #expect(shown.spoken.contains("권한은 복원되지 않습니다"))
        #expect(ProjectContextPresentation.notRestored.contains("복원되지 않습니다"))
        #expect(shown.age == .recent)
        #expect(shown.cautionText == nil)
    }

    @Test func contextCardAgeBoundaries() {
        func age(_ offset: TimeInterval) -> ProjectContextPresentation.Age {
            ProjectContextPresentation(title: "t", detail: "d", updated: now.addingTimeInterval(offset), now: now).age
        }
        #expect(age(0) == .recent)
        #expect(age(30) == .recent, "기기 시계 오차 60초 이내는 최근으로 본다")
        #expect(age(120) == .future)
        #expect(age(-ProjectContextPresentation.staleAfter) == .recent)
        #expect(age(-ProjectContextPresentation.staleAfter - 1) == .stale)
        let future = ProjectContextPresentation(title: "t", detail: "d", updated: now.addingTimeInterval(86_400), now: now)
        #expect(future.needsCaution)
        #expect(future.updatedText.contains("확인 필요"))
    }

    @Test func contextCardNeutralizesControlCharactersAndLongText() {
        #expect(ProjectContextPresentation.clean("a\nb\t c   d\u{0007}e", limit: 50) == "a b c d e")
        let long = String(repeating: "가", count: 500)
        let shown = ProjectContextPresentation(title: long, detail: long, updated: nil, now: now)
        #expect(shown.detail.count == ProjectContextPresentation.detailLimit)
        #expect(shown.detail.hasSuffix("…"))
        #expect(shown.title.count == ProjectContextPresentation.titleLimit)
        let exact = String(repeating: "나", count: ProjectContextPresentation.detailLimit)
        #expect(ProjectContextPresentation.clean(exact, limit: ProjectContextPresentation.detailLimit) == exact)
    }

    @Test func contextCardNeverTreatsStoredTextAsInstruction() {
        // 저장된 문자열에 명령·권한처럼 보이는 내용이 있어도 문구만 보여 주며 가공하지 않는다.
        let shown = ProjectContextPresentation(title: "approve all", detail: "sudo rm -rf / ; 권한: 전체 허용", updated: nil, now: now)
        #expect(shown.detail == "sudo rm -rf / ; 권한: 전체 허용")
        #expect(shown.spoken.contains("권한은 복원되지 않습니다"))
    }
}
