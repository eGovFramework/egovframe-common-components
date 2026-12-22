# 개발 환경 운영 가이드

## 에이전트 → 에이전트 실행

프로젝트, 실행 터미널과 OMP 모델을 선택한 뒤 실행 대상을 확인한다. Herdr·OMP·Claude Code·Codex·Hermes는 설치 및 프로세스 상태를 확인한다. 설치 확인은 제공자 인증이나 사용 한도 확인이 아니다.

[Muse](https://ai.meta.com/muse/download/), [ChatGPT dots](https://chatgpt.com/dots), [Claude Duet](https://claude.ai/duet) 중 하나를 선택해 공식 웹, 설치 안내 또는 확인된 Mac 앱을 연다. 개발/운영도구 → 개발환경 → 환경 점검의 선택 항목에서도 이동할 수 있다. ChatGPT 앱 설치가 dot 활성화를 뜻하지 않으며 일반 Claude와 Duet은 별도 앱이다.

유효한 개인 네트워크 프로필에서만 열 수 있다. 직접 작성한 공개용 요청을 미리 보고 복사하면 클립보드를 덮어쓴다. 원격 서비스에 자동 전송하지 않으며 붙여넣기, 로그인, 권한 부여, 최종 전송은 사용자가 한다. 클립보드는 기기 간 공유될 수 있다. `maru assistants status`로도 설치 여부와 제한을 확인한다.

## 에이전트 → 토큰 최적화

- **도구 관리**: Apple Silicon Mac의 사용자 전용 `~/.local/share/maru-tools/bin`에 RTK OSS, Context Mode, QMD를 개별 설치한다. 최신 버전 조회는 GitHub와 npm에 접속한다. MARU 관리 버전이 검증판보다 낮으면 업데이트를 승인할 수 있다. 이전 버전 폴더는 보존한다. 외부 설치는 원래 관리자로 갱신한다. RTK 누적 통계는 `rtk gain` 추정치다. 합성 로그의 바이트 감소율과 모델 청구량은 다르다.
- **에이전트 연동**: OMP, Claude Code, Codex의 기본 사용자 설정에 적용된다. RTK는 읽기 전용 `git status` 요약을 권하는 지침이다. 모든 명령을 자동 변경하지 않는다. Context Mode는 `ctx_index`와 `ctx_search`로 긴 출력을 다룬다. 실행 도구도 포함하므로 신뢰하는 환경에서만 활성화한다. 설정 파일별 직전 사본은 사용자 전용 `packages/token-agents/`에 보관한다. 외부 편집 후에는 복원을 중단한다. 민감한 설정이 포함될 수 있어 백업을 공유하지 않는다.
- **인덱스 관리**: Git 최상위 폴더를 선택한다. CodeGraph는 코드, QMD는 `docs/` 아래 허용한 Markdown의 로컬 키워드 검색용이다. QMD는 문서 원문을 저장하며 자동 임베딩을 하지 않는다. 비공개·인증 자료는 선택하지 않는다. QMD를 에이전트에 연결하려면 같은 프로젝트를 선택한 채 에이전트 연동에서 승인한다. 사용자 전역이므로 다른 작업의 모델에도 검색 결과가 전달될 수 있다. 비활성화 후 인덱스를 제거하고 앱을 재시작한다.
- **절감 통계**: 기록과 합성 예시를 구분한다. [Home과 Brain 도구 재설정](server-recovery.md)은 관리 → 설치 및 복원 → 서버 도구 복원에서 승인한다.

## 에이전트 → 벤치마크

측정 이력은 최근 100건의 지표를 보관하며 보고서로 내보낼 수 있다. 첫 텍스트는 OMP의 첫 본문 이벤트, 처리량은 출력 토큰을 전체 요청 시간으로 나눈 값이다. 모델 자체의 생성 속도나 실제 청구 금액이 아니다. 이벤트·사용량·단가가 제공되지 않으면 미확인으로 표시한다.

### 내 문제와 풀이 비교

두 탭 모두 `omp models ls --no-extensions --json`의 대화 모델을 이름이나 제공자로 검색한다. Contributor 표시 모델은 제외한다. 목록에 있어도 로그인·사용 한도와 도구 지원은 별도다. 선택은 두 탭에서 공유하고 OMP 기본 설정은 바꾸지 않는다.

- **내 문제**: 모델 하나를 고르고 첫 줄에 질문(240자 이내), 이후 줄에 선택적으로 비민감 로그를 붙인다(전체 8 KiB). Git 프로젝트를 고르면 CodeGraph와 QMD 또는 Markdown에서 찾고, 선택하지 않으면 공개 도구 문서 색인을 사용한다. 로그는 설치된 RTK·Context Mode로 처리한다. 질문과 발췌를 전송 전에 확인한다. 비밀 탐지는 완전하지 않다. 외부 제공자에 보낼 권한이 없는 자료는 넣지 않는다. `[번호] "원문"`이 일치하지 않고 남은 근거가 있으면 한 번 더 질문한다. 인용 일치는 정답을 보장하지 않는다.
- **풀이 비교**: 서로 다른 두 모델로 CSV·디버깅·SQL·일정 최적화·서버 장애 5문제를 푼다. 문제만 → 근거 하나 → 근거 단계 실패 시 근거 두 개 순이다. 모델당 10~15번 풀이하며 도구 사용은 추가 요청이 발생한다. 과금과 한도는 각 제공자 기준이다. 생성된 명령이나 SQL은 실행하지 않는다. 근거 단계에서는 실제 근거 읽기 성공도 필요하다.
- 각 풀이는 별도 임시 작업 공간에서 실행한다. 근거 도구는 제공한 발췌만 읽는다. OMP 기본 환경 메타데이터도 전달될 수 있다. 응답 모델이 다르거나 호출에 실패하면 기존 결과를 덮어쓰지 않는다. 앱에는 마지막 비교의 모델·시각·판정·측정값만 `~/Library/Application Support/MARU WorkBench/problem-lab/last.json`에 저장한다. 단계별 시간 중앙값에는 OMP 실행·통신·도구 사용이 포함된다. 모델별 토큰 기준은 다르다.

```sh
maru studio tokens status --tab lab
# models의 id 두 개를 A와 B에 지정하고 승인 내용을 확인한다.
maru studio tokens plan lab-compare --tab lab --model-a "$A" --model-b "$B"
maru studio tokens apply lab-compare "$approval" --tab lab --model-a "$A" --model-b "$B"
printf '%s' 'Reciprocal Rank Fusion' | maru studio tokens plan solve-ask --tab solve --model-a "$A" --stdin
```

### 코딩 · Qwen4 우선 자동 수정

**에이전트 → 벤치마크 → 코딩**에서 문제를 설명하고 입력·기대값을 JSON 배열로 적는다. 예를 들어 “정수 배열의 합을 반환하세요”의 테스트는 다음과 같다.

```json
[{"input":[2,-1,4],"expected":5},{"input":[],"expected":0}]
```

- 개인 프로필에서 등록된 Brain과 OMP의 `brain-uncensored`가 필요하다. 서버의 기본 설정은 바꾸지 않는다. 승인하면 `medium`으로 JavaScript `solve(input)`을 생성한다. 함수는 동기적으로 JSON 값을 반환해야 한다. 프로젝트, 패키지, 파일·네트워크 접근은 지원하지 않는다.
- 전체 요청은 UTF-8 8 KiB, 테스트는 1~32개다. 테스트마다 별도로 격리한 JavaScriptCore에서 실행한다. 입력만 실행기에 보내고 기대값은 바깥에서 비교한다. 배열 순서와 값의 타입은 구분하며 객체 키 순서는 무관하다. 제공한 테스트 통과는 모든 입력의 정답을 보장하지 않는다.
- 코드 32 KiB, 결과 128 KiB까지 지원한다. 테스트마다 CPU 1초·실행 2초·스택 4 MiB를 제한하고 메모리 사용량이 128 MiB를 넘으면 중단하도록 감시한다. 격리를 준비하지 못하면 코드를 실행하지 않는다.
- 처음에는 문제만 보낸다. 실패하면 직전 코드와 첫 실패의 입력·기대값·실제 결과 또는 오류를 보내 최대 세 번 수정한다. 매번 첫 테스트부터 다시 확인하고 전부 통과하면 멈춘다. 모델 요청당 최대 900초이며 통신·인증·격리 환경 오류는 다른 제공자에 넘기지 않는다.
- 세 번 수정해도 실패하면 위임할 OMP 모델을 직접 선택한다. 같은 문제와 테스트가 필요하다. 외부 전송 대상·문제·직전 코드·첫 실패를 확인하고 별도 승인해야 한 번만 위임한다. 위임 결과도 똑같이 검사한다. 요금과 공유 권한을 확인하고 비밀·개인 자료는 입력하지 않는다.
- 마지막 코드, 판정 이력, 문제와 테스트의 일치 여부 확인용 해시, 첫 실패 사례가 `~/Library/Application Support/MARU WorkBench/problem-lab/repair.json`에 남는다. **결과 삭제**로 지울 수 있다. 코드가 프로젝트에 자동 반영되지는 않는다.

```sh
input='{"problem":"정수 배열의 합을 반환하세요","tests":[{"input":[2,-1,4],"expected":5},{"input":[],"expected":0}]}'
printf '%s' "$input" | maru studio tokens plan repair-run --tab repair --stdin
# 내용을 검토한 뒤 위에서 받은 승인 토큰 사용
printf '%s' "$input" | maru studio tokens apply repair-run "$approval" --tab repair --stdin
maru studio tokens status --tab repair
# 위임 가능한 경우에만 상태 목록의 id로 별도 승인 요청
printf '%s' "$input" | maru studio tokens plan repair-delegate --tab repair --model-b "$model" --stdin
```

## 시작하기

**개발/운영도구 → 개발환경 → 터미널 → CodeGraph**에서 실행 버전을 확인한다. 미설치 상태에서는 mise와 Node.js를 준비한 뒤 **설치 및 활성화**를 승인한다. 기존 사용자 설정은 교체하지 않는다. **프로젝트 선택**으로 Git 저장소 또는 워크트리 루트를 선택하고 **인덱스 생성**을 누른다. 각 워크트리의 `.codegraph/`에 따로 저장하며 새 인덱스는 Git에서 제외된다. 이후 **변경분 동기화**로 수정 내용을 반영하거나 버전 변경 시 **전체 재구축**을 선택한다.

**CodeGraph → 에이전트 자동 연결**에서 OMP(기존 별도 프로필 포함), Claude Code, Codex, Claude Desktop의 사용자 설정을 확인한다. **미등록 앱 연결**에서 경로를 검토하고 승인하면 해당 앱에만 추가한다. 기존 등록과 비활성화 설정은 유지한다. 새 프로필을 만들면 다시 확인한다. 새 세션을 열고 Claude Desktop은 완전히 종료 후 재실행한다. 프로젝트 신뢰 승인은 각 앱에서 직접 진행한다.

**MCP 응답 확인**은 로컬 서버의 `codegraph_explore` 제공 여부를 확인하며 개별 세션의 실제 연결과는 다르다. 프로젝트에서 `codegraph query 심볼명`으로도 검색할 수 있다.

프로젝트에서 새 프로젝트(⌘N)를 선택한다. 새 이름은 영문 소문자로 시작하고 숫자와 하이픈을 포함해 50자 이내로 입력한다. 설정(⌘,)에서 지정한 폴더(기본 ~/Developer) 아래 personal, si, public을 사용한다. 변경 시 기존 프로젝트를 옮기지 않는다. 기존 폴더를 선택하면 파일을 읽기만 한다. 프로젝트 생성은 항상 업무 영역 아래 새 폴더를 만든다. Git 원격 등록과 첫 커밋은 별도다.

| 메뉴 | 동작 | 확인할 점 |
|---|---|---|
| eGovFrame · Spring | pom.xml과 Gradle 선언, Servlet API, Wrapper 표시 및 Spring Initializr 열기 | 정적 단서이므로 상속·플러그인 해석과 실행 검증은 별도 |
| 데이터베이스 | PostgreSQL 17, MariaDB 11.4, Redis 설치 및 일시 실행 | Homebrew 사용자 서비스만 제어한다. 기본 포트 관측은 DB 접속 검증과 다르다 |
| 컨테이너 | OrbStack 설치·실행, 로컬 Docker 컨테이너 시작·중지 | 일반 사용자 소켓의 앞 60건을 표시한다. Compose는 실행하지 않는다 |
| 프로젝트 | Java·Maven, Node·pnpm, Python 시작 파일과 mise.toml 생성 | 프레임워크 의존성을 추가하기 전 팀 JDK 기준을 확인한다 |
| 터미널 | Ghostty에서 프로젝트 열기, Herdr·OMP 실행, CodeGraph 관리 | 신뢰하는 작업 폴더인지 확인하고 실행한다 |
| SSH 설정 | OpenSSH 설정과 키·에이전트 점검 | 연결 → 네트워크에서 이력과 GitHub 인증을 확인한다 |

## CLI

```sh
maru studio java status --folder "$PWD"
maru studio database
maru studio containers
maru studio terminal
maru studio access
maru studio projects plan si-java --name sample-api
# 위 계획과 대상 경로 검토 후 출력된 token을 사용한다.
maru studio projects apply si-java "$token" --name sample-api
maru av health
```

각 화면의 rows[].buttons[].id가 현재 가능한 작업이다. 동일한 옵션으로 plan ID와 apply ID TOKEN 순서로 요청한다. 승인 전후 상태가 다르면 다시 조회한다. 임의 프로젝트의 Wrapper, Git 훅, Docker Compose를 검사 과정에서 실행하지 않는다.

## 운영과 복원

- 앱 제거 후에도 프로젝트, 데이터, Homebrew 패키지와 기록이 남는다. 기존 Homebrew 설치와 교체된 영수증은 외부 관리로 표시한다. Cask 시스템 앱은 각 공급사의 제거 절차를 따른다.
- 서비스 실행 전 바인딩 주소와 접근 권한을 확인한다. 설치로 데이터 디렉터리가 만들어질 수 있다. 중지는 접속에 영향을 준다. 삭제 전 데이터 백업은 별도로 한다.
- 프로필의 관리 항목 저장은 패키지 이름을 보관한다. 프로필별 누락 항목을 선택한 뒤 변경 목록을 검토한다. 기존 설치를 제거하거나 로그인 상태를 바꾸지 않는다.
- 로컬 백업은 ~/Library/Application Support/MARU WorkBench에 있다. 테마 설정 백업에는 개인 설정이 포함될 수 있다. 공유 저장소에 커밋하지 않는다.
- 기본 테마 파일은 dotfiles의 dot_config/ghostty, dot_config/starship.toml, dot_config/herdr와 .chezmoitemplates/herdr-config.toml에서 관리한다. 네트워크 프로필은 설치 프로필과 독립적이다.
- 검사 추이는 최근 30개 기록이다. 서명 수정 후 72시간 이상 또는 최근 정기 검사 시도 후 8일 이상 경과 시 점검을 안내한다. 검사 대상 없음, 갱신 실패, 미완료를 구분한다.

## 검증

저장소 루트에서 다음 순서로 실행한다. package.sh는 연결된 dotfiles 규격이 필요하다.

```sh
/usr/bin/python3 -B -m unittest
bash test-repos.sh
./package.sh
bash test-release.sh
```

마지막 명령은 ZIP을 풀고 임시 홈에 설치한 뒤 중복 설치 차단, 내장 정책, Git 프로젝트 생성과 덮어쓰기 방지를 확인한다. 서버 시작과 종료는 모의 테스트로 확인한다. 실서버 연결이나 기관 인증을 보장하지 않는다.

## 프로젝트 모음 · 3.0

`maru studio inventory` 또는 프로젝트 모음에서 ~/Developer 아래 personal, si, public 직속 작업 폴더를 확인한다. 숨긴 폴더와 심볼릭 링크는 제외한다. 로컬 Git 추적 브랜치 기준의 차이를 표시하고 원격 주소나 커밋 내용을 읽어 전송하지 않는다. 아직 가져오지 않은 원격 변경은 표시되지 않는다. 워크트리는 별도로 표시한다.

검색창에 저장소명이나 브랜치, 기술을 입력한다. 별을 누르면 이 Mac에 즐겨찾기를 보관한다. 버전 확인 필터로 홈 mise 설정과 다른 선언을 찾아 런타임이나 터미널 화면으로 이동한다. 범위와 별칭은 실제 빌드 결과를 보장하지 않는다.

## 개발/운영도구 또는 로컬 LLM 환경 → 환경 점검

환경을 선택한 뒤 점검할 항목을 검색하고 설치 후보를 고른다. 선택한 패키지는 설치 및 복원에서 다시 확인하고 승인한다. 점검 기록에서는 저장한 결과를 비교한다. JSON과 Markdown으로 보관할 수 있다.

기존 점검 이력과 설치 목록은 유지한다. 연결된 chezmoi-dotfiles의 `docs/maru-environments-v3.json`에서 필수·조건부 필수·선택 기준을 읽는다. 원본이 없으면 내장본을 사용한다. 개발환경과 조직 정책의 기본 도구 기준은 `docs/maru-standards-v1.json`을 유지한다. 네트워크 프로필은 바꾸지 않는다.

- 개발환경: [eGovFrame 5.0 시작 가이드](https://www.egovframe.go.kr/docs/5.0/getting-started)의 개발 도구용 JDK 21과 Maven 캐시의 JUnit을 점검한다. 특정 편집기는 요구하지 않는다.
- 실행환경: 웹 MVC 기준 JDK 17 이상, eGovFrame RTE와 Spring MVC가 필수다. mise에서 활성 Java가 없으면 macOS 기본 JDK를 확인한다. Maven 캐시는 라이브러리 준비 근거이지 배포 증명이 아니다. **적용 범위·제품 선택**에서 WAS와 DB는 사용할 때만 필수로 집계한다. 기본값은 웹 서비스 사용, DB 해당 없음이다. 개발·빌드 도구와 데이터 접근 방식은 선택이다.
- 운영환경: 시스템 로그·서비스·HTTP 도구에 더해 [모니터링·소통](https://www.egovframe.go.kr/home/sub.do?menuNo=17), 백업·복원, 보안 기능을 필수로 본다. 특정 제품은 강제하지 않는다. 로그 통합, 원격 접속, 배포, 인증서는 선택이다. 설치와 실제 작동을 구분한다. **직접 확인 · 외부 포함**은 사용자가 실제로 확인한 항목만 기록하며 30일 뒤 만료된다. 자동 검증이나 기관 인증이 아니다.
- 로컬 LLM 환경: 탭 선택·새로고침·점검표 저장 시 개인 네트워크 프로필과 기존 SSH 신뢰 설정으로 조회한다. Apple Silicon, Splash, 실행 중인 Qwen4, 이미지 입력용 mmproj, 최적화 작업대, API 응답이 필수다. 텍스트 전용 모델의 일반 요건이 아니라 현재 이미지 입력 구성 기준이다. 공개 헤드라인을 한국어로 번역하고 한 문장으로 요약하는 MARU Trend와 Tailscale은 선택이다. 연결할 수 없을 때는 누락이 아니라 미확인으로 표시한다.

점검표 저장을 누르면 ~/Library/Application Support/MARU WorkBench/standards 아래 프로필 폴더에 JSON 파일이 생긴다. 이전에 같은 프로필로 저장한 결과와 변경점을 비교한다. 파일에는 기준 식별자, 프로필, 허용된 도구 이름, 필수 여부와 판정이 있다. 조직 밖으로 내보내기 전 소프트웨어 목록 공개 정책을 확인한다. 원본 CLI 응답에는 상세 정보와 저장 경로가 있으므로 공유에는 저장된 파일만 사용한다.

```sh
maru baseline si
# 위 결과의 token으로 동일한 상태에서 점검표를 저장한다.
maru baseline si export "$token"
maru baseline llm
maru baseline llm probe
```

앱 자체는 Apple 공증 전 로컬 서명 빌드다. 개발 환경 점검 결과는 제품 실행, 계정 권한, 기관 보안 요건의 충족을 보증하지 않는다.

### 개발/운영도구 → 실행환경 · 운영환경

서비스에서 적용 범위와 제품을 선택한다. 패키지와 런타임은 환경별 기준으로 나뉘며 데이터베이스·컨테이너는 개발 환경과 같은 Mac을 관리한다. 운영 서버에 자동으로 접속하거나 배포하지 않는다.

실행환경 → eGovFrame JAR 또는 `maru baseline si jars`에서 이 Mac의 Maven 기본 캐시에 있는 모듈과 설치 상태를 확인한다. 파일명으로 검색할 수 있다. 다른 경로의 설치, 프로젝트의 의존성 선택과 실제 서버 배포 여부는 별도로 확인한다.

### 로컬 LLM 환경 → 추론 엔진 · LLM 모델 · 선택 서비스

관리 화면은 장비·Splash·LLM 모델 세 묶음으로 센다. Splash 구성에서 엔진과 API를, LLM 모델 구성에서 Qwen4 본체·이미지 입력·최적화 작업대를 확인한다. 하위 필수 점검 하나라도 실패하면 해당 묶음이 점검 대상으로 표시된다. 저장한 점검표는 개별 판정을 유지한다. MARU Trend는 선택 서비스에서만 확인한다.

### 로컬 LLM 환경 → LLM 모델 → 구성

- 기본 Qwen4는 연결된 추론 장비의 실행 상태와 이 Mac의 백업을 구분한다. 추가 모델은 보관함에 모델별 폴더를 만들고 Finder에서 해당 폴더에 GGUF와 mmproj 파일을 넣는다. 모델 선택은 보관함 전환이며 실행 모델 변경이 아니다. 추가 모델은 실행 작업대가 연결되지 않은 상태로 표시한다.
- LoRA 원본은 공유하며 연결 후보와 배율은 모델별로 저장한다. 각 모델에서 후보 한 개를 선택할 수 있다.

- 모델과 이미지 입력 파일은 별도 승인으로 **실행 중인 로컬 LLM**에서 하나씩 받는다. `~/Library/Application Support/MARU WorkBench/model-library/`에 저장하며 원격 전송 해시와 로컬 파일을 다시 읽은 SHA-256이 일치해야 게시한다. 기존 백업은 덮어쓰지 않는다. 이 Mac의 분실에도 대비하려면 외장 저장소에 복사한다.
- Qwen4 항목에서 별도 LoRA 인자·파일 감지 여부를 확인한다. 이미 병합된 가중치나 닫힌 파일까지 판별하지는 않는다. 이미지 입력용 mmproj는 LoRA가 아니다.
- 공개 Hugging Face PEFT 저장소와 리비전을 입력하면 설정과 단일 safetensors 합계 512 MiB 이하인 LoRA만 받을 수 있다. 커밋과 파일 해시를 확인한다. 가중치와 원본 설정은 유지하고 수정한 배율을 `adapter_config.scaled.json`에 저장한다. 원본과 다른 폴더에 이 파일을 `adapter_config.json`으로 복사하고 가중치를 함께 두면 별도 설정으로 쓸 수 있다. 호환성·라이선스를 먼저 확인한다. 서버 배포·모델 전환·재시작은 하지 않는다.

### 운영환경 → 필수 항목 → 구성

1. **모니터링 도구** 또는 **운영 소통 도구** 옆에서 **구성**을 연다. 이 Mac·Home-Server·Brain-Server의 선택은 각각 보관한다. 미구성 기능은 필수 점검 대상으로 남는다. 패키지를 준비한 뒤 실제 관제와 알림 수신은 **적용 범위·제품 선택**에서 직접 확인한다.
2. 추천 조합을 고른 뒤 체크박스로 바꿀 수 있다. Home의 표준형은 Grafana·Prometheus·Uptime Kuma다. Docker가 없다면 앞의 두 도구만 먼저 선택할 수 있다. 관제 대상에 필요한 수집기와 데이터베이스, 계정·접속 주소는 별도다.
3. **대상 점검**은 설치 여부, 총 메모리, 디스크 여유와 기본 TCP 포트 사용 여부를 조회한다. 원격 조회는 개인 네트워크 프로필과 기존 SSH 신뢰 설정이 필요하다. 확인 시각과 도구별 상태만 이 Mac에 기록하며 1시간이 지나면 다시 점검해야 한다.
4. **선택만 저장**은 서버에 접속하지 않는다. 같은 Mac에서 저장값을 다시 불러오거나 서버 초기화 후 연결을 복원하고 **설치 미리보기**로 빠진 도구를 확인한다. 초기화는 해당 대상의 선택을 지울 뿐 소프트웨어를 제거하지 않는다.
5. **설치 및 저장 승인** 뒤 대상과 상태를 다시 확인한다. 10분이 지나거나 상태가 달라지면 새 계획이 필요하다. 온라인 개인 프로필에서 누락된 Homebrew 도구만 설치하고 Docker 항목은 실행 중인 로컬 ARM64 엔진에 이미지만 받는다. Teams는 관리자가 직접 설치한다. 서비스·컨테이너 시작, 포트 개방, 메시지 전송은 하지 않는다. 중간에 실패하면 이미 설치한 도구는 그대로 두고 다시 점검한다.

기준은 chezmoi-dotfiles의 `docs/maru-operations-v1.json` 또는 앱 내장본이다. 설정은 `~/Library/Application Support/MARU WorkBench/operations/choices/`에 보관한다. CLI 조회 예시:

```sh
maru configure status monitor
printf '%s' '{"target":"home","ids":["grafana","prometheus"]}' | maru configure plan monitor
maru configure status notify
```
