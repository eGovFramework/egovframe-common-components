# 05 · 현행 분석서 — 무엇을 살리고 무엇을 옮기지 않는가

[재구축 기준서](README.md) · [요구사항](06-needs.md) · [작업 분해](04-wbs.md) · [자료 설계](11-data.md) · [시험 계획](16-tests.md)

**남길 것은 화면이 아니라 사용자가 내리는 결정과 그 근거다.** 현행에서 가장 짧게 이어지는 조합은 로컬 목록 → 프로젝트별 점검 → 명령 검토 → 결과다. 반면 이 Mac의 도구 점검, 별도 서버의 관측, 프로젝트의 실행 결과는 이름이 비슷해도 서로를 증명하지 않는다. 재구축에서는 먼저 폴더 하나와 모듈 하나를 구별하고, 승인한 Python 3 `unittest` 명령 하나에 포함된 여러 시험의 결과를 끝까지 판독한다. 나머지 기능은 이 경로의 선행 조건이 아니다.

## 1. 근거의 범위

기준은 정식 설치본 **11.20.6(139), `dd78b11`**과 그 이후의 **미배포 작업본**이다. [버전 선언](../../Resources/Info.plist)은 앱의 표기이고, 아래 상대 링크는 작업본의 구현·회귀 사례를 가리킨다. 같은 버전 문자열만으로 두 바이너리가 같다고 판단하지 않는다. 아래 관측은 기존 QA 기록을 인용한 것으로 이 문서에서 시험을 재실행한 결과가 아니다.

| 근거 수준 | 실제로 말할 수 있는 것 | 확대해서는 안 되는 결론 |
|---|---|---|
| 설치본 관측 | 89개 경로 진입을 확인했다. 합성 프로젝트에서 깊은 하위 시험의 실패가 표시되는 사례와 실제 Herdr 탭의 네 칸, Claude 칸의 `2,0` 표시 및 닫기 동작을 확인했다. | 89개 독립 화면이라는 뜻이 아니다. 모든 조작·예외·하위 작업·사용량을 검증했거나 닫힌 칸의 모든 프로세스가 종료됐다는 뜻도 아니다. |
| 결함 관측 | 같은 설치본에서도 `load_tests`의 탐색 순서에 따라 실패가 가려졌고, 손상된 `mas` 승인 한 건 때문에 패키지 선택을 못 하는 사례가 있었다. 동일 경로의 프로젝트 교체 후 기존 승인 재사용 위험도 확인됐다. | 진입 성공, 일부 깊은 시험의 실패 표시, 파일 경로 일치 중 어느 것도 전체 흐름의 안전 증거가 아니다. |
| 작업본 국소 확인 | 격리 검사와 Swift 디버그 앱에서 확인한 범위가 다르다. 디버그 앱에서는 순서를 바꾼 두 사례 모두 실패 코드 1, 손상된 승인과 무관한 선택 목록 표시, 문서 근거 차이와 불완전한 사용량의 분리 표시를 확인했다. | 정식판에 수정이 반영됐거나 다른 실행기·저장소·설치 환경도 동일하게 동작한다는 뜻이 아니다. |
| 구현 존재 | 아래 경로, 파일, 시험 정의가 있다. [경로 검사](../../Tests/Mac/test-views.sh)는 분기·명칭을, [화면 검토 코드](../../Tests/MaruWorkbenchTests/InterfaceReview.swift)는 합성 자료를 포함한 표시 사례를 다룬다. | 테스트 파일의 존재를 통과 기록으로 보지 않는다. 외부 서버 쓰기, 실결제, 실게시·제출, 배포 교체·복구, 사용자 인수는 해당 후보에서 별도로 입증해야 한다. |

### 서로 다른 결함이 요구하는 서로 다른 차단선

| 현행 단서 | 반례와 근거 | 재구축의 판정 기준 |
|---|---|---|
| 목록과 실행의 범위가 다름 | [폴더 설정과 탐색](../../Sources/CLI/portfolio.py)은 등록한 루트 및 분류 폴더를 쓰고 사용자 지정 루트 등록에 쓰기 권한도 확인한다. [실행 진입](../../Sources/CLI/project_check.py)은 등록 영역 여부를 따로 검사한다. | F01/W02에서 한 폴더를 읽기 전용으로 열 수 있어야 한다. 목록 캐시나 최근 경로가 실행 권한을 부여하지 않는다. |
| 승인 지문과 일회 권한은 다름 | `project-check`는 점검 지문과 명령에서 토큰을 만들고 실행 직전 다시 대조한다. [기존 사례](../../Tests/CLI/test_project_check.py)에는 입력을 원복하면 같은 토큰이 나오는 경우도 있다. [워크트리 연결](../../Sources/CLI/project_checkout.py)은 연결된 체크아웃의 별도 판정이다. | F03/W04에서 폴더 실체·모듈·실행기·인자·점검 판본을 묶고 만료·취소·소비를 따로 관리한다. 원상복구한 동일 명령도 다시 승인한다. |
| 경로가 같아도 프로젝트가 바뀜 | [컨테이너 편집](../../Sources/CLI/container_tools.py)과 [폴더 교체 회귀 사례](../../Tests/CLI/test_containers.py)는 빈 대상과 같은 내용의 기존 파일을 모두 다룬다. [체크포인트](../../Tests/CLI/test_sprint_guard.py)와 [활동 귀속](../../Tests/CLI/test_agent_board.py)도 각자 실체를 비교한다. | F05/W08의 편집은 다시 읽고 재승인한다. 이 국소 방어를 F01·F03·F07 전체의 보증으로 간주하지 않는다. |
| 실행 성공이 시험 성공을 보증하지 않음 | [현재 탐색기](../../Sources/CLI/project_unittest.py)는 패키지 훅이 돌려준 시험과 별도 가져오기 경로를 구별한다. [종료 회귀 사례](../../Tests/CLI/test_project_check_exit.py)는 패턴 순서·중복·건너뜀뿐인 묶음·조기 종료·하위 실패를 나눈다. | F04/W05에서 다른 모듈을 끌어오지 않고 실제 실행 증거를 판정한다. 들여온 시험이 없거나 결과가 유실된 경우, 한 형제의 성공으로 전체를 성공 처리하지 않는다. |
| 부분 손상이 이웃까지 가림 | [스토어 승인](../../Sources/CLI/package_catalog.py)과 [회귀 사례](../../Tests/CLI/test_development_packages.py), [릴레이 영수증](../../Sources/CLI/relay_journal.py)과 [집계 사례](../../Tests/CLI/test_relay_timeline.py)에서 손상 단위가 각각 항목과 사용량 필드로 다르다. | F12/W01의 격리 원칙을 F05·F07에 적용한다. 불확실한 승인만 거부하며 정상 항목은 보존한다. 사용량 일부가 없으면 해당 값은 미확인이다. 0으로 더하거나 전체를 지우지 않는다. |
| 문서 생성과 근거 검토가 분리됨 | [근거 추출](../../Sources/CLI/doc_evidence.py), [프로젝트별 판본 시험](../../Tests/CLI/test_doc_evidence.py), [기존 편집 보존 사례](../../Tests/CLI/test_deliverables.py)가 있다. | F08/W11에서 원본 변경, 초안 변경, 검토자 답변, 외부 사본을 나눈다. 근거가 바뀌면 이전 검토는 이력으로만 남긴다. |

