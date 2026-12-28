# 010 · 메뉴·사이드바 재설계

[요구사항](spec.md). 상태: 구현·검증 완료. 검증은 `swift build`·`swift test`(베이스라인 30개 이슈는 maru CLI 바이너리 환경)와 실제 앱 화면(사이드바 감춤·메뉴 막대 하위 메뉴·스프린트 홈)을 근거로 한다.

| ID | 선행 | 구현·인계물 | 인수 증거 |
|---|---|---|---|
| M01 | - | 홈=스프린트: `Model.home`(라우트 67)·기본 탭 `tab ?? Model.home`·모든 폴백 갱신 | 앱 재시작 시 스프린트(오늘) 화면 표시(스크린샷 OCR) |
| M02 | - | 고급 기능 스위치: `Model.advanced`(UserDefaults `advancedFeatures`, 기본 ON)·설정 `AdvancedFeaturesSection` | 토글 OFF 후 재시작 시 사이드바에서 회로·PCB·디자인·책 만들기 감춤(스크린샷), ON 복귀 후 재노출 |
| M03 | M02 | 사이드바: `visibleGroups(_:advanced:)` 필터·통합 그룹 "지식·판단" | 사이드바 그룹 라벨 OCR(프로젝트·개발/운영도구·LLM 환경·지식·판단·연결·보안·관리), 고급 OFF에서 고급 라우트 없음 |
| M04 | M03 | 메뉴 막대: "이동" 재구성 — 그룹 버튼 + "작업 공간"/"이 Mac" 하위 메뉴 | "이동"→"작업 공간"→"지식·판단"→"진단" 클릭 시 창 제목 "진단 – 지식·판단" |
| M05 | M01 | 검색 별칭: `searchAlias` — 옛 그룹 이름이 옛 소속 라우트를 반환 | 단위 테스트(ExpertArchiveTests·AdvancedFeaturesTests) 통과 |
| M06 | - | 테스트: `AdvancedFeaturesTests`(4개)·기존 테스트 갱신 | `swift test --filter` 통과, 전체 테스트 베이스라인(30개 이슈)과 동일 |
