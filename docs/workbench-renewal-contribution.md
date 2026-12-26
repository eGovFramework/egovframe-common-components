# 저장소마다 다른 기여 요건과 GitHub·GitLab 작업대

[리뉴얼 계획](workbench-renewal-plan.md) · 11.14.4 기준 설계. 첫 목표는 **처음 보는 Fork에서 내 변경을 어디에 올려야 하며 어떤 검사가 남았는지** 답하는 것이다. 제출 준비와 병합 권한은 다르다.

## 1. 실제 출발점과 새 흐름

- `Sources/CLI/project_check.py`는 프로젝트 선언·도구·일부 버전과 필수/선택 항목을 확인하고 승인할 명령 후보를 만든다. Java, Node, Python, Swift, Go, Rust, .NET, C/C++, Make, 컨테이너·Kubernetes·Helm, DB·LLM·MCP·Brewfile 단서가 있다. CI 파일이 존재한다는 사실은 CI 통과가 아니다. `README.md`의 프로젝트 진단은 기본적으로 명령 출력을 수집하지 않는다.
- `git_accounts.py`·`git_clone.py`는 GitHub와 GitLab, 등록한 자체 GitLab 인증과 복제를 지원한다. `project_tasks.py`의 원격 Issue·PR 조회는 개인 프로젝트, GitHub origin과 허용된 네트워크를 요구한다. `sprint_github.py`와 [스프린트 연결](sprint-connectors-guide.md)에 있는 발행 승인·조회 기록을 재사용한다. 제한 조건을 삭제해 조직 전체를 노출하지 않는다.
- 현재 개인/업무/기여 분류와 저장 위치는 유지한다. Fork는 기여로 보되 **공개 여부, 읽기 권한, 쓰기 권한, 모델 전송 허용은 분류와 독립적**이다. 조직 저장소를 직접 작업하는 사용자도 기여 화면을 사용한다.

### 첫 화면: 프로젝트 → 기여 준비

1. `시작`에서 **이슈 해결 / 기능 제안 / 문서 수정 / 리뷰 반영 / CI 복구**를 선택한다. 원본과 Fork가 다르면 화면 상단에 항상 `게시할 원격: 내 Fork·작업 브랜치 → 리뷰 대상: 원본·기본 브랜치`를 표시한다. 기본 브랜치는 API·원격 HEAD로 확인하고 `main`을 가정하지 않는다.
2. **무엇이 부족한가**: 필수 실패, 미확인, 권고를 분리한다. 한 행에는 요구값·현재값·근거 파일과 줄·대상 모듈·다음 행동을 붙인다. 예: `backend / JDK 17 필요 / 현재 21 / CI와 toolchain 모두 17 / 이 작업 폴더에만 17 선택`. 증거가 다른 경우 임의로 최신 버전을 설치하지 않는다.
3. **기여하기 좋은 이슈**: 기존 중복 이슈와 열린 PR/MR, 담당자, 참여 의사 표시 절차, 라벨, 관심 언어, 테스트 범위, 문서 변경 여부를 표시한다. `good first issue` 등은 후보이지 작업 수락이나 난이도 보장이 아니다. 사용자가 동의하면 선택 항목만 스프린트에 연결하고 전용 워크트리 생성을 제안한다.
4. **검사와 제출**: 변경 파일 → 영향 모듈 → 빠른 검사 → 저장소 필수 전체 검사 순으로 안내한다. 명령·예상 쓰기 경로·다운로드·대상·비용을 검토해 실행한다. 실패는 관련 파일과 재실행 단위로 연결한다. CI 전용 검사는 로컬에서 통과로 대체하지 않는다.
5. **제출 후**: 내 PR/MR의 요청된 변경, 실패한 검사, 답변할 스레드, 재검토 가능 여부를 ‘오늘’에 표시한다. 리뷰가 도착하면 기존 스프린트 작업에서 이어간다. 초안 작성, 게시, 자동 병합 설정, 실제 병합, 브랜치·워크트리 정리는 서로 다른 승인이다.

## 2. 요구사항을 찾고 판정하는 규칙