### 현행 실행과 새 실행의 경계

다음은 **W00 비교 실험에서 검증할 제안**이다. 현행 `project-check run`의 한 번 호출·한 번 반환 방식이 이미 지원하는 동작이 아니다. 판정은 [요구사항 명세](07-srs.md)를 우선하고 설계는 [구조](08-architecture.md)·[자료](11-data.md)·[인터페이스](12-interfaces.md)를 따른다.

| 사용자 결정 | 현행과 달라지는 지점 |
|---|---|
| S01 ‘프로젝트 열기’ → S02 ‘준비 확인’ | 현재 폴더 실체와 모듈을 대조한다. 확인된 필수 결함이 있으면 ‘준비 불가’로 표시하고 미확인 항목도 남긴다. 필수 조건 중 미확인만 남으면 ‘확인 실패’다. 모두 충족하고 지원 명령이 있어야 ‘실행 내용 보기’로 이동한다. |
| S03 취소 또는 ‘이 명령 한 번 실행’ | 기본 초점은 ‘취소’다. 최종 승인 순간 Swift가 `runId`를 만들고 로컬 파이프의 JSON Lines v1으로 요청한다. CLI는 승인 소모와 실행 예약을 한 트랜잭션으로 기록한다. 별도 감독자가 대상을 다시 대조한다. 최종 승인 시와 기동 직전 모두 계획 발행부터 단조 시계로 300초 이상 경과하면 거부한다. 실행 제한 300초는 실제 기동부터 따로 센다. |
| S04 ‘중단 요청’ 또는 ‘상태 다시 확인’ | `cancel(runId)`는 요청이지 종료 증거가 아니다. 응답이 끊겨도 새 실행을 보내지 않고 `status(runId 또는 active)`로 확인한다. `phase`는 `reserved`·`starting`·`running`·`stopping`·`unresolved`·`finished`, `outcome`은 진행 중·기동 전 거부 시 `null`, 그 밖의 결과는 `passed`·`failed`·`unverified`·`unknown`·`stopped`·`timedOut`으로 나눈다. 현행 종료 코드만으로 이 값을 일괄 변환하지 않는다. |

**종료 코드 5의 차이:** 현행 탐색기의 코드만 이관하면 빈 시험과 증거 유실을 가를 수 없다. 새 계약에서는 종료가 확인되고 지원 시험기가 승인 범위 전체를 집계해 유효 시험 0건 또는 전부 건너뜀을 입증해야 그 시험기의 코드 5를 ‘검증 안 됨’으로 판정한다. 해당 증거가 없으면 ‘결과 미확인’이며 일반 명령의 코드 5는 ‘실패’다.

## 2. 경로 대장과 처분

번호와 제목의 기준은 [Maru.swift의 `pages`와 `Board`](../../Sources/App/Maru.swift)다. `0…11`은 직접 선언, `12…17`과 `20…26`은 [StudioPage](../../Sources/App/Studio.swift)의 순서, `18·19·27·28`은 삽입 항목, `29…42`는 [EnvironmentTab](../../Sources/App/Baseline.swift), `43…45`는 [프로젝트 하위 경로](../../Sources/App/ProjectDetail.swift), `46…88`은 [WorkPage와 ToolArea](../../Sources/App/ToolNavigation.swift)다. `79…88`의 실제 분기는 [RenewalWorkspace](../../Sources/App/RenewalWorkspace.swift)에 있다. 메뉴의 줄인 이름 대신 `pages` 값을 적었다. 특히 `12`는 제목을 덮어쓰며 `15`는 [검색 결과](../../Sources/App/WorkbenchShell.swift)에서 ‘새 프로젝트’로 표시되고 `18` 위에 생성 창을 연다.

식별 단서에는 실제 분기·키·상수를 적었다. `프로필/종류`는 `EnvironmentTab.profile`과 `kind`의 조합이고, 점으로 시작하는 이름은 `WorkPage`다. 숫자는 이관 대조용이지 새 주소나 정보 구조가 아니다.

