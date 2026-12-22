# 코드와 저장 위치

[README](../README.md) · [개발과 검증](development.md) · [보안](../SECURITY.md)

SwiftUI 앱이 번들 안의 `maru` CLI를 호출하고, CLI는 명령에 맞는 Python 모듈이나 셸 스크립트를 실행합니다. 화면과 CLI는 같은 로직을 사용합니다. 소스는 저장소 루트에 있습니다.

| 작업 | 진입 파일 | 점검할 동작 |
| --- | --- | --- |
| 창, 메뉴 막대, 탐색 | `Maru.swift`, `ToolNavigation.swift`, `Workspace.swift` | 화면 이동 기록, 단축키 |
| Swift 화면 목록 | `views.sh` | 앱 빌드와 `test-views.sh`가 함께 사용 |
| CLI 분기 | `maru` | Preview의 정식 앱 변경 차단 |
| 프로젝트 목록과 상세 | `Portfolio.swift`, `portfolio.py`, `ProjectDetail.swift`, `project_overview.py` | 등록 폴더 경계, 워크트리 묶음 |
| 프로젝트 진단과 실행 | `ProjectChecks.swift`, `project_check.py` | 선언만 읽기, 명령별 승인 토큰, 출력 미수집 |
| 작업 및 TODO | `ProjectTasks.swift`, `project_tasks.py` | 로컬 저장, GitHub 조회 승인 |
| 세션 권한 | `SessionPermissions.swift`, `session_permissions.py` | 기본값 `ask`, 실행기별 인자 |
| Herdr와 모바일 채팅 | `HerdrPanel.swift`, `spaces.py`, `herdr_spaces.py`, `mobile_server.py`, `mobile.js` | 루프백 수신, 소유자 확인, CSRF |
| 협업과 자동 전환 | `RelayPanel.swift`, `relay.py`, `relay_session.ts` | 한도 판정, 인계와 복구 |
| 설치·복구 | `ops.py`, `workbench.py`, `install.command` | 설치 소유권, 백업과 되돌리기 |
| 빌드와 배포 | `build.sh`, `package.sh`, `Info.plist` | 번들에 복사하는 파일 목록, 서명, 버전 |

새 Python 모듈이나 리소스를 추가하면 `build.sh`의 복사 목록에도 넣어야 설치본에서 동작합니다. 새 Swift 파일은 `views.sh`에 등록합니다.

## 프로젝트 진단 흐름

화면 또는 `maru project-check <경로>` → 등록한 프로젝트 영역인지 확인 → 루트의 선언 파일 읽기 → 이 Mac의 실행 파일·홈 런타임과 비교 → 항목과 실행 가능한 명령 반환. 실행 요청은 선언을 다시 읽어 승인 토큰이 같을 때만 진행합니다. 명령은 5분에서 중단하며 출력은 버립니다.

## 저장 위치

| 위치 | 내용 |
| --- | --- |
| `~/.config/maru/projects.json` | 프로젝트 기본 폴더 |
| `~/Library/Application Support/MARU WorkBench/` | 연결 경로, 세션 권한, 설치 기록, 백업, 검토 자료 |
| `~/Library/Logs/dotfiles-security/` | 점검 보고서 |

정식 앱과 Preview는 로컬 데이터를 공유합니다. 테스트는 임시 홈을 사용합니다. 연결하는 저장소의 역할은 [README](../README.md#세-저장소의-역할)를 참고하세요.

## 관련 문서

[설치](install.md) · [설치와 제거 범위](lifecycle.md) · [개발 환경 운영](studio.md) · [10.0 사용 가이드](ax.md) · [서버 복구](server-recovery.md) · [최초 기기 연동 설계](fleet-5.md)