- **대상**: 호스트·원격 저장소 불변 ID·로그인 주체·기준 브랜치와 SHA·작업 HEAD·워크트리 ID·모듈·빌드 대상·변경 파일 판본·검사 환경을 한 묶음으로 기록한다. `origin`과 `upstream` 이름만으로 원본을 정하지 않는다. 원격 별칭, HTTPS/SSH, GitLab 중첩 그룹, 이전·개명, 삭제된 Fork, 읽기 전용 미러, 아직 원격이 없는 폴더를 처리한다.
- **규칙**: 플랫폼의 브랜치 규칙·필수 검사·보호 정책과 기준 브랜치의 `CONTRIBUTING`, `CODE_OF_CONDUCT`, `SECURITY`, `LICENSE`, CODEOWNERS, 이슈 양식, PR/MR 템플릿, 개발 문서, DCO/CLA, 커밋 형식·서명·변경 기록·테스트 요구를 먼저 제시한다. HEAD에서 규칙을 지웠다고 원본 요구를 해제하지 않는다. 기여자가 확인할 수 없는 조직 규칙은 미확인이다. 서명된 커밋, DCO 서명 문구, CLA 동의는 별도 조건이며 자동 동의하지 않는다.
- **환경**: CI 매트릭스와 재사용 워크플로, 잠금 파일, 프로젝트 버전 선언, `.tool-versions`, `.mise.toml`, Dev Container, Make·Taskfile·justfile, `.editorconfig`·린터·훅·Spec Kit, 서브모듈·LFS, 로컬 설치 실측을 구분한다. 문서 속 명령은 근거이지 실행 권한이 아니다. 원격 include는 명시적 승인과 고정 판본이 없으면 미해결로 남긴다. `AGENTS.md` 등은 기여 지침으로만 다루고 정책 변경 권한을 주지 않는다.
- **멀티언어**: 루트와 선언된 워크스페이스부터 찾고 중첩 Git, 링크 탈출, 생성물·벤더·캐시·바이너리는 기본 제외한다. 모듈별 언어·버전 범위와 의존 그래프를 구성한다. 공용 스키마·잠금·빌드 도구 변경 시 역의존과 전체 CI를 포함한다. 탐색 한도 초과·동적 선언·평가 불가능한 조건은 `분석 일부`로 표시한다. 이름이 같은 `.ts` 번역 파일과 TypeScript, 예제와 실제 제품을 구분한다.
- **판정**: 각 항목은 `충족 / 조치 필요 / 확인 불가 / 적용 제외`에 필수·조건부·선택을 붙인다. 필수 미충족은 차단, 필수 미확인은 보류, 적용 제외는 근거가 있어야 한다. ‘로컬 준비’, ‘초안 가능’, ‘제출 요건’, ‘병합 가능’ 상태를 나눈다. 제출 전에만 가능한 검사와 PR 생성 뒤에만 가능한 검사를 구분해 순환 차단을 피한다. 예외는 이유·승인자·유효기간과 함께 남기며 서버 규칙을 우회할 수 없다.

## 3. 언어·프레임워크별 확장표

아래는 **목표 지원표**다. 명령 이름은 탐지 후보이며 그대로 실행하는 기본 스크립트가 아니다. `기존 확장`도 표 전체가 이미 된다는 의미는 아니다. 저장소 정의와 지원 OS를 우선하며 파서가 모르는 파일은 근거로만 노출한다.