- **유지**: 사용자에게 필요한 독립 판정 또는 조작을 남긴다. 화면·코드·저장 형식의 승계는 아니다.
- **통합**: 같은 대상과 근거를 다루는 다른 작업에 흡수한다. 실행·전송 승인은 합치지 않는다.
- **보류**: 목적지는 정하되 해당 범위의 담당자·실환경 증거를 갖추기 전에는 노출하지 않는다.
- **폐기**: 현행 방식이나 별도 기능을 싣지 않는다. 연결된 요구는 대체 행동 또는 보호 경계이지 해당 기능의 복원 약속이 아니다. 사용자 자료 삭제를 의미하지 않는다.

아래는 **주된 목적지**다. 단계는 [요구사항](06-needs.md)을 따른다. ‘유지’여도 P1·P2가 P0로 당겨지지 않는다. 위에서 관측 범위를 명시하지 않은 세부 동작은 모두 **구현 존재** 수준이다.

### 프로젝트와 공통 도구 · 0–28

| 번호 | 현행 제목 | 식별 단서 | 처분 | 여정 · 작업 · 요구 | 남길 판단 또는 제외 이유 |
|---:|---|---|---|---|---|
| 0 | 프로젝트 개요 | `ProjectOverview` | 통합 | F01 · W02 · SFR-002, SFR-003 | 위치·브랜치·이전 맥락을 선택 대상 옆에서 확인한다. |
| 1 | 시스템 보호 설정 | `SystemProtection` | 통합 | F09 · W12 · SFR-025 | 보호 항목별 관측과 권한 부족을 나눈다. |
| 2 | 네트워크 | `NetworkPanel` | 통합 | F09 · W12 · SFR-025 | Mac의 경로·DNS·프록시 관측을 실제 서비스 접속 판정과 나눈다. |
| 3 | 패키지 | `ToolPanel` | 통합 | F05 · W08 · SFR-012 | 실행 파일 발견과 앱 소유 설치 기록을 대조한다. |
| 4 | 점검 보고서 | `SecurityReports` | 통합 | F09 · W12 · SFR-025 | 수집 범위·누락·시각을 보고서에 결부한다. |
| 5 | 구성 저장소 | `essentials`, `GitHubPanel` | 통합 | F05 · W08 · SFR-011 / F06 · W09 · SFR-016 | 구성 출처 대조와 변경 게시를 분리한다. 필수 저장소 연결을 강제하지 않는다. |
| 6 | Git 계정 | `GitAccountsPanel` | 통합 | F06 · W09 · SFR-016 | 기여할 호스트와 작성 명의를 게시 직전에 대조한다. |
| 7 | 에이전트 실행 | `AgentHub` | 통합 | F07 · W10 · SFR-017, SFR-020 | 대상·역할·권한을 고른 뒤 작업 단위로 시작한다. |
| 8 | 백신 검사 | `AntivirusPanel` | 통합 | F09 · W12 · SFR-025 | 검사 경로·정의 갱신·건너뛴 항목을 구분한다. 자동 격리 설정은 승계하지 않는다. |
| 9 | 인터넷 계정 | `OfficePanel` | 폐기 | F12 · W01 · SER-002 | 메일·메모 수 집계를 위해 광범위한 접근을 요청하지 않는다. 외부 연결은 작업별로 정한다. |
| 10 | 개발 환경 | `OperationsPanel` | 통합 | F05 · W08 · SFR-011, SFR-012, SFR-014 | 최소 구성 차이와 실제 적용·개별 복원을 분리한다. |
| 11 | 런타임 | `RuntimePanel` | 유지 | F05 · W08 · SFR-013 | 전역과 프로젝트 버전의 차이, 변경 파일과 복원 범위를 확인한다. |
| 12 | 환경 점검 | `ProjectChecks`, `java` | 유지 | F02 · W03 · SFR-004, SFR-005 | 선택 모듈의 선언·설치 근거를 읽는다. Mac 전체 기준 충족으로 대신하지 않는다. |
| 13 | 데이터베이스 | `database` | 보류 | F10 · W13 · SFR-028 | 로컬 DB 포트 관측과 시작·중지의 피해 범위를 분리한다. |
| 14 | 컨테이너 | `containers` | 통합 | F05 · W08 · SFR-013 / F10 · W13 · SFR-028 | 파일 편집·복원만 환경 변경으로 다룬다. 엔진·클러스터 실조치는 별도다. |
| 15 | 프로젝트 | `projects` → `NewProject` | 통합 | F06 · W09 · SFR-015 | 기존 폴더 열기와 새 파일·폴더 생성을 구별한다. |
| 16 | 터미널 | `terminal`, `TerminalDiagnostics` | 통합 | F05 · W08 · SFR-014 | 터미널 설정 차이만 복원한다. 세션 시작·색인 생성은 별도다. |
| 17 | SSH 설정 | `access` | 보류 | F10 · W13 · SFR-026 | 로컬 별칭 읽기, 키 변경, 접속 승인을 각각 분리한다. |
| 18 | 로컬 프로젝트 | `projectContent`, `Portfolio` | 유지 | F01 · W02 · SFR-001, SFR-002 | 승인한 범위에서 동명 폴더와 작업 트리를 실체로 구분한다. |
| 19 | 환경 점검 | `personal` 기준 | 통합 | F05 · W08 · SFR-011 | 이 Mac의 개발 도구 기준을 선택형 구성 비교로 쓴다. |
| 20 | 모델 관리 | `fleet` | 통합 | F07 · W10 · SFR-020 | 선택한 모델과 전송 대상·비용을 요청 전에 확인한다. |
| 21 | 워크트리 | `agents` → `ProjectTrees` | 유지 | F06 · W09 · SFR-015 | 원본과 작업 폴더, 기여 브랜치와 남은 변경을 구별한다. |
| 22 | 파일 무결성 | `delivery` → `ProjectIntegrity` | 통합 | F09 · W12 · SFR-025 | 받은 기준값과 비교한 파일 및 제외 항목을 남긴다. 일치가 발행자 인증은 아니다. |
| 23 | 공급망 | `security` | 통합 | F09 · W12 · SFR-025 | 프로젝트 검사 범위와 도구·검사 DB 갱신을 구분한다. |
| 24 | 문서 및 산출물 | `knowledge` → `ProjectDocs` | 유지 | F08 · W11 · SFR-021, SFR-022, SFR-023 | 인용 판본에서 초안·검토·내보낸 사본까지 추적한다. |
| 25 | 조직 정책 및 감사 | `control` → `OrganizationPolicy` | 보류 | F10 · W13 · SFR-028 | 제안자·승인자와 정책 적용 기기를 구분한다. 개인 앱의 권한으로 간주하지 않는다. |
| 26 | 토큰 최적화 | `tokens` | 통합 | F07 · W10 · SFR-018, SFR-020 | 연결 도구와 관측 사용량만 검토한다. 절감 추정치로 권한을 자동 확대하지 않는다. |
| 27 | 벤치마크 | `tokens` 모드 `bench` | 보류 | F11 · W14 · SFR-029 | 문제·모델·입력·비용을 고정한 비교와 독립 검토가 필요하다. |
| 28 | 원격 도구 | `tokens` 모드 `servers` | 보류 | F10 · W13 · SFR-026, SFR-028 | 등록 서버 식별과 도구 설치·복구를 별도 승인한다. |

