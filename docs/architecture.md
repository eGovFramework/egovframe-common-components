# 코드와 저장 위치

[README](../README.md) · [개발과 검증](development.md) · [보안](../SECURITY.md)

SwiftUI 앱이 번들 안의 `maru` CLI를 호출하고, CLI는 명령에 맞는 Python 모듈이나 셸 스크립트를 실행합니다. 화면과 CLI는 같은 로직을 사용합니다.

## 배치 규칙

| 위치 | 넣는 파일 | 빌드 반영 |
| --- | --- | --- |
| `Sources/App/` | SwiftUI 화면과 앱 코드 | `*.swift`를 모두 컴파일 |
| `Sources/CLI/` | `maru`, Python 모듈, 관리형 OMP 확장, 모바일 웹, 점검 스크립트 | 폴더 전체를 번들의 `Contents/Resources`로 복사 |
| `Sources/Helpers/` | 별도 실행 파일이 되는 Swift·C 코드 | `build.sh`에 빌드 명령 추가 |
| `Resources/` | `Info.plist`, 앱 아이콘 | `build.sh`가 처리 |
| `Tests/CLI/` | `test_*.py`, Node 테스트 | 배포하지 않음 |
| `Tests/Mac/` | 앱 번들, 설치, 업그레이드, 화면 검사 | 배포하지 않음 |
| `Tests/MaruWorkbenchTests/` | Swift Testing 단위 검사 | `swift test` |
| `Resources/Policies/` | 배포용 JSON 규격 | 패키징 시 번들에 복사 |
| `specs/`, `.specify/`, `.agents/skills/` | Issue 명세, Spec Kit 스크립트와 작업 절차 | 배포하지 않음 |
| `scripts/` | 패키징, 설치, 아이콘, 저장소 검사 | 설치 스크립트만 ZIP에 포함 |

- `Sources/CLI/`에는 배포할 파일만 둡니다. 모듈은 같은 폴더의 파일을 이름으로 찾으므로 하위 폴더로 나누지 않습니다. 소스에서 실행할 때와 설치본의 구조가 같습니다.
- `build.sh`와 빌드 결과 `MARU WorkBench.app`은 저장소 루트에 둡니다. 이미 설치된 앱의 소스 업데이트가 이 경로를 사용합니다.
- `ModelKey.swift`는 앱과 `MaruKeyStore` 도우미가 함께 사용하므로 `Sources/App/`에 둡니다.
- 루트에 새 파일을 추가하면 `make ci`의 `scripts/check-tree.sh`가 실패합니다.

## 작업별 진입 파일

`.swift`는 `Sources/App/`, 나머지는 따로 표시하지 않으면 `Sources/CLI/`에 있습니다.

| 작업 | 진입 파일 | 점검할 동작 |
| --- | --- | --- |
| 창, 메뉴 막대, 탐색 | `Maru.swift`, `ToolNavigation.swift`, `WorkbenchShell.swift` | 화면 이동 기록, 단축키, 화면 고정, 즐겨찾기 |
| 공통 표시 | `WorkbenchUI.swift` | 상태와 주의 문구, 색상 외 표시, 좁은 창 배치 |
| CLI 분기 | `maru` | Preview의 정식 앱 변경 차단 |
| 프로젝트 목록과 상세 | `Portfolio.swift`, `portfolio.py`, `ProjectDetail.swift`, `project_overview.py` | 등록 폴더 경계, 워크트리 묶음 |
| 프로젝트 진단과 실행 | `ProjectChecks.swift`, `project_check.py` | 선언만 읽기, 명령별 승인 토큰, 출력 미수집 |
| 작업 및 TODO | `ProjectTasks.swift`, `project_tasks.py` | 로컬 저장, GitHub 조회 승인 |
| 세션 권한 | `SessionPermissions.swift`, `session_permissions.py` | 기본값 `ask`, 실행기별 인자 |
| Herdr와 모바일 채팅 | `HerdrPanel.swift`, `spaces.py`, `herdr_spaces.py`, `mobile_server.py`, `mobile.js` | 루프백 수신, 소유자 확인, CSRF |
| 협업과 자동 전환 | `RelayPanel.swift`, `relay.py`, `relay_session.ts` | 한도 판정, 인계와 복구 |
| 관리 세션의 선택 커밋 | `relay_commit.ts` | 허용 호출 형식, 승인과 취소, 새 커밋·원격 대조 |
| 필수 저장소와 푸시 | `Essential.swift`, `essential.py` | 게시 범위와 로컬 잔여 변경 구분, 원격 대조 |
| 설치·복구 | `ops.py`, `workbench.py`, `scripts/install.command` | 설치 소유권, 백업과 되돌리기 |
| 빌드와 배포 | 루트의 `build.sh`, `scripts/package.sh`, `Resources/Info.plist` | 번들 구성, 서명, 버전 |

## 프로젝트 진단 흐름

화면 또는 `maru project-check <경로>` → 등록한 프로젝트 영역인지 확인 → 모듈별 선언과 소스·테스트 확인 → 이 Mac의 실행 파일·홈 런타임과 비교 → 항목과 실행 가능한 명령 반환. 실행 직전에 다시 점검해 승인한 상태와 일치할 때만 실행합니다. 의존성·생성물 등 탐색에서 제외하는 경로는 변경 감지 대상이 아닙니다. 명령은 5분에서 중단하며 출력은 버립니다.

### Python 프로젝트 작업표

`ProjectSheet`는 독립 창에서 사용자에게 승인받습니다. 번들의 `sheet.py --ipc 1`이 읽기 전용 후보·준비 점검과 1회 검토 세션을 담당합니다. 같은 폴더를 다시 선택해도 기존 검토를 이어 쓰지 않습니다. 승인 이후 실행은 창과 분리되며, 작업표를 다시 열면 원래 실행을 조회합니다. 실행 내역은 `sheet/`에, 사용자가 명시적으로 기억한 위치만 앱 설정에 둡니다. [인터페이스 설계](rebuild/12-interfaces.md)와 [결과 구분](rebuild/09-flows.md)을 참고하세요.

## 저장 위치

| 위치 | 내용 |
| --- | --- |
| `~/.config/maru/projects.json` | 프로젝트 기본 폴더 |
| `~/Library/Application Support/MARU WorkBench/` | 연결 경로, 세션 권한, 설치 기록, 백업, 검토 자료 |
| `~/Library/Logs/dotfiles-security/` | 점검 보고서 |

정식 앱과 Preview는 로컬 데이터를 공유합니다. 테스트는 임시 홈을 사용합니다. 연결하는 저장소의 역할은 [README](../README.md#세-저장소의-역할)를 참고하세요.

## 관련 문서

[설치](install.md) · [설치와 제거 범위](lifecycle.md) · [개발 환경 운영](studio.md) · [10.0 사용 가이드](ax.md) · [서버 복구](server-recovery.md) · [최초 기기 연동 설계](fleet-5.md)