| 순서 · 언어 | 탐지와 버전 근거 | 필수 진단·검증 후보 |
|---|---|---|
| 1 기존 확장 · Swift/ObjC | `Package.swift`, `Package.resolved`, `.swift-version`, Xcode 프로젝트·워크스페이스, Podfile | Swift tools와 컴파일러, SDK·deployment target, scheme·시뮬레이터, 서명 필요 여부 분리. SwiftPM·XCTest·Swift Testing·lint |
| 1 기존 확장 · Java/Kotlin/Scala | POM·부모 BOM, Maven/Gradle Wrapper, `gradle/libs.versions.toml`, `build.sbt` | JDK toolchain·bytecode·플러그인, 모듈과 프로필, Wrapper 무결성, `check`·테스트·정적 검사. Android SDK·NDK·에뮬레이터는 별도 |
| 1 특화 · eGovFrame | 프레임워크 버전, Spring 구성, JAR/BOM, XML·WAR, 사내 저장소 단서 | `javax`/`jakarta`, servlet·WAS·JDK 조합, 중복 JAR, 테스트 DB·프로필. 인트라넷 불가를 의존성 누락과 구분. 비공개 저장소 인증값 수집 금지 |
| 1 기존 확장 · JS/TS | `package.json` engines·packageManager, npm·pnpm·Yarn·Bun lock, workspace, Nx/Turbo | 서로 다른 잠금 파일 충돌, Node/Corepack, 대상 패키지의 타입·lint·단위·브라우저 검사. 설치 훅과 네이티브 모듈 별도 승인 |
| 1 기존 확장 · Python | `pyproject.toml`, uv/Poetry/Pipenv/Conda, requirements, `.python-version`, tox/nox | 인터프리터 범위·가상환경·네이티브 라이브러리, Ruff·mypy·pytest와 버전별 테스트. 시스템 Python 변경 금지 |
| 1 기존 확장 · C/C++ | CMake presets, Meson, Autotools, Make, vcpkg·Conan, 헤더와 플랫폼 | 컴파일러·ABI·아키텍처, pkg-config, 시스템 라이브러리, CTest·프로젝트 테스트. OpenSSH·OpenSSL 기여는 각 `INSTALL`·기여 절차와 공식 호환성 테스트 기준을 적용 |
| 1 기존 확장 · Go | `go.mod`, `go.sum`, `go.work`, toolchain, vendor | 중첩 모듈과 replace, CGO·빌드 태그·대상 플랫폼, fmt·vet·test와 CI 행렬 |
| 1 기존 확장 · Rust | `Cargo.toml`, lock, `rust-toolchain.toml`, workspace | MSRV, 채널·target·feature 조합, fmt·Clippy·test, build.rs 실행 경계 |
| 2 기존 확장 · .NET | `global.json`, solution, csproj/fsproj, NuGet lock | SDK 롤포워드·TFM·RID·workload, restore/build/test/format 분리, Windows 전용 작업 표시 |
| 2 신규 · Ruby/PHP | `.ruby-version`, Gemfile.lock, gemspec, Composer 선언·lock | Bundler, PHP extensions, RuboCop·RSpec, PHPStan·PHPUnit. 플러그인 설치 확인 |
| 2 신규 · Dart/Flutter | pubspec, lock, FVM, 대상별 플랫폼 폴더 | 채널·엔진·Android/iOS SDK, analyze·test와 기기 필요 작업 분리 |
| 2 신규 · 임베디드 | `platformio.ini`, west manifest, Zephyr, 보드 설정·링커 맵 | 보드·MCU·툴체인·메모리 제약, 호스트 테스트·교차 빌드·실물 검사 분리. 플래시 자동 실행 금지 |
| 2 확장 · Shell/PowerShell·문서 | shebang, PSScriptAnalyzer, Markdown, Sphinx·MkDocs·DocC | 셸 호환성, ShellCheck·shfmt, 링크·맞춤법·문서 빌드, 생성물 반영 규칙 |
| 2 확장 · SQL/데이터 | schema·마이그레이션, dbt, 노트북, 스키마 계약 | DB 종류·버전·확장, 빈 테스트 DB에서 전진·복구, 데이터 품질. 운영 DB 연결 금지 |
| 2 확장 · 인프라 | Docker·Compose·Helm·Kustomize, Terraform/OpenTofu lock, Ansible | 플랫폼·프로필과 도구 버전, 정적 검증·렌더링. 원격 상태 조회, 비용, 실제 배포는 분리 |
| 3 후속 · 기타 | Elixir/Mix, Erlang, LuaRocks, R/renv, Julia, Zig, Bazel, Nix | 선언·잠금·환경 준비부터 추가. 판별 근거와 테스트 저장소가 확보될 때만 실행 지원 등급으로 승격 |

각 언어 어댑터는 `탐지 근거 → 요구 범위 → 실측 방법 → 비교기 → 해결 후보 → 재검사`를 반환한다. 버전 비교는 SemVer 하나로 통일하지 않고 Swift tools·PEP 440·Node 범위·JDK·SDK 등 생태계별로 검증한다. 런타임과 잠금 파일은 프로젝트 도구를 우선한다. 전역 버전 전환·패키지 전체 업데이트·잠금 파일 재생성은 기본 해결책이 아니다. 해결 후보는 [선택 앱](workbench-renewal-tools.md)과 연결한다.

## 4. GitHub와 GitLab 기능 대응표

`A`는 조회와 로컬 초안, `B`는 사용자 승인 후 쓰기, `C`는 관리·배포처럼 추가 권한이 필요한 동작이다. 서비스의 모든 기능이 같은 이름·권한·API로 제공되지는 않는다. **지원 범위에 없는 작업도 해당 저장소의 공식 웹 화면까지 이동**할 수 있도록 하되 웹 이동을 네이티브 지원으로 표시하지 않는다.

