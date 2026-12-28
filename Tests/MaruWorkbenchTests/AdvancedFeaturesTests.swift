import Testing
import Foundation
@testable import MaruWorkbench

struct AdvancedFeaturesTests {
    // 고급 기능 OFF: 고급 라우트가 검색 결과에서 감춰지지 않는다(검색은 고급과 무관하게 동작).
    @Test @MainActor func advancedRoutesStaySearchableWhenAdvancedOff() throws {
        let defaults = UserDefaults(suiteName: "advanced-off-test")!
        defaults.removePersistentDomain(forName: "advanced-off-test")
        let model = Model(defaults: defaults, advancedDefault: false)
        #expect(model.advanced == false)
        // 회로·PCB(고급 라우트)는 검색으로 항상 열린다.
        #expect(MenuGroup.results("회로").contains(WorkPage.circuitLab.rawValue))
        #expect(MenuGroup.matches("회로").contains(WorkPage.circuitLab.rawValue))
        // 고급 OFF 상태에서도 검색 스코프가 라우트를 반환한다.
        model.searchScope = ""
        model.command = "회로"
        #expect(model.searchRoutes.contains(WorkPage.circuitLab.rawValue))
    }

    // 고급 OFF에서 고급 라우트 목록(사이드바 필터)이 감춤 목록과 일치하는지.
    @Test func advancedRoutesListIsStable() throws {
        #expect(MenuGroup.advancedRoutes.contains(WorkPage.circuitLab.rawValue))
        #expect(MenuGroup.advancedRoutes.contains(WorkPage.remote.rawValue) == false)
        #expect(MenuGroup.hides(WorkPage.circuitLab.rawValue))
        #expect(!MenuGroup.hides(WorkPage.sprint.rawValue))
    }

    // 고급 OFF 저장/복원: UserDefaults에 advancedFeatures=false가 저장되고 재시작 시 유지된다.
    @Test @MainActor func advancedTogglePersistsAcrossRelaunch() throws {
        let defaults = UserDefaults(suiteName: "advanced-persist-test")!
        defaults.removePersistentDomain(forName: "advanced-persist-test")
        let model = Model(defaults: defaults, advancedDefault: true)
        #expect(model.advanced == true)
        model.advanced = false
        let relaunched = Model(defaults: defaults)
        #expect(relaunched.advanced == false)
    }
}

// 통합 그룹 "지식·판단": 검색 스코프와 라우트 일관성.
extension AdvancedFeaturesTests {
    @Test func mergedKnowledgeGroupRoutesAreConsistent() throws {
        #expect(MenuGroup.mergedKnowledge.title == "지식·판단")
        #expect(MenuGroup.scope(WorkPage.expert.rawValue) == "지식·판단")
        #expect(MenuGroup.scope(WorkPage.knowledgeSearch.rawValue) == "지식·판단")
        // 옛 그룹 이름 검색도 옛 소속 라우트를 반환한다.
        #expect(Set(MenuGroup.matches("전문가시스템")) == Set(MenuGroup.expertRoutes))
        #expect(Set(MenuGroup.matches("지식관리시스템")) == Set(MenuGroup.knowledgeRoutes))
        #expect(MenuGroup.matches("지식·판단").count == MenuGroup.knowledgeRoutes.count + MenuGroup.expertRoutes.count)
    }
}