### 프로필별 변형과 프로젝트 동작 · 29–45

| 번호 | 현행 제목 | 식별 단서 | 처분 | 여정 · 작업 · 요구 | 남길 판단 또는 제외 이유 |
|---:|---|---|---|---|---|
| 29 | 서비스 | `si/services` | 보류 | F10 · W13 · SFR-028 | 웹 서버·WAS 요구와 소유 프로세스 변경을 나눈다. |
| 30 | 패키지 | `si/packages` | 통합 | F05 · W08 · SFR-012 | 실행환경 프로필은 같은 설치 계획의 필터다. |
| 31 | 런타임 | `si/runtime` | 통합 | F05 · W08 · SFR-013 | JDK·빌드 도구의 선언 범위와 실제 경로를 대조한다. |
| 32 | eGovFrame JAR | `si/jars` | 통합 | F05 · W08 · SFR-011 | 채택한 기준과 확인한 라이브러리만 비교한다. |
| 33 | 데이터베이스 | `si/database` | 보류 | F10 · W13 · SFR-028 | JDBC 요구와 실제 DB 서비스 작업을 분리한다. |
| 34 | 컨테이너 | `si/containers` | 통합 | F05 · W08 · SFR-013 | 실행환경 선언을 프로젝트 설정 차이로 다룬다. 서비스 변경은 제외한다. |
| 35 | 서비스 | `public/services` | 보류 | F10 · W13 · SFR-028 | 운영 도구 목록으로 서버 변경 권한을 추정하지 않는다. |
| 36 | 패키지 | `public/packages` | 통합 | F05 · W08 · SFR-012 | 운영용 로컬 패키지도 동일한 설치 소유권 기준으로 판단한다. |
| 37 | 런타임 | `public/runtime` | 통합 | F05 · W08 · SFR-011 | `launchctl`·`curl`·`log` 보유 여부이지 원격 서버 상태가 아니다. |
| 38 | 데이터베이스 | `public/database` | 보류 | F10 · W13 · SFR-028 | DB 인스턴스와 접속 대상을 명시하지 않은 조치를 막는다. |
| 39 | 컨테이너 | `public/containers` | 보류 | F10 · W13 · SFR-028 | 운영 대상과 예상 변경분, 실패 시 남는 자원을 검토한다. |
| 40 | 추론 엔진 | `llm/engine` | 통합 | F09 · W12 · SFR-024 | 지정한 원격 추론 서버의 관측만 표시한다. |
| 41 | LLM 모델 | `llm/models` | 통합 | F07 · W10 · SFR-020 | 원격 모델의 존재와 현재 모델 요청 권한을 나눈다. |
| 42 | 선택 서비스 | `llm/extras` | 폐기 | F09 · W12 · SFR-024 | 기사 요약 등 부가 서비스 묶음을 없앤다. 연결 상태만 필요한 대상에서 확인한다. |
| 43 | 작업 및 TODO | `ProjectSection.tasks` | 유지 | F06 · W09 · SFR-015, SFR-016 | 로컬 작업, 이슈·기여 대상, 원격 반영 상태를 구별한다. |
| 44 | 빌드 및 테스트 | `ProjectSection.tests` | 유지 | F03 · W04 · SFR-006, SFR-007, SER-001 / F04 · W05 · SFR-008, SFR-009, SFR-010, DAR-002 | 검토와 실행 결과를 분리한다. 임의 빌드 전체가 첫 인수 범위는 아니다. |
| 45 | 프로젝트 설정 | `ProjectSection.settings` | 통합 | F01 · W02 · SFR-003 | 최근 맥락을 보거나 잊는다. 마지막 탭·권한을 자동 복원하지 않는다. |

### 앱 전용 분기 · 46–88