| 영역 | GitHub | GitLab | 제품에서 할 일 |
|---|---|---|---|
| 계정·저장소 | 사용자·조직, 리포지토리, Fork | 사용자·그룹·하위 그룹, Project, Fork | A 호스트·계정·권한·기본 브랜치·원본 비교, B 복제·Fork 생성·안전한 동기화 |
| 코드 | 브랜치·태그·커밋·비교·blame | Repository·branches·tags·compare | A 변경점·작성자·서명·충돌 확인, B 워크트리·브랜치·선택 커밋·push. 강제 push는 기본 제공하지 않음 |
| 문제·기획 | Issues·Forms·하위 이슈·관계·마일스톤 | Issues·Work items·설명 템플릿·관계·마일스톤 | A 중복 검색·분류·본문 초안, B 생성·수정·댓글·담당·라벨·닫기·재열기. 비공개 신고를 공개 이슈로 전환 금지 |
| 제출 | Pull requests·Draft·base/head | Merge requests·Draft·source/target·IID | A 변경 검토·템플릿·기준 브랜치·필수 검사, B 초안 생성·내용 갱신·리뷰 요청·준비 전환 |
| 코드 리뷰 | Reviews·review threads·suggestions·CODEOWNERS | Discussions·diff notes·suggestions·approvals | A 미해결 스레드·새 커밋에 가려진 지적 확인, B 답변·수정 제안·해결·재요청. 승인 주체와 작성자 분리 |
| 병합 | 보호 규칙·rulesets·queue·auto-merge | Protected branches·approval rules·merge trains | A 최신 SHA와 충족 조건, C 허용된 병합 방법·대기열·취소. 상태 불명 시 차단 |
| 자동화 | Actions·workflow runs·jobs·checks·artifacts | Pipelines·jobs·stages·child pipeline·artifacts | A 실패 단계·테스트·산출물, B 재실행·취소·승인된 수동 실행, C 환경 배포 승인. 외부 Fork 코드는 기본 읽기 전용 |
| 프로젝트 보드 | 사용자·조직 Projects v2, 필드·iteration·draft item | 프로젝트·그룹 Issue Boards, 라벨·iteration·epic | A 필터·내 작업, B 항목 등록·필드/상태 이동. GitLab Project 자체는 저장소이므로 보드와 혼동 금지 |
| 위키·문서 | Wiki 별도 Git 저장소, Pages | Project/Group Wiki, Pages | A 검색·이력·미리보기·링크, B 별도 초안·차이·발행. 원본 SHA 불일치 시 재검토. Pages 배포는 C |
| 논의·알림 | Discussions, notifications, mentions | 토론·스레드, To-Do, notifications | A 통합 받은 편지함, B 답글·읽음·구독. 동등 기능이 없으면 웹 경로와 이유 표시 |
| 배포·산출물 | Releases·assets·Packages·GHCR·deployments | Releases·assets·Package/Container Registry·environments | A 버전·출처·서명·체크섬, B 초안·업로드, C 태그·게시·배포·롤백. 빌드와 게시 권한 분리 |
| 보안·품질 | Advisories·Dependabot·code scanning·secret scanning | 의존성·취약점·품질 보고서·보안 정책 | A 허용된 경고 요약과 비공개 처리 경로, B 개선 작업 연결. 발견된 비밀값·로그 원문은 수집하지 않음 |
| 설정·확장 | 팀·협업자·Apps·hooks·runners·environments | Members·integrations·webhooks·runners·권한·변수 | A 승인된 구성과 누락 사항, C는 명시 지원한 항목만. 비밀값 회수·관리자 설정 일괄 변경 금지 |
| 서비스 고유 기능 | Codespaces·Gists·Sponsor 등 | Web IDE·Snippets·서비스별 확장 등 | 계정·서버 버전별 지원 상태와 공식 웹 연결. 새 API 추가 시 어댑터별 검사·권한 매트릭스 갱신 |

### 기여 양식과 게시 안전성

