<div align="center">

<img src="docs/icon.png" width="144" alt="MARU WorkBench · 주황색 W 위의 터미널 프롬프트">

# MARU WorkBench

**Mac의 개발 도구를 관리하고 Herdr와 OMP로 프로젝트를 시작합니다.**

`macOS 14+`　 `Apple Silicon`　 `SwiftUI`　 `11.1.3`　 `Private`

[빠른 시작](#빠른-시작) · [저장소 연결](#저장소-연결) · [CLI](#cli) · [프로젝트 진단](#프로젝트-진단) · [개발과 검증](#개발과-검증)

</div>

## 프로젝트 진단

프로젝트가 이 Mac에서 열리지 않거나 빌드되지 않으면 먼저 진단합니다.

1. **프로젝트**에서 프로젝트를 열고 **환경 점검**을 선택합니다.
2. **필수** 항목의 `미설치`, `버전 불일치`, `설정 필요`, `미확인`을 확인합니다. **선택** 항목은 필요할 때 처리합니다. 항목 옆 버튼으로 해당 관리 화면을 엽니다.
3. 조치 후 ⌘R로 다시 점검합니다.
4. **빌드 및 테스트**에서 명령과 근거 파일을 검토하고 승인합니다. 출력은 수집하지 않으므로 실패 원인은 터미널에서 같은 명령을 실행해 확인합니다.

CLI는 같은 점검 결과를 JSON으로 출력합니다. 설치된 CLI(`maru`)에 등록한 프로젝트 영역의 절대 경로를 지정하세요.

```sh
maru project-check "$HOME/Developer/personal/<프로젝트>"
# commands의 id와 token을 검토한 뒤 승인한 명령 하나를 실행
# maru project-check run "$HOME/Developer/personal/<프로젝트>" <id> --approve <token>
```

점검은 루트의 선언 파일, `Sources`와 바로 아래 폴더의 소스 종류를 설치 경로와 비교할 뿐 빌드 성공이나 서비스 연결을 보장하지 않습니다. 실행 명령은 신뢰하는 프로젝트에서만 승인하세요. [보안 안내](SECURITY.md)

## 설치와 업데이트

[비공개 정식 릴리스](https://github.com/leejongyoung/maru-workbench/releases/latest)에서 Apple Silicon용 ZIP과 SHA-256 파일을 같은 폴더에 내려받으세요. 로컬 서명 빌드이며 Apple 공증은 받지 않았습니다. 파일명은 내려받은 버전에 맞추세요.

```bash
shasum -a 256 -c MARU-WorkBench-11.1.3-arm64.zip.sha256
ditto -x -k MARU-WorkBench-11.1.3-arm64.zip .
cd MARU-WorkBench-11.1.3-arm64
# 처음 설치하는 경우
./install.command --offline
# 기존 정식판이 있다면 앱을 종료하고 위 설치 명령 대신 아래 명령 사용
# ./install.command --upgrade
```

기존 앱은 복원 가능한 백업으로 보관합니다. 프로젝트와 사용자 설정은 유지됩니다. [설치 안내](docs/install.md)

## 작업 공간

- **화면 고정**: 도구 막대나 ⌘K 검색 결과의 핀을 누르면 왼쪽에 바로가기가 생깁니다. 같은 이름의 환경 점검은 기준 환경으로 구분합니다. 핀은 프로젝트 경로를 저장하지 않습니다.
- **프로젝트 즐겨찾기**: 별을 누른 프로젝트는 사이드바에서 지정한 첫 화면으로 바로 열립니다. 프로젝트 도구에서 위쪽의 프로젝트 이름을 누르면 원래 화면으로 돌아갑니다.
- **최근 프로젝트**: 즐겨찾기와 겹치지 않는 최근 프로젝트가 사이드바에 표시됩니다. 프로젝트를 보조 클릭하면 작업, 점검, 문서 등으로 바로 이동합니다. 목록 하단에서 이름순 또는 버전 확인 우선 정렬을 선택할 수 있습니다.
- **기준 환경**: 개발·실행·운영 환경을 바꿔도 같은 도구나 점검 기록을 계속 봅니다. 해당 탭이 없는 환경에서는 환경 점검을 엽니다.
- **좁은 창**: 탭이 한 줄에 들어가지 않으면 두 줄 또는 메뉴로 바뀝니다. 프로젝트의 **문서 및 산출물**에서 검토 상태와 변경 이력을 확인하고 인수인계 자료를 준비합니다.
- **모바일**: 프로젝트와 에이전트를 확인한 뒤 작성하세요. 실행 전 권한 및 추가 전송 경고를 확인하고, 연결이 끊긴 경우 이전 요청의 처리 여부부터 확인하세요.

## 단축키

| 단축키 | 동작 |
| --- | --- |
| ⌘K | 최근 화면과 주요 작업을 표시합니다. `운영환경 백업`처럼 단어를 조합해 검색하고 ↑↓와 Return으로 엽니다. Esc로 닫습니다. |
| ⌘1 … ⌘7 | **이동** 메뉴에서 사이드바 순서대로 프로젝트부터 관리까지 엽니다. |
| ⌘R | 도구 막대에서 현재 화면을 갱신합니다. 별도 실행이 필요한 원격 작성자 조회나 검사 시작은 해당 버튼을 사용하세요. |
| ⌘N · ⌘O | 새 프로젝트 · 프로젝트 모음 |
| ⌘[ · ⌘] | 이전 화면 · 다음 화면 |
| ⌘, | 설정 |

**관리 → 앱 관리 → 성능 진단**에서 실행 중인 앱의 첫 화면, 화면 전환, 메모리와 CPU, 명령 실행과 캐시 통계를 확인하고 보고서를 저장합니다. 화면 전환 시간과 외부 명령 완료 시간은 별개입니다. 프로젝트 이름, 명령 인자, 질문과 응답은 성능 보고서에 넣지 않습니다.

반복 조회는 프로젝트 목록·서비스·설치 현황 15초, 구독·로컬 LLM 상태 30초, 런타임·SSH 키 목록 1분, 패키지·환경 기준·모델 목록 5분 동안 재사용할 수 있습니다. ⌘R은 최신 정보를 요청합니다. 캐시는 실행 승인이나 권한 검사에 사용하지 않습니다. 앱을 열면 최근 보안 보고서가 있는 경우 먼저 표시하고 백그라운드에서 다시 점검합니다.

프로젝트 이름을 누르면 해당 프로젝트의 상세 화면이 열립니다. **설정**에서 프로젝트별 첫 화면과 즐겨찾기를 바꿀 수 있습니다. 목록의 더보기와 ⌘K로도 원하는 작업을 선택할 수 있습니다. ⌘[와 ⌘]는 프로젝트 경로까지 기억합니다.

- **워크트리**에서 브랜치·잠금·로컬 변경·충돌과 추적 브랜치를 확인합니다. 기본 폴더와 연결된 작업 폴더는 한 프로젝트로 묶습니다. 8단계 작업의 실행과 단계 승인, 병합은 각각 직접 확인합니다.
- **프로젝트 개요**는 필수 환경, 남은 작업, 빌드·테스트 명령을 한눈에 보여 줍니다. 제안한 화면을 열어도 명령은 실행되지 않습니다. ⌘K로 프로젝트 도구를 오갈 때 선택한 폴더를 유지하며 ⌘O로 목록에 돌아가면 선택이 해제됩니다.
- **작업 및 TODO**는 Markdown 체크박스, 소스 주석과 작업 기록을 모읍니다. `specs/*/tasks.md`는 **Spec Kit** 출처로 필터링합니다. 하위 Git 저장소와 앱 번들은 제외합니다. 직접 등록한 작업은 이 Mac에 저장합니다. 개인 GitHub 프로젝트의 이슈·PR 조회는 별도 승인 후 실행합니다.
- **환경 점검**은 프로젝트 선언을 이 Mac의 도구와 비교합니다. Java 프로젝트에서만 Java 점검이 열립니다. **빌드 및 테스트**는 명령을 확인하고 승인한 경우에만 프로젝트 코드를 실행합니다.
- **파일 무결성**은 파일 해시 및 재귀 폴더 목록을 비교합니다. **문서 및 산출물**에서는 프로젝트별 기준·초안·변경 비교·검토·제출 묶음을 관리합니다. [절차와 한계](docs/ax.md)

브랜치, 워크트리 폴더 이름, 짧은 커밋 ID로 프로젝트를 검색하세요. Git에서 워크트리를 추가하거나 이동한 뒤에는 ⌘R로 갱신하세요. 조회 중에는 Git 브랜치를 바꾸거나 폴더를 이동·삭제하지 않습니다. CLI에서는 `maru studio inventory`의 프로젝트별 `worktrees`에 같은 정보가 표시됩니다.

프로젝트 모음에서 **개발 시작…**을 선택하면 브랜치, 런타임 선언과 기본 서비스 포트를 확인합니다. **개발 시작**을 승인하면 Ghostty에서 Herdr를 열고 작업 공간을 찾습니다. OMP를 추가하면 별도 창을 엽니다. 확인하지 않은 저장소의 실행을 승인하지 마세요.

관리 → 설치 및 복원에서는 완료한 패키지 수를 표시합니다. 재시도 항목 선택은 현재 프로필에서 다시 설치할 수 있는 항목만 고릅니다. 제거 전 설치 기록을 다시 대조합니다.

## 한눈에 보기

앱을 열면 필수 저장소를 확인합니다. 누락된 저장소가 있으면 초기 설정 마법사가 열립니다. 나중에 설정해도 로컬 프로젝트에서 계속 작업할 수 있습니다.

| 작업 | 이동 경로 |
| --- | --- |
| 프로젝트 위치 변경 | 설정(⌘,) → 기본 프로젝트 폴더 → 변경 |
| 새 프로젝트 | ⌘N → 이름과 영역, 템플릿 선택 |
| 개발 도구 및 런타임 | 개발/운영도구 → 개발환경 → 패키지 또는 런타임 |
| 로컬 AI와 작업 실행 | 에이전트 → 모델 관리 또는 에이전트 실행, 프로젝트 → 워크트리 |
| 인증 및 연결 | 프로젝트 → Git 계정, 연결 → SSH 설정 또는 업무 계정 |
| 보호 설정과 검사 | 보안 → 보안, 공급망, 보고서 또는 시스템 |
| 일괄 설치 | 관리 → 설치 및 복원 |

기본 폴더는 `~/Developer`입니다. 변경 후에도 그 아래의 `personal`, `si`, `public` 영역은 유지합니다. 기존 저장소는 이동하지 않습니다. 폴더 선택은 이 Mac의 `~/.config/maru/projects.json`에 저장됩니다. 연결한 관리 저장소 위치는 별도로 유지됩니다.

```sh
maru studio root
# 기존 폴더를 지정하거나 기본값을 복원할 때 실행
# maru studio root set "$HOME/Projects"
# maru studio root reset
```

보안 메뉴의 숫자는 확인할 항목 수입니다. 보고서에서 Finder로 원문을 열 수 있습니다. 연결된 agent-workbench의 작업 불러오기는 해당 저장소의 스크립트를 실행합니다.

[10.0 사용 가이드](docs/ax.md) · [최초 기기 연동 설계](docs/fleet-5.md) · [이전 버전 4.0](https://github.com/leejongyoung/maru-workbench/releases/tag/v4.0.0)

[개발 환경 운영 가이드](docs/studio.md) · [단계별 진행 기록](PROGRESS.md)

**개발/운영도구**는 설치·점검 대상, **연결 → 네트워크**는 진단 범위와 외부 연결 허용 정책을 선택합니다. 두 선택은 독립적입니다.

- **LLM 환경 → 이 Mac**: 메모리, CPU, macOS, 추론 앱과 명령어, 루프백 서버, 모델 보관함을 표시합니다.
- **LLM 환경 → 원격 LLM**: 에이전트 모델 관리에서 OMP에 추가한 Tailscale 서버와 MARU SSH 터널(`127.0.0.1:18765`)을 표시합니다. **상태 확인**은 선택한 서버의 모델 목록만 요청합니다. **Brain 점검**은 별개로 설정한 Brain 전용 SSH 진단입니다.
- **에이전트 → 모델 관리**: 서버 연결, 인증, 모델 테스트, OMP 등록·해제를 담당합니다. 클라우드 모델은 등록 서버와 구분합니다.
- **에이전트 → 실행**: 설치된 Antigravity CLI, GitHub Copilot CLI, Muse Code는 직접 승인에서 시작합니다. 각 CLI의 기존 신뢰 설정을 확인하세요. NVIDIA NIM은 OMP에 연결한 `nvidia` 모델을 선택합니다. 잔여량을 확인할 수 없는 제공자는 자동 전환에서 제외됩니다.

| 화면 | 확인할 수 있는 것 |
| --- | --- |
| 개요 | 마지막 점검 시각, 보호 설정 요약, 기본 인터페이스, 명령어 수 |
| 환경 기준 점검 | 개발·실행·운영·Brain의 필수·조건부 필수·선택, 기능별 제품 선택과 직접 확인, JSON 저장 및 직전 결과 비교 |
| 실행환경 · 운영환경 | 서비스·패키지·런타임과 이 Mac의 데이터베이스·컨테이너 관리. 실행환경 → eGovFrame JAR에서 Maven 캐시의 파일명과 설치 상태 검색 |
| LLM 환경 → 원격 LLM → Brain 점검 | 추론 엔진 → Splash 구성에서 API 응답 확인. LLM 모델 → 구성에서 모델별 GGUF·이미지 입력·최적화 작업대와 LoRA 관리. MARU Trend는 선택 서비스 |
| 운영환경 구성 | 모니터링·운영 소통 추천 조합과 장비별 선택, 자원·충돌 점검, 승인한 패키지 설치와 Docker 이미지 준비 |
| 보안 설정 | 수신 방화벽, SIP, Gatekeeper, FileVault, XProtect 설치 기록 |
| 백신 검사 | ClamAV 서명 갱신, 다운로드 폴더 수동·정기 검사, 최근 보고서 30건 |
| 업무 계정 | macOS 인터넷 계정별 서비스 활성 상태와 로컬 건수, 시스템 설정 이동 |
| 네트워크 | VPN·DNS·LuLu 관측 상태, TCP 소켓 수 변화, GitHub 인증 진단 |
| 설치 및 복원 | 환경별 변경 계획, 선택 설치와 제거, 설정 백업과 복원, 서버 도구와 초기 설정 |
| 앱 관리 | 현재 빌드, 소스 업데이트, 이전 설치본 복원, 진단 및 로그 |
| 개발 도구 | 설치 주체, 개별 설치·업데이트·제거, 실행 경로, 저장소별 준비 상태 |
| 프로젝트 모음 | 영역·즐겨찾기·버전 필터, 워크트리·브랜치·기술 검색, 프로젝트별 도구 이동 |
| 개발 환경 | 프로젝트 생성, eGovFrame·Spring 선언과 런타임 확인, 데이터베이스·컨테이너 제어 |
| 터미널 | Ghostty에서 프로젝트 열기, Herdr·OMP 실행, CodeGraph 설치·에이전트 자동 연결·프로젝트 인덱스 관리 |
| [토큰 최적화](docs/studio.md) | 도구 관리, 에이전트 연동, 인덱스 관리, 절감 통계. [Home·Brain 재설정](docs/server-recovery.md)은 관리 → 설치 및 복원으로 이동 |
| 벤치마크 | 내 문제, 풀이 비교, 코드 생성·격리 테스트·자체 수정과 승인 후 위임, 측정 이력과 보고서 |
| SSH 설정 | OpenSSH 설정과 키·에이전트 상태 확인 |
| 에이전트 실행 | 프로젝트와 터미널을 선택해 Herdr·OMP·Claude Code·Codex·Hermes 실행, AI 비서 요청 미리보기와 전달 |
| [구독 및 사용량 · 협업 및 자동 전환](docs/studio.md) | 구독 한도, 역할별 모델, 예비 잔여율, 로컬 모델과 관리형 OMP 작업 인계 |
| Git 계정 | GitHub·GitLab 인증 및 Git 작성자 관리 |
| 원격 저장소 | 소스·브랜치·커밋·이슈 탐색과 프로젝트 복제 |
| 필수 저장소 | 기존 폴더 연결, 누락 경로 복구, 브랜치와 변경 항목, 동기화 |
| 점검 보고서 | 1·7·30일 및 날짜별 공급망·백신 요약과 시스템 기록, 경고 표시, Markdown 서식과 원문 |

> **점검 범위**　조회 불가는 비활성 상태와 구분합니다. ClamAV는 다운로드 폴더만 검사합니다. 정기 검사에서 자동 격리를 직접 켠 경우를 제외하면 파일을 옮기지 않습니다. 실시간 감시나 자동 삭제는 하지 않습니다.

보안 도구 목록은 XProtect의 실행 시 검사와 백그라운드 검사 설정, 설치 버전, MARU 전용 데이터베이스를 사용한 clamscan과 freshclam의 실행 결과 및 서명 버전을 보여 줍니다. 자동 보고서는 로컬 정보만 읽습니다. Apple 배포 버전은 아래 명령으로 관리자 인증을 거쳐 조회한 시점의 값입니다. 배포 버전 조회는 선택 사항입니다.

```bash
(
  set -e
  umask 077
  dir="$HOME/Library/Application Support/MARU WorkBench"
  mkdir -p "$dir"
  tmp=$(mktemp "$dir/xprotect.XXXXXXXX")
  trap 'rm -f "$tmp"' EXIT
  sudo /usr/bin/xprotect check --json > "$tmp"
  mv "$tmp" "$dir/xprotect-check.json"
  maru report
)
```


## 세 저장소의 역할

```mermaid
flowchart TD
    UI["MARU WorkBench · SwiftUI"] --> CLI["maru · 로컬 CLI"]
    CLI --> Mac["macOS 상태 및 로컬 보고서"]
    CLI --> Git["Git 상태 조회 및 복제"]
    Git --> D["chezmoi-dotfiles · 시스템 환경"]
    Git --> A["agent-workbench · 작업 공간"]
```

| 변경하려는 내용 | 관리 원본 |
| --- | --- |
| 앱 화면, CLI, 연결 검증, 보고서 표시 | 이 저장소 |
| 공통 패키지, 셸, SSH, AI 도구 설정 | [chezmoi-dotfiles](https://github.com/leejongyoung/chezmoi-dotfiles) |
| 개별 작업, 워크트리, 작업 템플릿과 실행 절차 | [agent-workbench](https://github.com/leejongyoung/agent-workbench) |

MARU는 세 저장소를 연결하고 로컬 상태를 조회합니다. 복제 후 설치 스크립트나 `chezmoi apply`를 실행하지 않습니다. 저장소를 동기화해도 설치된 앱은 자동으로 교체되지 않습니다.

## 개발/운영도구 → 개발환경 → 컨테이너

| 화면 | 주요 기능 |
|---|---|
| Docker | 이름·이미지·포트·상태 검색, 시작, 중지, 재시작, 일시 정지, 재개, 삭제 |
| 프로젝트 파일 | Dockerfile 이미지 빌드, Compose 구성 검증, 이미지 받기, 서비스 빌드, 시작·적용, 중지와 재시작 |
| Kubernetes | 네임스페이스별 Deployment·Pod 조회, 복제본 조절, 롤링 재시작, Deployment·Service 서버 검증 및 적용 |

**프로젝트 선택 → 파일 편집 또는 생성**에서 루트의 `Dockerfile`, `compose.yaml`, `docker-compose.yaml`, `deployment.yaml`, `k8s.yaml`, `kubernetes.yaml`을 편집합니다. YAML 파일은 `.yml`도 지원합니다. 템플릿은 편집 내용을 교체하므로 기존 설정을 일부만 바꿀 때는 본문을 직접 편집하세요. **검사 및 변경 비교**로 차이를 확인하고 저장합니다. 저장은 실행과 분리되어 있습니다. 기존 파일은 `~/Library/Application Support/MARU WorkBench/backups/containers-…`에 백업합니다. 비밀 값이 포함된 파일은 백업에도 남습니다.

- Docker는 OrbStack과 Docker Desktop의 로컬 소켓을 사용합니다. 삭제하려면 먼저 중지하세요. 쓰기 계층과 컨테이너 로그가 제거됩니다. 강제 삭제와 볼륨 삭제는 요청하지 않습니다. Kubernetes가 관리하는 컨테이너는 Docker에서 조작하지 않습니다.
- Compose 서비스 이름을 비워 두면 전체 대상입니다. **옵션 반영** 후 구성 검증을 실행하세요. 자동 .env 로딩은 끕니다. 필요하면 먼저 이미지를 받거나 빌드한 뒤 **시작·적용**으로 변경을 반영합니다. 재시작은 기존 설정을 유지합니다. 호스트 경로, 권한, 포트, .dockerignore와 빌드 명령을 검토하세요. 레지스트리 로그인 설정은 전달하지 않습니다.
- Dockerfile 편집기의 기본 검사는 FROM 유무를 확인합니다. YAML은 시스템 Ruby의 Psych로 구문과 최상위 키를 검사합니다. 실제 빌드, Compose 검증 및 Kubernetes 서버 검증은 각 도구를 사용합니다.
- Kubernetes는 기본 kubeconfig의 현재 컨텍스트가 orbstack 또는 docker-desktop이고 서버가 HTTPS 루프백 주소일 때 사용합니다. 프록시와 외부 인증 실행을 제외합니다. 기본 네임스페이스는 default이며 kube- 접두사는 읽기 전용입니다. 적용 전 서버 모의 실행을 수행합니다. 복제본을 0으로 줄이면 서비스가 중단됩니다.

```sh
maru studio containers status
maru studio containers status --section files --folder "$PWD" --service web
maru studio containers status --section kube --namespace default
```

## 세션 권한

**에이전트 → 세션 권한**에서 이 Mac의 기본값과 프로젝트별 예외를 저장합니다. 새 설치는 직접 승인으로 시작합니다. 전체 허용은 모바일에서도 명령 실행과 파일 삭제에 다시 묻지 않습니다. 신뢰하는 프로젝트에만 사용하세요. 개발 권한은 편집 중심의 자동 승인, 읽기 전용은 조회·검색, 직접 승인은 실행기별 확인 절차를 사용합니다. macOS 권한·로그인·조직 정책은 바꾸지 않습니다.

설정은 MARU에서 새로 시작하거나 다시 여는 관리형 OMP와 일반 OMP·Claude·Codex에 적용됩니다. 권한을 낮출 때는 기존 터미널도 직접 종료하세요. 이전 버전의 채팅 세션은 기존 제한을 유지합니다.

관리형 OMP에 커밋을 요청하면 이번 세션에서 에이전트가 쓴 줄만 골라 저장소·브랜치·내용을 보여 주고 승인을 받습니다. 직접 편집한 내용과 기존 스테이징은 유지됩니다. 읽기 전용이거나 승인 화면이 없는 세션은 작업 전에 이유와 직접 커밋하는 방법을 안내합니다. 커밋 후에는 새 커밋을, 푸시 후에는 원격 일치 여부를 확인해 표시합니다. [선택 커밋의 제한](SECURITY.md#세션-권한)
**에이전트 → 세션 권한 → 자동 완성**에서 다음 요청 추천을 켜거나 끕니다. 직접 선택한 값이 없으면 꺼져 있습니다. 켜면 새 관리형 OMP와 Herdr OMP에서 답변마다 전체 대화를 현재 모델에 한 번 더 보내므로 사용량이 추가될 수 있습니다. 이미 열린 세션에는 이전 설정이 유지됩니다. 후보는 최대 4개이며 선택만으로 전송되지 않습니다. 일반 OMP 터미널은 OMP 자체 설정을 따릅니다.

## Herdr 공간과 모바일 채팅

**에이전트 → 실행**에서 프로젝트와 기본 터미널을 고르고 **관리형 Herdr 실행**을 누릅니다. `maru-spaces` 세션에서 해당 공간을 선택하고 없을 때만 만듭니다. 에이전트는 자동으로 시작하지 않습니다. **Spaces · Agents**는 같은 프로젝트의 Herdr 공간으로 이동합니다. Agents 목록에는 이 공간에서 감지한 상태가 표시되며, 다른 세션은 프로젝트 전체 집계에만 포함합니다. 직접 실행한 에이전트에는 채팅 권한이 생기지 않습니다.

**에이전트 → Herdr 공간**에서 로컬 프로젝트를 선택하거나 프로젝트 행의 작업 메뉴에서 바로 엽니다. **미연결 동기화**를 승인하면 누락된 저장소마다 터미널이 하나씩 열립니다. 기존 공간은 닫지 않습니다.

- **모바일 연결**을 켜고, Mac과 같은 계정으로 Tailscale에 연결한 휴대폰에서 QR을 엽니다. Tailscale Serve와 HTTPS 인증서가 필요합니다. 별도 앱 로그인은 없습니다. iPhone은 Safari 공유 메뉴의 **홈 화면에 추가**, Android는 Chrome의 **앱 설치**를 사용합니다. Mac이 깨어 있고 앱과 공유가 실행 중이어야 합니다. **공유 중지**는 웹 연결만 닫으며 이미 보낸 작업을 취소하지 않습니다.
- 개인 프로젝트에서 채팅용 OMP·Claude·Codex를 시작합니다. 일반 터미널이나 기존 세션을 원격 조작하지 않습니다. OMP는 완료 이벤트에서 답변 본문만 받고, 다른 도구는 새 터미널 출력으로 응답을 구성하므로 긴 응답은 일부만 보일 수 있습니다. 권한 요청·로그인·응답 지연은 Mac에서 직접 확인한 뒤 다음 요청을 보내세요. 앱의 대화 목록은 새로고침하면 사라지며, Herdr 및 각 AI 도구의 자체 기록 정책은 별개입니다.
- Mac과 모바일 채팅은 직전 대화와 작성 중인 문장으로 다음 요청을 최대 4개 제안합니다. Mac의 기기 내 언어 모델과 문맥별 추천 문구를 사용합니다. 추천을 탭하거나 Tab 키로 넣고 수정한 뒤 직접 전송합니다. 자동 완성을 꺼도 `@` 파일 경로와 `/` 작업 문구는 사용할 수 있습니다.
- **작업 기억**은 개인 프로젝트별로 직접 켭니다. 최근 에이전트 12개에 대해 각각 완료 미확인 요청 또는 다음 추천 한 건을 Mac에 저장합니다. 전송한 추천은 비슷한 상황에서 우선 제안하며 모델은 재학습하지 않습니다. 중단 후 같은 프로젝트를 열고 입력창에 복원하세요. 자동 재전송하지 않습니다. 답변 원문은 작업 기억에 저장하지 않으며, 일부 민감한 형식은 제외하지만 개인정보를 완전히 걸러내지는 못합니다. 끄면 해당 프로젝트의 기록과 추천 이력이 삭제됩니다.

## 터미널과 연결 정책

**개발환경 → 패키지 관리**와 **에이전트 → 에이전트 실행**은 마지막에 선택한 실행 터미널을 공유합니다. **공통 테마 적용**은 `~/.config/ghostty/themes/Maru`의 색상과 Menlo 14pt를 저장합니다. CLI에서는 `maru open herdr terminal` 또는 `maru open omp ghostty`로 엽니다.

**연결 → 네트워크**에서 Netiquette로 현재 연결을 확인하고 LuLu의 규칙 창에서 앱별 허용과 차단을 관리합니다. 연결이 짧거나 차단되면 목록에 표시되지 않을 수 있습니다.

- **정책 파일 편집**은 `~/Library/Application Support/MARU WorkBench/network/lulu-policy.json`을 엽니다. `newConnections`는 `allow`, `ask`, `block` 중 하나이며 `createRules`는 새 규칙을 자동 저장할지 정합니다.
- MARU로 돌아오면 정책 파일과 LuLu가 저장한 설정을 다시 비교합니다. 설정이 다르면 **기본 정책 적용하기**를 눌러 LuLu 설정의 모드에서 직접 선택합니다. 방화벽 꺼짐, 차단 모드, 판독 실패는 따로 표시합니다. LuLu의 시스템 파일과 규칙 목록은 직접 수정하지 않습니다.
- 초기값은 `allow`와 `false`입니다. 기존 차단 규칙은 계속 적용되지만 새 앱도 경고 없이 외부에 연결할 수 있습니다. 다시 경고를 받으려면 `ask`를 저장하고 LuLu의 패시브 모드를 끄세요.

## 설치 및 운영

[새 Mac 설치 안내](docs/install.md) · [설치 및 제거 범위](docs/lifecycle.md)

`make package`로 `Resources/Policies`의 고정 규격을 포함한 Apple Silicon용 ZIP과 SHA-256 확인 파일을 build/에 만듭니다. 압축 파일에 사용자 설정, 토큰, 보고서와 Git 저장소를 포함하지 않습니다.

- 개발환경, 실행환경, 운영환경 중 하나를 고르고 설치할 항목을 선택합니다. gh, chezmoi, git은 Homebrew 설치와 개별 업데이트를 지원하며 제거와 일괄 복구 대상에서 제외합니다.
- 실패 시 같은 작업에서 설치를 완료한 선택 도구만 역순으로 제거합니다. 실패한 항목의 일부 파일이나 공유 의존성은 남을 수 있습니다. 사용자가 직접 제거한 패키지는 자동 재설치하지 않습니다.
- GitHub 원격 확인은 세 저장소에서 main을 가져옵니다. 선택한 저장소만 fast-forward 하며 강제 갱신, 자동 push, 전체 chezmoi apply는 하지 않습니다.
- Ghostty 설정과 Maru 테마, Starship과 Herdr의 설정 파일만 로컬 백업합니다. 복원 직전 현재 상태도 백업합니다. SSH 키와 Git 자격 증명, 작업 데이터, 전체 홈 디렉터리는 대상에 포함하지 않습니다.

```sh
maru ops plan personal
maru ops fetch si
maru ops backup
# maru ops preview <백업-ID>
# maru ops restore <백업-ID> <미리보기-token>
# maru ops apply personal <계획-token> install mise omp
# maru ops apply personal <계획-token> remove omp
# maru ops undo <설치-ID>
# maru ops sync agent-workbench <로컬-해시> <원격-해시>
# maru ops deploy <동기화된-MARU-해시>
```

## 첫 작업 시작하기

1. **저장소**에서 두 저장소의 실제 경로와 origin을 확인합니다. 신뢰하는 로컬 복제본만 연결합니다.
2. **개발 도구**에서 Herdr, mise, OMP, uv 순서로 준비합니다. 이미 있는 설치는 외부 관리로 표시합니다. Homebrew 자체는 사전에 설치해야 합니다.
3. **에이전트 → 에이전트 실행**에서 연결된 agent-workbench 프로젝트를 선택하고 Herdr를 엽니다.
4. **프로젝트 → agent-workbench → 작업 및 TODO**에서 작업을 불러오면 `scripts/task list --json --all`을 실행합니다. **Herdr에서 시작**은 브랜치와 워크트리를 만듭니다. OMP를 선택하면 uv가 필요한 Python을 내려받을 수 있습니다. 모델 제공자 인증은 별도입니다.

## 빠른 시작

Apple Silicon Mac과 Xcode Command Line Tools가 필요합니다. GitHub 복제에는 이 비공개 저장소를 읽을 수 있는 GitHub CLI 계정을 사용하세요.

```bash
gh auth status
gh repo clone leejongyoung/maru-workbench
cd maru-workbench
make build
bash Tests/Mac/test-repos.sh
make test-cli
open "MARU WorkBench.app"
```

`make build`와 `make test`는 `chezmoi-dotfiles` 미연결 시 저장소에 포함된 규격을 사용합니다. 개발 중 연결한 규격을 우선하며 저장한 연결이 고장 났으면 중단합니다. `make package`는 연결과 무관하게 고정 규격으로 배포합니다.

빌드는 저장소 안에 앱을 만듭니다. [개인 코드 서명](docs/development.md#서명)을 설정한 Mac에서는 빌드와 패키지 생성에 같은 키체인 인증서를 사용하며, 미설정 시 임시 서명합니다. 기존 설치본을 교체하려면 실행 중인 앱을 종료하고 검증한 빌드를 사용자 응용 프로그램 폴더로 옮기세요. Apple 공증과 조직 배포 서명은 별도 절차입니다.

## 저장소 연결

1. **프로젝트 → Git 계정**에서 GitHub 또는 GitLab을 선택하고 CLI로 브라우저 인증을 마친 뒤 **계정 및 접근 확인**을 누릅니다. 신뢰하는 자체 GitLab은 HTTPS 호스트 이름으로 등록합니다. CLI는 키체인 저장을 사용하세요. 서버 버전에 따라 OAuth 앱 등록이 필요합니다.
2. **원격 저장소**에서 목록을 열고 브랜치·태그, 소스 트리, README, 커밋과 변경, 이슈·PR 또는 MR을 살펴봅니다. 필터는 불러온 목록에 적용됩니다. 큰 파일이나 바이너리의 미리보기는 제한됩니다.
3. **복제**에서 HTTPS 또는 SSH, 프로젝트 영역, 저장 위치, 브랜치와 복제 범위를 확인하세요. 서브모듈은 선택 사항이며 다른 호스트나 위험한 경로는 거부합니다. Git LFS 원본은 별도로 받으세요. 복제 후 Finder, 프로젝트 또는 설치된 Sourcetree에서 열 수 있습니다.
4. **연결 → SSH 설정**에서 암호를 설정한 키를 생성하고 공개키만 등록합니다. 호스트 지문을 먼저 대조하세요. 회수할 때는 다른 키로 인증한 뒤 원격 등록을 해제합니다. 해당 키를 쓰는 다른 기기에도 영향이 있습니다.

**관리 → 필수 저장소**는 `maru-workbench`, `chezmoi-dotfiles`, `agent-workbench` 전용입니다. 저장한 경로를 먼저 확인합니다. 이동한 폴더를 다시 연결하거나 누락된 경로에만 복제하세요. 기존 파일이나 다른 origin을 덮어쓰지 않습니다. 원격 동기화는 변경 내용을 확인한 뒤 승인해야 합니다. 초기 설정은 **관리 → 설치 및 복원 → 초기 설정 마법사**에서 다시 열 수 있습니다.

## CLI

앱 안의 실행 파일을 직접 사용하면 GUI와 같은 로직이 실행됩니다.

```bash
MARU="./MARU WorkBench.app/Contents/Resources/maru"
"$MARU" tools
"$MARU" packages list
"$MARU" tasks
"$MARU" tasks --all
# 아래 명령은 실행 시 환경을 변경하거나 앱을 엽니다.
# "$MARU" packages install herdr
# "$MARU" packages update herdr
# "$MARU" packages remove herdr
# "$MARU" open herdr
# "$MARU" open omp
# "$MARU" start py-sample --omp
"$MARU" status
"$MARU" report
"$MARU" repos
"$MARU" repos show chezmoi-dotfiles
"$MARU" repos connect agents-workbench "$HOME/Developer/personal/agent-workbench"
```

`status`는 새 보고서를 저장하고 원문을 출력합니다. `report`는 새 파일의 경로를 출력합니다. `repos reset <역할>`은 지정 경로만 해제하며 기본 위치의 저장소는 다시 감지될 수 있습니다.

## 업무 및 복구

**연결 → 업무 계정**은 이 Mac의 인터넷 계정과 서비스 활성 여부, 확인할 수 있는 로컬 데이터 건수를 표시합니다. `maru office accounts`로도 조회합니다. 읽기 권한이나 계정 연결 근거가 부족하면 0건으로 간주하지 않습니다. 시스템 설정에서 계정을 변경한 뒤 ⌘R로 갱신하세요. 메일·메모 본문을 읽거나 계정을 변경하지 않습니다.

인터넷 계정 저장소를 읽지 못하면 접근 가능한 Mail 계정만 따로 표시하며, 이전 계정이 포함될 수 있습니다. 앱과 터미널의 접근 권한은 다를 수 있습니다. 오류 안내에 따라 앱의 접근 권한을 검토한 후 앱을 다시 열어 확인하세요.

다음 업무 복구 기능은 CLI에서 사용합니다.

| 역할 | 서비스 | 직접 확인할 사항 |
| --- | --- | --- |
| 주 업무 | Microsoft 365 Outlook | 받은 편지함, 연락처, 일정과 시간대 |
| 대체 업무 | Proton Mail, Calendar, Pass, Drive | 주 계정 없이 접근 가능 여부, 별도 복구 수단, 일정과 시험 파일 |
| 재해복구 | Gmail, Google Contacts, Calendar, Drive | 독립 로그인, 가상 자료 복원, 원 업무 복귀와 정리 |

네트워크 화면의 프로필을 사용합니다. 개발환경에서만 웹 또는 설치된 앱을 직접 열 수 있습니다. 실행환경과 운영환경에서는 MARU 내 서비스 실행을 제한합니다. 해당 조직이 허용한 계정과 자료만 사용하세요. 프로필은 시스템 전체에 적용되는 통제가 아닙니다.

### 복구 연습

1. `maru office samples`로 새 로컬 폴더에 VCF, ICS, TXT를 만듭니다. 실제 계정 내용을 읽지 않습니다.
2. 승인된 시험 환경에서만 가상 연락처와 일정을 가져옵니다. 이름과 시간대, 문서 식별자를 비교합니다. 연습 파일은 자동으로 업로드되지 않습니다.
3. 직접 확인한 항목만 **확인 완료**로 기록하고 실패한 항목은 **조치 필요**로 남깁니다. 원래 업무 환경으로 복귀한 뒤 시험 자료를 정리합니다.
4. 결과와 날짜는 `~/Library/Application Support/MARU WorkBench/office/<프로필>/`에 보관합니다. 주간 통합 보고서에는 서비스별 확인 개수만 포함됩니다. 기본 90일이 지나면 재점검으로 표시됩니다. 실제 업무 데이터 백업 여부는 별도로 검증해야 합니다.

```sh
maru office status
maru office summary
maru office select outlook
maru office samples
# 확인한 후에만 실행
# maru office check google drive pass
# maru office check google drive fail
# maru office check google drive reset
# maru office open people web
```

## 네트워크 진단

**네트워크**에서 프로필을 고르고 ⌘R로 점검합니다. 이전 같은 프로필의 결과와 비교합니다. 비교 목록 크기는 연결한 chezmoi-dotfiles의 `docs/maru-network-v1.json`에서 관리합니다. 이 파일을 읽지 못하면 2건만 비교하고 개별 앱 조회와 GitHub 외부 진단을 차단합니다.

| 프로필 | 최근 점검 | GitHub 진단 버튼 | 현재 앱별 연결 수 |
| --- | ---: | --- | --- |
| 개발환경 | 30건 | 사용 | 상위 15개 |
| 실행환경 | 10건 | 차단 | 차단 |
| 운영환경 | 2건 | 차단 | 차단 |

개발환경은 Git·SSH 도구와 체크아웃 설정, 실행환경은 시스템 프록시 사용 유형, 운영환경은 방화벽과 기본 경로·DNS 변경을 확인합니다. 기존 개인·SI 프로젝트·공공기관 프로필의 선택과 기록은 각각 그대로 이어집니다. 프로젝트의 업무 분류는 바뀌지 않습니다.

이 표는 네트워크 진단 범위를 설명합니다. 업무 및 복구는 같은 프로필의 별도 정책을 사용합니다. GitHub 및 Git 화면, 백신 서명 갱신, 다른 앱의 통신과 OS 보안 설정에는 영향을 주지 않습니다. 기관 인증이나 망 분리 기능을 제공하지 않습니다.

```sh
maru report
maru network status
maru network profile personal
maru network processes
maru network github
```

- Tailscale, Proton VPN, AdGuard, LuLu의 앱 설치 경로, 프로세스, 시스템 확장과 VPN 상태를 구분합니다. 미발견 또는 조회 불가만으로 연결 장애를 판단할 수 없습니다. 동시 사용 안내는 점검할 후보입니다.
- GitHub 진단은 직접 요청하면 gh와 SSH로 GitHub 인증을 확인합니다. SSH 호스트 키를 자동 등록하지 않습니다.
- TCP는 점검 순간 열려 있는 소켓의 관측 수입니다. 실제 차단 규칙은 LuLu에서 확인합니다. 앱 이름, 개별 IP, DNS 서버 주소, Tailscale 피어 목록을 비교 기록에 저장하지 않습니다.
- 백신 예약이 켜져 있으면 검사 시도 후 통합 Markdown 보고서를 생성합니다. 최근 백신 결과의 요약만 담습니다. 비교 기록은 `~/Library/Application Support/MARU WorkBench/network/`, 원본은 `~/Library/Logs/dotfiles-security/`에 보관합니다. 비교 목록에서 사라져도 원본은 유지됩니다.

## 백신 검사

**개발/운영도구 → 개발환경 → 패키지**에서 ClamAV를 설치하고 **보안 → 보안**에서 서명을 갱신합니다. 다운로드 폴더 접근이 필요합니다. 매일 또는 매주 선택한 요일에 Mac의 현지 시각으로 실행합니다. 로그인한 사용자 세션에서만 실행되며 기본값은 월요일 오전 9시입니다. 앱을 옮기거나 ClamAV를 제거하기 전에 예약을 해제하세요.

치료는 정기 검사에서 탐지 파일을 재확인한 뒤 격리해 보관하는 방식입니다. 자동 삭제나 파일 내부 수리는 하지 않습니다. 검사 한도 초과나 오류는 원본을 유지합니다. 오탐이 확인된 경우에만 복원하세요. 자동 격리와 macOS 결과 알림은 각각 선택 사항이며 알림 허용이 필요합니다. 보안 도구에서 파일 SHA-256을 계산하거나 선택 도구의 설치 여부를 확인할 수 있습니다.

```sh
maru av status
maru av update
maru av scan
maru av enable
# 매일 21:30, 격리 끔, 알림 켬 (요일: -1 매일, 0 일요일 ~ 6 토요일)
# maru av enable -1 21 30 0 1
maru av disable
```

서명과 로컬 검사 보고서는 `~/Library/Application Support/MARU WorkBench/antivirus/` 아래에 저장합니다. 서버 요청 제한 중에는 표시된 시각까지 기다립니다. 정기 검사에서 갱신이 실패하면 기존 서명을 사용하고 실패를 함께 기록합니다. 검사한 파일이 없거나 읽기 오류, 검사 한도 초과가 발생한 경우 상세 보고서를 확인합니다. 설치본을 다시 서명하면 macOS가 접근 권한을 다시 요청할 수 있습니다.

## 로컬 데이터와 보안

- 연결 경로는 `~/Library/Application Support/MARU WorkBench/`에 저장합니다.
- 점검 결과는 `~/Library/Logs/dotfiles-security/`에 사용자 전용 파일로 기록합니다. 자동 삭제나 외부 전송은 없습니다.
- 보고서는 네트워크 구성 등의 단서를 포함합니다. 공유 전 민감한 값을 검토하세요.
- 저장소는 비공개로 유지합니다. 인증 토큰, SSH 키, 서명 키, 고객 자료, 로컬 보고서는 커밋하지 않습니다.

## 개발과 검증

Xcode에서 `Package.swift`를 열거나 `swift test`로 Swift 앱과 단위 검사를 빌드합니다. CLI·도우미가 포함된 실행 앱은 `make build`로 만듭니다. [Issue 기반 개발 절차](docs/development.md#issue-반복-작업)는 `make issues`로 시작합니다.

| 위치 | 역할 |
| --- | --- |
| `Sources/App/` | SwiftUI 화면과 메뉴 막대 |
| `Sources/CLI/` | `maru` CLI, Python 모듈, 모바일 웹, macOS 점검 스크립트 |
| `Sources/Helpers/` | 앱과 함께 배포하는 도우미 실행 파일 |
| `Resources/` | `Info.plist`와 앱 아이콘 |
| `Tests/CLI/` · `Tests/Mac/` | Python·Node 단위 테스트와 앱·설치·업그레이드 검증 |
| `scripts/` | 패키징, 설치, 아이콘과 저장소 검사 도구 |
| `build.sh` | ARM64 앱 번들 생성 및 서명 확인 |

파일을 추가할 위치는 [배치 규칙](docs/architecture.md#배치-규칙)을 확인하세요.

변경 후 깨끗한 체크아웃에서 빌드와 테스트를 실행하고 앱에서 연결 대기, 변경 목록, 조회 실패를 확인합니다. 아이콘을 바꿀 때는 저장소 루트에서 `swift scripts/icon.swift && python3 scripts/pack.py`로 모든 크기와 README 미리보기를 다시 생성합니다.

## 개발 현황

- [ ] 두 저장소의 기존 경로와 설정 우선순위 정리
- [x] 적용 대상별 변경 미리보기와 실패 시 복구 절차
- [x] 개별 패키지 변경과 로컬 이력 기록
- [x] agent-workbench의 작업 목록과 워크트리 연결

## 커밋 전 확인

**프로젝트 → Git 계정**에서 CLI 계정과 커밋 작성자를, **관리 → 필수 저장소**에서 브랜치·충돌과 저장소별 보호 설정을 확인하세요. `"$MARU" github`로도 필수 저장소의 정보를 조회합니다. SSH 키로 인증되는 계정은 별개일 수 있습니다.

**저장소별 기본값 적용**은 기존 로컬 값을 보존하고 비어 있는 항목만 채웁니다. 전역 설정이나 작성자 정보는 변경하지 않습니다.

| 옵션 | 효과 |
| --- | --- |
| `pull.ff=only` | 이력이 갈라진 경우 기본 pull의 자동 병합을 중단 |
| `push.default=simple` | 기본 push에서 같은 이름의 브랜치로 전송하도록 제한 |
| `user.useConfigOnly=true` | 명시된 작성자 정보가 없으면 자동 추정을 방지 |

이 설정은 충돌을 완전히 막지 않습니다. 작업 전 원격 변경을 확인하고 프로젝트별로 작성자 이름과 이메일을 지정하세요. 최초 게시 기능은 소유자 계정에서만 사용하며 새 비공개 저장소를 생성하고 공개 범위를 확인한 뒤 main을 전송합니다.

### 이메일 관리

각 저장소의 이메일과 출처(global/local)를 먼저 확인하세요. **저장**은 해당 저장소에만 적용하고 **전역값 사용**은 로컬 이메일을 해제합니다. 변경은 다음 커밋부터 반영되며 기존 이력을 수정하지 않습니다. 연결된 Git worktree는 로컬 설정을 공유합니다.

```bash
"$MARU" github email agents-workbench developer@example.org
"$MARU" github inherit agents-workbench
```

MARU 자체는 기본 경로인 `~/Developer/personal/maru-workbench`에서 관리합니다. 푸시는 **관리 → 필수 저장소 → Push…**에서 실행합니다. 승인 전에 저장소·브랜치, 게시할 커밋과 파일, 이 Mac에만 남는 스테이징·미스테이징·미추적 파일을 구분해 보여 줍니다. `.github` 같은 숨김 경로도 표시하며 Git 제외 대상은 추가하지 않습니다. 일부만 커밋한 상태에서도 커밋한 내용만 푸시할 수 있고, 완료 후 원격 커밋 일치와 남은 변경을 따로 표시합니다. 강제 푸시는 사용하지 않습니다.

[설치와 제거 설계](docs/lifecycle.md)

### GitHub CLI 인증

**GitHub 로그인**을 누르면 Terminal에서 gh의 웹 인증 절차를 시작합니다. 브라우저에서 본인이 승인한 뒤 ⌘R로 갱신합니다. **로그아웃**은 현재 표시된 계정과 실제 계정이 일치할 때만 이 Mac의 저장된 인증을 해제합니다. 서버 토큰은 취소하지 않으며 HTTPS 인증에 영향을 줄 수 있습니다. 저장소 이메일은 별도 설정입니다.

### 설치 전 점검

**개발 도구** 또는 `"$MARU" readiness`로 두 저장소의 시범 점검 목록을 읽습니다. 시스템 목록은 docs/maru-v1.tsv, 작업 환경 목록은 integrations/maru/v1.tsv입니다. Brewfile 항목 수는 정적 선언 기준이며 설치 여부를 나타내지 않습니다. 이 조회는 저장소 셸 코드를 실행하지 않습니다.

## 개발 런타임

**개발 도구**에서 mise를 준비하고 **개발 런타임**에서 기본 도구를 적용합니다.
Java 21, Node.js 26(npm 포함), Python 3.14, Maven 3.9, pnpm 10의 패치 버전은
[dotfiles 카탈로그](https://github.com/leejongyoung/chezmoi-dotfiles/blob/main/docs/maru-runtimes-v1.json)에서 관리합니다.
연결된 카탈로그가 없으면 패키지에 포함한 사본을 사용합니다. uv와 zsh 플러그인은 Homebrew로 관리합니다.

| 작업 | CLI 예시 |
|---|---|
| 홈 기준 활성 버전과 프로젝트 파일 비교 | `maru runtime status "$PWD"` |
| 기본 도구 설치 및 전역 지정 미리보기 | `maru runtime plan defaults all` |
| 선택 버전 설치 미리보기 | `maru runtime plan install java@17` |
| 설치된 버전 지정 | `maru runtime plan project java@17 "$PWD"` |
| 전역 기본값 변경 | `maru runtime plan default node@24` |
| 최근 설정 변경 복원 | `maru runtime plan restore all "$PWD"` (전역은 경로 생략) |
| 미사용 버전 제거 | `maru runtime plan remove java@17` |

계획을 검토한 뒤 같은 인수로 `plan`을 `apply <token>`으로 바꿉니다.
복원은 마지막 MARU 설정 변경 한 건에만 적용되며 설치 파일은 유지됩니다.
제거 전 다른 프로젝트 사용 여부를 확인하세요. 프로젝트 전체를 색인하지 않습니다.

프로젝트 검사는 선택한 폴더의 파일만 읽습니다. Maven·Gradle Wrapper를 실행하지 않으며
동적 표현식, 범위, 별칭은 실제 프로젝트 환경을 보장하지 않습니다.
프로젝트 설정은 .mise.local.toml에 기록합니다. 팀 저장소에 커밋되지 않도록 제외 여부를 확인하고 신뢰할 수 있는 설정만 승인하세요.