| 번호 | 현행 제목 | 식별 단서 | 처분 | 여정 · 작업 · 요구 | 남길 판단 또는 제외 이유 |
|---:|---|---|---|---|---|
| 46 | 원격 저장소 | `.remote` | 통합 | F06 · W09 · SFR-015, SFR-016 | 복제할 원본·로컬 대상·게시할 저장소를 구별한다. |
| 47 | 서비스 | `.services` | 보류 | F10 · W13 · SFR-028 | 로컬 서비스도 소유권·실행 중인 프로세스·재시작 영향을 확인한다. |
| 48 | eGovFrame JAR | `.jars` | 통합 | F05 · W08 · SFR-011 | 개발환경에서도 같은 JAR 근거를 참조한다. 중복 점검을 만들지 않는다. |
| 49 | 점검 기록 | `.developmentLog` | 통합 | F05 · W08 · SFR-011 | 개발 도구 비교의 이전 관측값으로 붙인다. |
| 50 | 환경 점검 | `.execution` | 통합 | F05 · W08 · SFR-011 | `si`의 요구 목록을 선택한 경우에만 비교한다. |
| 51 | 점검 기록 | `.executionLog` | 통합 | F05 · W08 · SFR-011 | `si`의 이전 기준·시각을 현재 판정과 나눈다. |
| 52 | 환경 점검 | `.operations` | 통합 | F05 · W08 · SFR-011 | `public`은 로컬 운영 도구 기준이다. 서버 정상 판정에 쓰지 않는다. |
| 53 | 모니터링 | `.monitor` | 보류 | F10 · W13 · SFR-027 | 수집 설정과 최신 관측 유무를 구별한다. |
| 54 | 운영 소통 | `.notify` | 보류 | F10 · W13 · SFR-027 | 채널 설정·발송 요청·도착 확인·확인자 응답을 분리한다. |
| 55 | 백업 및 복구 | `.backup` | 보류 | F10 · W13 · SFR-028 | 데이터 백업 대상·복원 위치와 독립 검증이 필요하다. 앱 롤백과 구별한다. |
| 56 | 점검 기록 | `.operationsLog` | 통합 | F05 · W08 · SFR-011 | 운영 도구 기준의 과거 비교로만 남긴다. |
| 57 | 환경 점검 | `.llm` | 통합 | F09 · W12 · SFR-024 | SSH로 지정한 한 추론 서버에 관측을 결부한다. |
| 58 | 점검 기록 | `.llmLog` | 통합 | F09 · W12 · SFR-024 | 서버가 달라지면 이전 관측을 승계하지 않는다. |
| 59 | 초기 설정 마법사 | `.setup` | 폐기 | F01 · W02 · SFR-001 / F05 · W08 · SFR-011 | 처음 열 때 계정·저장소·설치를 순차 요구하지 않는다. 필요한 변경만 별도로 검토한다. |
| 60 | 앱 업데이트·복구 | `.app` | 유지 | F12 · W07 · SFR-031, SFR-032, TER-001 | 서명과 교체·복구 결과, 제거 후 잔여 자료를 함께 확인한다. |
| 61 | 구독 및 사용량 | `.usage` | 통합 | F07 · W10 · SFR-018 | 작업자별 사용량과 제공자 한도를 나눈다. 누락 수치는 추정하지 않는다. |
| 62 | 협업 및 자동 전환 | `.cooperation` | 통합 | F07 · W10 · SFR-017, SFR-020 | 인계할 근거와 한도만 이어 간다. 승인 없이 대상 모델·비용을 바꾸지 않는다. |
| 63 | Herdr 공간 | `.spaces` | 유지 | F07 · W10 · SFR-018, SFR-019 / F10 · W13 · SFR-026 | 같은 탭의 칸 선택·분할·닫기와 업무 종료를 구분한다. 모바일 공유는 별도다. |
| 64 | 세션 권한 | `.permissions` | 유지 | F07 · W10 · SFR-020 | 현재 실행기와 작업에 적용할 권한을 밝힌다. 기존 세션은 따로 종료한다. |
| 65 | 로컬 LLM | `.macLLM` | 통합 | F07 · W10 · SFR-020 | 로컬 실행기·모델의 가용성과 실제 요청 경계를 확인한다. |
| 66 | 원격 LLM | `.remoteLLM` | 통합 | F09 · W12 · SFR-024 / F07 · W10 · SFR-020 | 연결 확인과 자료를 모델에 보내는 승인을 분리한다. |
| 67 | 스프린트 | `.sprint` | 통합 | F06 · W09 · SFR-016 | 일정·노트는 선택한 작업의 근거다. 예정 시각을 완료 증거로 쓰지 않는다. |
| 68 | 이 Mac 설정 | `.macPreferences` | 유지 | F05 · W08 · SFR-014 | 변경 전 값, 적용 후 달라진 값, 선택 복원과 재시작 필요를 구분한다. |
| 69 | 외부 서비스 | `.connectors` | 보류 | F06 · W09 · SFR-016 | 작업과 직접 연결된 대상만 승인한다. 다중 서비스 통합 동기화를 전제하지 않는다. |
| 70 | 환경 개요 | `.management` | 폐기 | F02 · W03 · SFR-005 / F12 · W07 · SFR-032 | 여러 영역을 합산한 시작 화면을 없앤다. 현재 준비 근거와 제품 자료 관리는 분리한다. |
| 71 | WorkBench 기기 | `.peers` | 보류 | F10 · W13 · SFR-026 | 기기·자료별 전송 범위, 충돌 처리, 이후 연결 철회를 구분한다. |
| 72 | 통합 검색 | `.knowledgeSearch` | 유지 | F08 · W11 · SFR-021 | 허용한 출처 안에서 인용할 위치와 판본을 확인한다. |
| 73 | 자료 보관함 | `.knowledgeLibrary` | 통합 | F08 · W11 · SFR-021 | 소장 분류·메모와 원본의 현재 유효성을 나눈다. |
| 74 | 저장소 | `.knowledgeSources` | 통합 | F08 · W11 · SFR-021 | 자료 원본과 재연결한 볼륨을 식별한다. Git 게시 대상이 아니다. |
| 75 | 색인 작업 | `.knowledgeJobs` | 통합 | F08 · W11 · SFR-021 | 검색 결과에 누락·진행·마지막 색인 시각을 연결한다. |
| 76 | 진단 | `.expert` | 보류 | F11 · W14 · SFR-029 | 규칙과 관측 근거를 검토자가 대조한다. 준비 판정을 대체하지 않는다. |
| 77 | 판정 기록 | `.expertHistory` | 보류 | F11 · W14 · SFR-029 | 이전 결정과 조건이 바뀐 재판정을 나눈다. |
| 78 | 규칙 | `.expertRules` | 보류 | F11 · W14 · SFR-029 | 규칙 판본·충돌·유효기간을 판정 당시 근거로 보존한다. |
| 79 | 서비스 상태 | `.serviceHealth` | 유지 | F09 · W12 · SFR-024 | 기기별 최근 관측·직전 종료·현재 실행·응답을 구별한다. |
| 80 | 보안공지·패치 | `.protection` | 보류 | F10 · W13 · SFR-027 | 공지와 설치 판본의 관련성, 조치 뒤 재점검을 확인한다. |
| 81 | 로그·사건함 | `.incidentLog` | 보류 | F10 · W13 · SFR-027 | 로그 수집·사건 확인·조치·복구 증거를 별도 기록한다. |
| 82 | 접근 정책 | `.accessPolicy` | 보류 | F10 · W13 · SFR-028 | 정책 대조·모의 결과를 실제 차단 적용으로 표시하지 않는다. |
| 83 | 스토리지 관리 | `.volumeDesk` | 보류 | F10 · W13 · SFR-028 | 원본·목적지 실체와 예약·복사·복원 결과를 각각 확인한다. |
| 84 | 기기·공유 | `.deviceDesk` | 보류 | F10 · W13 · SFR-026 | 기기 발견과 공유 권한 부여·회수·잔여 접근을 구분한다. |
| 85 | OMP 팀·봇 | `.teamRun` | 통합 | F07 · W10 · SFR-017, SFR-018, SFR-020 | 상하위 작업·파일 범위·세대·한도·산출물을 대조한다. 무인 실행을 승계하지 않는다. |
| 86 | 회로·PCB | `.circuitLab` | 보류 | F11 · W14 · SFR-030 | 설계 사본의 검사와 제조 전달 결정을 분리한다. |
| 87 | 디자인 | `.visualReview` | 보류 | F11 · W14 · SFR-030 | 시안·소재 권리·내보낼 사본을 독립 검수한다. |
| 88 | 책 만들기 | `.bookPress` | 보류 | F11 · W14 · SFR-030 | 원고·비공개 메모·전자책 검증·발행 결정을 분리한다. |