- **Issue 작성**: 원본 저장소와 공개 범위 → 기존 이슈 검색 → 버그/기능/문서 양식 → 재현 단계·기대값·실제값·환경·개인정보 제거 → 미리보기. 필수 체크박스는 사용자가 결정한다. 지원하지 않는 Issue Form은 내용을 복사할 수 있는 로컬 초안과 공식 폼을 제공한다.
- **PR/MR 작성**: 원본·Fork 방향, 변경 요약, 관련 이슈, 확인한 테스트와 미실행 사유, 관련 문서·스크린샷·호환성·복구 계획, reviewers와 draft 상태를 검토한다. `Fixes` 등 자동 종료 문구는 별도 승인한다. 모델이 초안을 만들더라도 명령 실행·서명·게시를 대신 승인하지 않는다.
- **CI 이용**: 마지막 녹색 아이콘보다 요청된 commit SHA에 대응하는 필수 검사 전체를 확인한다. 대기·무시·허용 실패·취소·타임아웃·권한 부족과 실제 실패를 분리한다. 외부 Fork의 코드를 상위 저장소 시크릿이 있는 환경에서 자동 재실행하지 않는다. 로그는 필요한 구간만 사용자 요청 시 가려서 표시하고 모델 전송은 별도 검토한다.
- **보드·Wiki**: 스프린트의 상태와 원격 컬럼·사용자 정의 필드를 사용자가 매핑한다. `원격에서 가져오기 / 로컬만 유지 / 양쪽 비교 후 발행`을 분리한다. 삭제·이동·다대일 매핑·필드 누락은 자동 해결하지 않는다. Wiki는 저장 전 원격 원문과 내 초안을 3자 비교하고 첨부파일과 링크의 외부 공개 범위를 검토한다.
- **오프라인·재시도**: 서비스·호스트·계정·저장소 ID·객체 종류·원격 ID를 키로 쓴다. `#12`와 `!12`를 혼동하지 않는다. 페이지네이션, 권한 회수, SSO·만료·429 대기, 자체 GitLab 버전과 인증서 정책을 반영한다. 쓰기 직전 대상·계정·권한·HEAD·원문 판본·첨부 해시·본문을 재검사한다. 응답 유실은 ‘발행 확인 필요’로 남기고 원격 대조 전 재전송하지 않는다. 재연결 시 예약된 쓰기를 자동 재생하지 않는다.
- **인증 경계**: 호스트의 `gh`/`glab` 등 승인된 인증 경로를 재사용한다. [사이트 암호](workbench-renewal-passwords.md)를 꺼내 API 인증에 사용하지 않는다. 다른 호스트로 리디렉션될 때 자격정보를 전달하지 않는다. 환경의 외부 연결 정책, 저장소별 사용자 승인, 서비스 권한이 모두 필요하다. 권한이 없는 기능과 해당 제품에서 지원하지 않는 기능은 구분한다.

## 5. 구현과 인수 순서

| 단계 | 인수 기준 |
|---|---|
| `CON-01` 정적 요구 분석 | 신규·기존 언어마다 정상·버전 충돌·악성 선언·오프라인 샘플. 하나의 저장소에서 JS+Java+Python 모듈을 별도 판정하고 진단만으로 설치·훅·프로젝트 코드 실행이 0건이어야 한다. |
| `CON-02` 준비와 검사 | 프로젝트 단위 도구 선택 후 재진단. 사라진 워크트리·변경된 lock·기준 SHA 불일치 시 이전 승인 거부. 실패·미실행은 통과가 아니다. |
| `CON-03` 원격 읽기 | GitHub 개인·조직·Fork, GitLab.com·등록한 자체 GitLab·중첩 그룹, 권한 없는 계정과 동일 이름의 서로 다른 저장소를 검증한다. 첫 화면은 네트워크 없이도 동작한다. |
| `CON-04` 기여 왕복 | 허가된 시험 저장소 두 곳에서 Issue → 작업 → 브랜치 → 검사 → Draft PR/MR → 리뷰 → 수정 → CI → 병합 검토. 중간 취소·권한 변경·연결 단절·중복 제출을 검증한다. |
| `CON-05` 보드·Wiki·운영 | 프로젝트 필드 충돌, 동시 Wiki 수정, 실패한 파이프라인 재실행, 릴리즈 초안·다운로드 검증. 서비스별 네이티브/웹 전용/권한 부족/지원 안 함을 버전별 표로 제공한다. |

**우선 실증할 예제**: eGovFrame 다중 모듈 프로젝트의 의존성 충돌, OpenSSH 또는 OpenSSL 문서 변경의 플랫폼별 기여 절차, Swift+CLI 혼합 프로젝트의 스프린트와 CI, GitLab 하위 그룹의 보호 브랜치 MR. 외부 프로젝트에는 검증을 위해 실제 Issue나 PR을 만들지 않는다.

공식 기준: [GitHub REST](https://docs.github.com/en/rest), [Projects API](https://docs.github.com/en/issues/planning-and-tracking-with-projects/automating-your-project/using-the-api-to-manage-projects), [Wiki 권한](https://docs.github.com/en/communities/documenting-your-project-with-wikis/changing-access-permissions-for-wikis), [GitLab REST](https://docs.gitlab.com/api/rest/), [Issue Boards](https://docs.gitlab.com/api/boards/), [Wikis](https://docs.gitlab.com/api/wikis/), [Fork MR 파이프라인](https://docs.gitlab.com/ci/pipelines/merge_request_pipelines/). 각 기능은 대상 서비스·요금제·버전에서 다시 검증한 뒤 노출한다.
