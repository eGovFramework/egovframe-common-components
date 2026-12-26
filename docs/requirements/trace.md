# 요구사항 추적표 · WorkBench 11

[007 리뉴얼 사양](../../specs/007-renewal/spec.md) · [구현과 복구](../../specs/007-renewal/plan.md) · [R00~R20·S01~S03 인수 기준](../../specs/007-renewal/tasks.md)

[스프린트 인수 조건](../../specs/005-sprint/spec.md) · [구현 경계](../../specs/005-sprint/plan.md) · [검증 절차](../../specs/005-sprint/tasks.md)

| ID | 검증 | 별도 검토 |
| --- | --- | --- |
| SP-01 | MacPreferencesTests · mac-preferences.png | 별도 사용자에서 변경·복원 및 권한 안내 |
| SP-02 | SprintWorkspaceTests · SprintScheduleTests · SprintExecutionTests · test_sprint_guard | 수면 후 알림과 세션 승인 |
| SP-03 | SprintNotebookTests · SprintProposalTests · sprint-notes.png · sprint-review.png | 사용자 승인 후 모델 응답 품질 |
| SP-04 | SprintConnectorTests · test_sprint_github · test_sprint_remote · SprintWorkspaceTests | 시험 계정 게시, EventKit 권한 및 외부 변경 |

[인수 조건](../../specs/004-workbench-ux/spec.md) · [설계와 위험](../../specs/004-workbench-ux/plan.md) · [작업](../../specs/004-workbench-ux/tasks.md) · [후보 관리 절차](../development.md#화면-검토와-배포-후보-관리)

| ID | 구현 경계 | 자동 검사 또는 증거 | 별도 검토 |
| --- | --- | --- | --- |
| UX-01 | `WorkbenchShell` · `ToolNavigation` | `ProjectFlowTests` 핀 복원·검색, `search.png` | 키보드 이동과 고정 해제, VoiceOver 선택 읽기 |
| UX-02 | `Portfolio` · `ProjectDetail` · `ProjectPulse` | `ProjectFlowTests`, `test-views.sh`, `projects.png`, `compact.png`, `detail.png` | 빠른 프로젝트 교체, 긴 경로, 최소 창 |
| UX-03 | `ProjectTasks` · `ProjectDocs` · `Integrity` · `DocExport` | `make test-cli T="test_project_tasks test_deliverables"` | 검토 중 외부 변경, 내보내기 취소, 산출물 수신자 확인 |
| UX-04 | `Baseline` · `Operations` · `SecurityDashboard` · `Workspace` | `test-views.sh` 진단 및 설치 미리보기, `security.png` | 미설치와 실패 구분, 선택 범위, 취소 후 상태 |
| UX-05 | `AgentHub` · `SessionPermissions` · `HerdrPanel` · `mobile.js` | `make test-session` 세션·릴레이·서버 경계 | 모바일 Safari에서 한국어 조합, 키보드, 연결 단절, 권한 취소와 비용 고지 |
| REL-01 | `scripts/candidate.py` · `scripts/package.sh` | `test_candidate`, `test-release.sh`, `test-stable-upgrade.sh`, `manifest.json` | 이전판 출처, 커밋과 해시, 서명 주체, 공개 범위 확인 |

후보별 실행 결과는 `build/candidates/`에 둔다. `manifest.json`의 `passed`는 완료된 명령만 나타낸다. `review: pending`은 검토 전이라는 뜻이며, 사람이 승인할 경우 후보 파일은 바꾸지 않고 해당 커밋·SHA-256과 미검증 범위를 PR이나 릴리스 기록에 남긴다. 복구 시 동일한 해시의 보관본을 사용한다.
