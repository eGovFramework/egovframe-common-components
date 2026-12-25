# 006 · 검토 단위

| 이슈 | 검토 범위 | 회귀 검사 |
| --- | --- | --- |
| [#8](https://github.com/leejongyoung/maru-workbench/issues/8) | 목적지, 단축키, 검색 별칭, 복구 가능한 이동 기록 | ProjectFlowTests, test-views, 실제 ⌘7·뒤로 가기 |
| [#9](https://github.com/leejongyoung/maru-workbench/issues/9) | 로컬 우선 개요, 권한, 서명·설치본·백업·용량과 실행 전 차단 | ManagementTests, InterfaceReview, test_ops, test-release |
| [#10](https://github.com/leejongyoung/maru-workbench/issues/10) | 기준 목록, 날짜별 복구 참조, 중단된 작업, 원격 점검과 별도 승인 | InstallComparisonTests, MacPreferencesTests, test_token_servers, test_concurrency, upgrade-check |
| [#11](https://github.com/leejongyoung/maru-workbench/issues/11) | 선택한 구성 이전, 점검 작업, 마스킹한 진단 파일 | ManagementTransferTests, ManagementTests, Sprint, 실제 생성·취소·중복 차단 |

## 데이터와 복구

- 앱 경로 5·10·25·28·59·60·68을 유지하고 개요를 끝에 추가한다. 기존 즐겨찾기 배열을 다시 쓰지 않는다. 통합 이력은 원본의 참조를 이용하며 별도 이력 저장소를 만들지 않는다.
- 기존 구성 기준 v1의 버전 정보는 선택 필드다. 버전이 없는 이전 기록은 동등 여부를 추정하지 않는다. 이전용 JSON v1은 64 KiB 이내의 별도 파일로만 교환한다. 원격 점검 캐시 v1은 역할별 최근 결과와 시도 상태만 유지하고 15분이 지나면 복구 전에 다시 점검한다.
- 스프린트는 기존 작업의 참조 필드에 `maru://management/`로 시작하는 허용된 점검 이름만 저장한다. 구버전에서는 일반 텍스트로 표시된다. 서버 주소나 실행 인자를 저장하지 않는다.
- 앱 롤백은 개인 서명이 일치하는 이전 버전만 대상으로 하며 저장소·스프린트·개발 환경을 건드리지 않는다. 제거 시 설치본과 원래 CLI만 분리 보관한다. 복구와 배포는 별도 승인한다.