## 3. 번호가 붙지 않는 시스템과 원본 소유권

[현행 구조](../architecture.md)에서 SwiftUI는 [번들 CLI](../../Sources/CLI/maru)를 호출하지만 모든 상태가 CLI에 있지는 않다. Swift가 직접 관리하는 SQLite·설정·키체인도 있고 앱이 닫혀도 살아 있는 터미널·예약도 있다. 아래의 `지원 폴더`는 사용자 라이브러리의 `Application Support/MARU WorkBench`다. **소유**는 누가 원본을 바꾸고 사실을 확인할 수 있는가를 뜻한다. 앱이 경로를 기억한다고 그 파일을 소유하지 않는다.

| 시스템과 근거 | 현재 원본·기록의 소유자 | 이관 판단과 검증 경계 |
|---|---|---|
| [앱 셸](../../Sources/App/Maru.swift), [프로젝트 기억](../../Sources/App/ProjectMemory.swift), [조회 캐시](../../Sources/App/WorkbenchCache.swift), [성능 측정](../../Sources/App/PerformanceMonitor.swift) | Swift 모델·UserDefaults에 맥락, 캐시에 조회 결과가 있다. 프로젝트 루트 설정은 별도 `.config/maru/projects.json`이다. | F01에서 위치만 재확인해 열고 F04의 실행 결과와 분리한다. [기억](../../Tests/MaruWorkbenchTests/ProjectMemoryTests.swift)·[캐시](../../Tests/MaruWorkbenchTests/WorkbenchCacheTests.swift) 사례를 참고한다. 현행 화면 갱신 시간은 데이터 준비 시간을 제외하므로 W06/PER-001의 증거가 아니다. |
| [모듈 탐색](../../Sources/CLI/project_modules.py), [프로젝트 점검](../../Sources/CLI/project_check.py), [Swift 실행 표시](../../Sources/App/ProjectChecks.swift) | 소스·선언은 사용자 프로젝트에, 실제 종료는 자식 프로세스에 귀속된다. CLI는 표준 입출력·오류를 버리고 상태·코드·소요 시간·명령을 반환한다. | 현행 300초 제한과 프로세스 그룹 중단을 사용자 중단 요청과 혼동하지 않는다. CLI 종료 2인 실행 실패도 자식 코드와 분리한다. [Swift 결과 사례](../../Tests/MaruWorkbenchTests/ProjectFlowTests.swift)를 참고하되 재시작 후 미확인·동시 승인·중단 경합은 F03/F04에서 다시 입증한다. |
| [설치 정책](../../Resources/Policies/), [도구 관리](../../Sources/CLI/workbench.py), [묶음 적용·복구](../../Sources/CLI/ops.py), [Mac 변경 기록](../../Sources/App/MacPreferencesStore.swift) | 외부 패키지 관리자가 설치 실체를, 앱이 `packages` 영수증·백업과 번들 식별자별 `MacChanges`를 관리한다. 구성 원본은 별도 저장소 또는 검증한 번들 정책이다. | F05에서 [소유 기준](../lifecycle.md)과 [부분 실패 사례](../../Tests/CLI/test_ops.py)를 적용한다. 영수증이 없거나 실체와 다르면 외부 소유로 취급한다. 비공개 환경 저장소를 복제·색인하거나 설정 전체를 덮지 않는다. |
| [작업 파일](../../Sources/CLI/project_tasks.py), [스프린트](../../Sources/App/SprintStore.swift), [기여 게시](../../Sources/CLI/forge_publish.py), [선택 커밋](../../Sources/CLI/relay_commit.ts) | `project-tasks`의 JSON, `sprints/workspace.sqlite3`, Git 작업 트리와 원격 호스트는 다른 원본이다. 일정·미리 알림도 OS 소유다. | F06에서 작업 ID와 기여처·브랜치·판본만 연결한다. [게시 사례](../../Tests/CLI/test_forge.py)·[선택 커밋 사례](../../Tests/CLI/test_relay_commit.mjs)처럼 작성 범위, 실제 새 커밋, 원격 반영을 따로 대조한다. 타인의 편집·기존 스테이징은 건드리지 않는다. |
| [세션 정책](../../Sources/CLI/session_permissions.py), [릴레이](../../Sources/CLI/relay.py), [실행 확장](../../Sources/CLI/relay_session.ts), [팀 조정](../../Sources/CLI/team_run.py) | 정책은 `session-permissions.json`, 관리형 세션은 `relay/sessions.sqlite3`와 실행별 자료, 팀 조정은 `team/team.sqlite`에 있다. 실프로세스는 실행기 소유다. | F07에서 정책 설정·실행 당시 권한·인계 증거를 나눈다. [실행 확장](../../Tests/CLI/test_relay_session.mjs)·[팀 인계](../../Tests/CLI/test_team_run_handoff.py) 사례를 적용한다. 강제 종료 뒤 남은 세션 임시 기록을 새 세션의 권한이나 학습 자료로 쓰지 않는다. |
| [활동 기록](../../Sources/CLI/agent_activity.py), [활동판](../../Sources/CLI/agent_board.py), [Herdr](../../Sources/CLI/herdr_spaces.py), [칸 제어](../../Sources/CLI/agent_panes.py) | `activity/agents.sqlite3`은 관측 이력이다. 탭·칸은 Herdr가, 프로세스와 하위 작업은 각각의 실행기가 소유한다. | F07에서 프로젝트·탭·칸·작업자를 함께 대조한다. [칸 사례](../../Tests/CLI/test_herdr_spaces.py)와 [활동 사례](../../Tests/CLI/test_agent_activity.mjs)처럼 관측 불가를 0명·작업 종료로 바꾸지 않는다. |
| [모델 등록](../../Sources/CLI/local_ai.py), [도구·스킬](../../Sources/CLI/capabilities.py), [모델 키](../../Sources/App/ModelKey.swift), [실험 실행기](../../Sources/Helpers/LabRunner.c), [입력 제안](../../Sources/Helpers/NextTask.swift) | 제공자는 모델 접근·과금 원본, 키체인은 등록 키, Mac은 로컬 도구·모델 파일을 소유한다. 보조 실행 파일은 번들에 포함된다. | F07의 도구 발견은 실행 승인이 아니다. [접근 판정](../../Tests/CLI/test_model_access.py)과 [도구 탐색](../../Tests/CLI/test_capabilities_discovery.py)을 구분한다. 제안문은 사용자 지시가 아니며 실험 실행은 F11에서 검토한다. |
| [모바일 서버](../../Sources/CLI/mobile_server.py), [웹 클라이언트](../../Sources/CLI/mobile.js), [작업 기억](../../Sources/CLI/space_memory.py), [기기 동기화](../../Sources/App/PeerSync.swift) | 모바일은 루프백·Tailscale 소유자 확인을 사용한다. 기기 간 동기화는 기기별 허용 자료와 [변경 일지](../../Sources/App/PeerJournal.swift)를 따로 관리한다. | F10에서 [모바일 권한](../../Tests/CLI/test_mobile_server.py)·[기기 동기화](../../Tests/MaruWorkbenchTests/PeerSyncTests.swift)를 별도 인수한다. 공유 종료는 이미 보낸 작업 취소나 상대 기기의 사본 삭제가 아니다. |
| [자료 목록](../../Sources/App/KnowledgeCatalog.swift), [검색 DB](../../Sources/App/KnowledgeIndexDatabase.swift), [북마크](../../Sources/App/BookmarkModel.swift), [전문가 기록](../../Sources/App/ExpertArchive.swift) | 원본은 허용한 폴더·볼륨에 있다. `catalog.json`·`library.json`·`decisions.json`의 사용자 분류·판정과 `search.sqlite` 또는 `hybrid.sqlite`의 파생 색인은 다르다. | F08에서 메모·분류를 색인과 함께 지우지 않는다. F11의 규칙·충돌 처리는 [색인 시험](../../Tests/MaruWorkbenchTests/KnowledgeIndexTests.swift)과 별개로 [판정 기록](../../Tests/MaruWorkbenchTests/ExpertArchiveTests.swift)·[원리 조정](../../Tests/MaruWorkbenchTests/PrincipleReconcileTests.swift)을 확인한다. |
| [문서 구성](../../Sources/CLI/deliverables.py), [서식 처리](../../Sources/CLI/AgencyDocuments.py), [PDF 헬퍼](../../Sources/Helpers/DocPDF.swift), [결과물](../../Sources/App/ProjectArtifacts.swift) | 프로젝트의 `.maru/deliverables.json`, 원문·서식, 앱의 편집 기록, 내보낸 파일은 서로 다른 자료다. 수신 확인은 수신처 소유다. | F08의 [내보내기](../../Tests/CLI/test_doc_export.py)와 F11의 [서식 검토](../../Tests/CLI/test_agency.py)·[출판 검수](../../Tests/CLI/test_book_press.py)를 구별한다. 사본 생성·파일 열기·발송 시도만으로 제출 완료를 만들지 않는다. |
| [로컬 보안](../../Sources/CLI/antivirus.py), [네트워크](../../Sources/CLI/network.py), [공급망](../../Sources/CLI/ax_security.py), [앱 종료 후 수집](../../Sources/App/IncidentMonitor.swift) | 사용자 로그 폴더의 보고서, `antivirus` 검사 DB·보고서·격리본, 별도 [사건 수집 예약](../../Resources/local.maru.workbench.incidents.plist)이 있다. | F09에서 관측만 읽는다. F10의 수집·발송과 [백신 예약](../../Tests/CLI/test_av_schedule.py)은 별개로 해제해야 한다. 격리본을 일반 캐시처럼 폐기하지 않는다. |
| [운영 관측](../../Sources/CLI/operations_feed.py), [복구](../../Sources/CLI/incident_recovery.py), [서비스 제어](../../Sources/CLI/service_center.py), [조직 정책](../../Sources/CLI/ax_control.py) | `observations/history.sqlite`의 관측·로그 위치, `control/control.sqlite3`의 역할·감사, 실제 서비스 상태는 별도다. 조직 서비스는 루프백과 등록 자격을 쓴다. | F09의 읽기에서 F10의 쓰기로 자동 진행하지 않는다. [과거 관측](../../Tests/CLI/test_operations_feed.py)·[복구](../../Tests/CLI/test_incident_recovery.py)·[프로세스 교체](../../Tests/CLI/test_service_center.py) 사례처럼 결과는 같은 대상에 새로 조회한다. |
| [스토리지](../../Sources/CLI/volume_desk.py), [기기 공유](../../Sources/CLI/device_desk.py), [SSH 관리](../../Sources/CLI/ssh_manage.py) | `volume-desk/desk.sqlite`, `DeviceDesk/changes.json`은 앱 기록이다. 파일 원본·대상 볼륨·OS 공유 권한·SSH 설정은 외부 실체다. | F10에서 [대상 교체](../../Tests/CLI/test_volume_desk.py)·[기기 설정 복원](../../Tests/CLI/test_device_desk.py)·[SSH 변경](../../Tests/CLI/test_ssh_manage.py)을 독립 검토한다. 앱 기록 제거를 권한 철회로 간주하지 않는다. |
| [빌드](../../build.sh), [설치기](../../scripts/install.command), [서명 판정](../../Sources/CLI/signing.py), [교체](../../Sources/CLI/ops.py) | 배포 책임자가 앱과 네 헬퍼의 서명·판본을 관리한다. 앱 교체본과 사용자 자료·설치 영수증은 복구 단위가 다르다. | F12에서 [정식판 교체 사례](../../Tests/Mac/test-stable-upgrade.sh)와 [배포물 사례](../../Tests/Mac/test-release.sh)를 같은 후보에 적용한다. 기존 개인 서명 인증서와 앱 식별 조건을 대조한다. 체크섬이나 개인 서명을 Apple 공증으로 설명하지 않는다. |

## 4. 인수 전에 끊을 결합

1. **시작과 부수 작업.** 현행 `Board`는 표시 시 지식 저장소 시작, 기기 동기화 연결, 예약 작업을 함께 건다. [예약 처리](../../Sources/App/RenewalWorkspace.swift)에는 로그·저장소·공유 상태 확인이 있다. 실행 조건은 서로 다르다. 새 작업표를 여는 일만으로 색인·예약·네트워크·기기 연결을 시작하거나 과거 예약을 재등록하지 않는다. 기존 예약은 목록과 해제 결과를 따로 보여 준다.
2. **노출과 권한.** [보안 안내](../../SECURITY.md)대로 승인 UI는 샌드박스가 아니다. 읽기 전용 에이전트도 내용을 모델에 보낼 수 있고 직접 승인한 프로젝트 코드는 사용자 권한으로 돈다. P0에서 앱의 외부 전송 기본 차단과 프로젝트 코드의 실제 격리 수준을 구분한다. 전면 허용 설정·토큰·개인 키·과거 승인·실행 중 표시는 자동 이전하지 않는다.
3. **저장 위치와 삭제 권한.** 현행 정식판과 Preview가 공유하는 로컬 자료가 있다. CLI가 일부 정식판 변경 명령을 Preview에서 막아도 자료 전체가 격리된 것은 아니다. W01에서 소유자·쓰기 주체·원본/파생·판본을 먼저 분류한다. W07에서 원본을 보존한 별도 사본으로 읽기·복구를 확인하고, 분류하지 못한 자료는 손대지 않는다. 앱 제거와 사용자 파일 삭제를 묶지 않는다.
4. **표시와 완료.** 과거 메뉴 번호·고정 위치·단축키·화면 진입률을 인수 조건으로 옮기지 않는다. W06의 PER-001·QUR-001·QUR-002는 이동·중단 가능성, 키보드·VoiceOver, 사용자가 스스로 구별한 결과와 다음 행동으로 판정한다. W07의 TER-001은 같은 후보의 정상·실패·취소·복구 증거가 필요하다. 현행의 부분 성공과 작업본 국소 수정으로 대체할 수 없다.
