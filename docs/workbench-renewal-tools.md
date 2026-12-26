# 도구 선택표 — 현재 설치 경로와 연결 저장소의 차이

[리뉴얼 계획](workbench-renewal-plan.md) · MARU WorkBench 11.14.4 기준 · chezmoi-dotfiles `04e0477` · agent-workbench `7081a43`

**먼저 기존 설치 기능을 연결하고, 새 도구는 작업에 필요한 것만 선택한다.** 예를 들어 에이전트 작업을 시작할 때 OMP와 CodeGraph는 기존 화면에서 준비할 수 있다. PR 후속 처리에 필요한 `jq`는 새 선택 후보이고, Orca는 설치 출처부터 확인해야 한다. 세 항목에 같은 설치 버튼을 보여 주면 안 된다.

여기서 **기존**은 해당 버전 소스에 설치 동작이 있다는 뜻이다. **신규 후보**는 선언이 있지만 비교한 앱 설치 경로에 없는 항목, **확인 필요**는 식별·공급원·권한 등의 검토 전까지 설치를 열지 않을 항목이다. 실제 Mac에 설치돼 있는지, 현재 배포처에서 내려받을 수 있는지, 라이선스가 있는지는 조사하지 않았다. 진단·실행·공식 사이트 열기는 설치로 세지 않는다. 아래 선택 묶음과 승인 절차는 제안이며 현재 동작과 구분한다.

## 1. 현재 앱이 제공하는 범위

### 설치 마법사와 패키지 관리

앱의 `Resources/Policies/maru-install-v1.json`과 dotfiles의 `docs/maru-install-v1.json`은 동일하다. `maru-standards-v1.json`의 필수 기준과 `maru-runtimes-v1.json`도 두 저장소에서 일치한다. **마법사 22종**과 **개별 패키지 관리 25종**을 더하지 않는다. 후자가 전자를 포함한다.

| 환경 | 마법사 | 그중 필수 기준 | 개별 관리 | 개별 관리에만 추가되는 항목 |
|---|---:|---:|---:|---|
| 개발 `personal` | 20 | 10 | 23 | `git-credential-manager`, `antigravity-cli`, `antigravity` |
| 실행 `si` | 18 | 6 | 19 | `git-credential-manager` |
| 운영 `public` | 5 | 3 | 5 | 없음 |

아래에서 **필**은 표준의 필수 기준, **선**은 그 밖의 마법사 선택, **별**은 개별 관리에만 노출, —는 해당 목록에 없다는 뜻이다. 필수 기준과 제거 금지 규칙은 다르다. 예를 들어 CLI의 `REQUIRED`는 `gh`, `chezmoi`, `git`이다. 개별 변경 가능 여부는 선언, 연결, 관리자, 설치 기록과 경로에 따라 다시 판정한다.

| 패키지 ID 또는 도구명 | 종류·출처 | 개발 | 실행 | 운영 |
|---|---|:---:|:---:|:---:|
| `chezmoi`, `git`, `clamav` | 기본 formula | 필 | 필 | 필 |
| `starship` | 기본 formula | 필 | 선 | 선 |
| `ghostty` | desktop cask | 필 | 필 | 선 |
| `mise`, `uv` | 기본 formula | 필 | 필 | — |
| `gh` | 기본 formula | 필 | 선 | — |
| `herdr` | desktop formula | 필 | 선 | — |
| `omp` | mise `github:can1357/oh-my-pi` | 필 | — | — |
| `zsh-autosuggestions`, `zsh-syntax-highlighting`, `git-lfs`, `git-delta` | 기본 formula | 선 | 선 | — |
| `glab`, `lazygit` | optional formula | 선 | 선 | — |
| `sourcetree` | optional cask | 선 | 선 | — |
| `proton-mail`, `proton-pass`, `proton-drive` | desktop cask | 선 | — | — |
| `bruno`, `dbeaver-community` | desktop cask | — | 선 | — |
| `git-credential-manager` | optional cask · 인증 도우미 | 별 | 별 | — |
| `antigravity-cli` → `agy`, `antigravity` → Antigravity.app | 앱 자체 cask · IDE와 구분 | 별 | — | — |

마법사는 연결된 정책을 우선하고, 연결하지 않은 새 Mac에는 정식 앱 내장 목록을 제공하는 경로가 있다. 이때 개별 관리의 변경 권한까지 생기는 것은 아니다. Git 계정의 `gh`·`glab` 설치도 같은 ID다. `git-delta`의 실행명은 `delta`, ClamAV의 검사 대상은 `clamscan`과 `freshclam`이다. Zsh 플러그인은 실행 파일처럼 판정하지 않는다.

### 이미 별도 기능에서 설치하는 도구

| 기존 진입점 | 패키지 또는 런타임 | 리뉴얼 시 처리 |
|---|---|---|
| 개발 런타임 · mise | `java` 8/11/17/**21**/25, `node` 22/24/**26**, `python` 3.12/3.13/**3.14**, `maven` **3.9**, `pnpm` **10** | 굵은 값이 기본 계열. 실제 빌드는 정책의 `versions`를 표시하고 프로젝트 요구 버전과 비교한다. |
| 코드 탐색 | mise `npm:@colbymchenry/codegraph@1.6.7` | mise와 Node 준비 후 기존 설치·활성화로 이동. 인덱스 생성은 별도 승인이다. |
| Java·DB·보안 | formula `tomcat@9`, `tomcat@10`, `gradle@8`, `gradle`, `postgresql@17`, `mariadb@11.4`, `redis`, `syft`, `gitleaks`, `trivy` | 버전이 붙은 ID를 유지한다. 설치와 서비스 시작, 검사 DB 준비를 구분한다. |
| 컨테이너 | cask `orbstack` | `Brewfile.server`와 중복. 기존 Docker 환경과 실행 중인 엔진을 먼저 표시한다. |
| 로컬 모델 실행기 | formula `ollama`, `llama.cpp`, `incoai/tap/splash` · cask `lm-studio` | 모델 파일과 실행기를 분리한다. Splash의 외부 formula 신뢰는 별도 결정이다. |
| 운영 장비·알림 | formula `grafana`, `prometheus`, `beszel`, `loki`, `grafana-alloy`, `node_exporter`, `beszel-agent`, `ntfy` · cask `telegram`, `discord`, `mattermost`, `slack`, `microsoft-teams`, `element` | 대상 장비와 패키지 종류를 보존한다. desktop의 Telegram·Discord는 같은 Mac일 때만 중복이다. `ntfy` CLI는 서버가 아니다. |
| 운영 장비 이미지 | `louislam/uptime-kuma:2`, `prom/alertmanager:latest`, `zabbix/zabbix-server-pgsql:alpine-7.0-latest`, `binwiederhier/ntfy:latest`, `matrixdotorg/synapse:latest` | 이미지와 로컬 앱을 합치지 않는다. 적용 전 실제 이미지 다이제스트와 대상 장비를 확인한다. |

**주의:** `maru-studio-v1.json`의 `access`에 `tailscale-app`, `protonvpn`, `adguard`, `lulu`가 있지만, `studio.py`의 `access`와 `network.py`에서 확인되는 것은 점검 기능이다. 이를 일괄 설치 지원으로 간주하지 않는다. 마찬가지로 `agent_hub.py`가 `claude`, `codex`, `copilot`, `agy`, `hermes`를 인식해도 각 실행명의 설치 출처를 보장하지 않는다.

## 2. dotfiles에서 가져올 수 있는 선택지

`docs/profiles.md`의 **장비** 구분과 앱의 **작업 환경** 구분은 독립적이다. desktop은 기본 + server + desktop + mas, server는 기본 + server를 쓴다. `Brewfile.server`는 서버에서만 쓰는 파일이 아니다. `Brewfile.optional`은 어느 자동 묶음에도 들어가지 않는다. 개발 환경을 선택했다고 desktop 전체를 적용하거나, 운영 환경을 선택했다고 서버 앱을 자동 설치하지 않는다.

| 선언 파일 | 원본 수량 | 개별 패키지 관리와 일치 | 그 밖의 처리 |
|---|---:|---:|---|
| `Brewfile` | formula 81 + uv 도구 1 | 11 | 71개 중 1개는 MCP 범위, 나머지 70개는 아래에 분류 |
| `Brewfile.desktop` | formula 2 + cask 61 | 7 | 56개 중 운영 장비 경로 2개, 나머지 54개는 아래에 분류 |
| `Brewfile.server` | cask 2 | 0 | OrbStack 기존, Tailscale 설치 확인 필요 |
| `Brewfile.optional` | formula 2 + cask 2 | 4 | 전부 기존. 마법사에는 인증 도우미 제외 |
| `Brewfile.mas` | App Store 6 | 0 | 전부 별도 구매·설치 확인 |
| **합계** | **157** | **22** | **별도 기존 3 + MCP 1 + 신규·확인 필요 131** |

집계는 선언 항목 기준이다. tap 5개, mise의 OMP·CodeGraph, 앱 자체 Antigravity 2종은 157에 포함하지 않았다. 마법사 22종 중 Brewfile과 일치하는 것은 21종이고 나머지 1종은 mise의 OMP다. 개별 관리에서는 인증 도우미가 더해져 22개가 일치한다. 아래의 ID는 원본 표기이며, 공급원 유효성을 확인했다는 뜻은 아니다.

### 기본 70개 — 신규 선택 후보

`uv 도구`라고 명시한 항목 외에는 Homebrew formula다. 행 단위 강제 설치가 아니라 개별 체크 항목으로 제공한다.

| 선택 목적 | 패키지 ID | 추천 범위·주의 |
|---|---|---|
| 검색·탐색 | `bat`, `eza`, `fd`, `fzf`, `ripgrep`, `tree`, `zoxide`, `tlrc`, `neovim` | 개발·실행. `ripgrep` → `rg`. 셸 초기화와 기본 편집기 변경은 제외 |
| 터미널·파일 | `atool`, `convmv`, `coreutils`, `sevenzip`, `zsh`, `zsh-completions` | 필요한 형식만. macOS 셸·기본 명령 대체 금지 |
| 데이터·HTTP | `jq`, `yq`, `curl`, `wget`, `xh` | PR 후속 처리에는 `jq` 먼저. 시스템 `curl`과 구분 |
| 성능·저장소 | `btop`, `dust`, `hyperfine`, `procs`, `mole`, `rclone` | 운영 점검은 앞의 읽기 도구 위주. 정리·동기화는 설치 후에도 실행 안 함 |
| 네트워크·서명 | `gping`, `iperf3`, `nmap`, `gnupg`, `pinentry-mac` | 승인된 운영 장비만. 스캔·서버 시작·키 설정 없음 |
| 빌드·라이브러리 | `automake`, `bear`, `cmake`, `gcc`, `just`, `libyaml`, `ninja`, `tcl-tk`, `grpc`, `protobuf` | 개발 프로젝트가 요구할 때. 단순 의존성은 직접 선택 항목과 구분 |
| 언어·분석 | `dotnet`, `go`, `gopls`, `jdtls`, `pyright`, `typescript`, `typescript-language-server`, `ghidra` | 저장소 언어에 맞춰 선택. 프로젝트에 이미 있는 언어 서버 우선 |
| Rust | `rust`, `rustup`, `rust-analyzer`, `cargo-cyclonedx`, `cargo-deny` | `rust`와 `rustup`은 관리 방식부터 하나 선택 |
| 임베디드 | `dfu-util`, `open-ocd`, `platformio`, `probe-rs/probe-rs/probe-rs`, `stlink` | 개발 전용. 외부 tap 확인, 장치 접근과 쓰기는 별도 |
| 미디어·문서 | `ffmpeg`, `handbrake`, `imagemagick`, `danielgatis/imgcat/imgcat`, `pandoc`, `poppler`, `tesseract`, `tesseract-lang`, `whisper.cpp`, `yt-dlp` | 미디어 작업에는 `handbrake` → `HandBrakeCLI`. OCR 언어팩·모델은 별도 용량 표시 |
| 명세 작업 | uv 도구 `specify-cli` | `uv` 자체와 다른 항목. 배포처와 실제 실행명을 확인한 뒤 제공 |

기본 파일의 tap은 `anomalyco/tap`, `danielgatis/imgcat`, `komi-store/komi-store`, `leejongyoung/cask`, `probe-rs/probe-rs`다. tap 자체는 도구가 아니다. 짧은 이름만으로 공식 공급원이라고 단정하지 말고 실제로 선택된 항목의 전체 출처를 확인한다. 다른 tap을 일괄 추가하거나 저장소의 `trusted: true`를 사용자 동의로 대체하지 않는다.

### desktop 54개와 공통 server 1개 — 신규 선택 또는 확인 필요

desktop에서 기존 7개와 운영 장비의 `telegram`, `discord`를 뺀 목록이다. `mas`만 formula이고 나머지는 cask다. 마지막 행은 server 파일에서 온다.

| 선택 목적 | 패키지 ID | 제안 |
|---|---|---|
| 에이전트·대화 | `claude-code`, `codex`, `claude`, `chatgpt` | 개발 선택. 앞의 둘은 CLI, 뒤의 둘은 데스크톱 앱. `claude` 실행명과 cask 이름 충돌 주의 |
| 문서·협업 | `hancom-word`, `microsoft-word`, `microsoft-excel`, `microsoft-powerpoint`, `obsidian`, `zoom`, `google-drive` | 실행 환경은 승인된 앱만. 라이선스·동기화 폴더 확인 필요 |
| 브라우저·전송 | `google-chrome`, `aside`, `tor-browser`, `transmission` | 조직 정책 확인. 기본 브라우저 변경·전송 시작 없음 |
| 제작·설계 | `blender`, `figma`, `cadcraft`, `effectcraft`, `figcraft`, `photocraft`, `vectorcraft`, `kicad` | 프로젝트별 선택. 유사 이름을 동일 제품으로 묶지 않음 |
| 영상·이미지 | `flowvision`, `iina`, `obs`, `upscayl` | 카메라·화면 기록 등 권한은 실행 시 별도 |
| 장치·가상화 | `gcc-arm-embedded`, `logi-options+`, `macfuse`, `parallels` | 아키텍처·드라이버·관리자 승인·재시동 여부 확인 필요 |
| 네트워크 보호 | `adguard`, `lulu`, `protonvpn` | 기존 네트워크 진단에 연결. DNS·필터·VPN 충돌 확인 전 설치 보류 |
| 유틸리티·스토어 | `forel`, `raycast`, `vorssaint`, `komi-store/komi-store/komi-store`, formula `mas` | 파일 자동화·단축키·외부 스토어 신뢰 확인. `mas`는 스토어 접근 도구일 뿐 구매 권한이 아님 |
| 개발 글꼴 | `font-d2coding`, `font-fira-code-nerd-font`, `font-jetbrains-mono-nerd-font`, `font-meslo-lg-nerd-font`, `font-source-code-pro` | 현재 터미널에서 쓰는 패밀리만 우선 선택 |
| 문서·화면 글꼴 | `font-ibm-plex-sans-kr`, `font-lato`, `font-montserrat`, `font-noto-sans`, `font-open-sans`, `font-pretendard`, `font-pretendard-gov`, `font-pretendard-std`, `font-roboto`, `font-suit` | 같은 패밀리의 기존 사용자·시스템 글꼴과 비교 |
| 공통 장비 · server | `tailscale-app` | Tailscale 앱. CLI 전용·스토어판과 구분하고 기존 VPN과 조직 정책 확인 필요 |

### App Store 6개 — 확인 필요

`Brewfile.mas`의 **숫자 ID**를 비교 키로 쓴다. 이름만 같은 앱이나 다른 채널에서 설치한 앱을 교체하지 않는다. 계정 로그인·지역·구매·용량 확인 후 스토어에서 직접 승인하는 방식을 우선한다.

| 앱 | ID | 앱 | ID |
|---|---:|---|---:|
| Accelerate | `1459809092` | Folder Preview | `6698876601` |
| Markdown Preview | `6739955340` | Xcode | `497799835` |
| 반디집 | `1265704574` | 카카오톡 | `869223134` |

Xcode 전체 설치는 Command Line Tools 준비와 별개다. 미리보기 확장 활성화, 메시지 로그인, 기본 압축 앱 변경은 설치에 포함하지 않는다.

## 3. agent-workbench에서 실제로 요구하는 것

루트 `README.md`, `mise.toml`과 아래 `scripts/`의 명시적 요구만 반영했다. 개인 작업 폴더나 작업별 설정을 도구 공급원으로 사용하지 않는다. MCP·스킬 구성은 이 목록 밖이다.

| 근거·작업 | 확인할 실행명 → 공급원 | 선택 판단 |
|---|---|---|
| `scripts/doctor.sh` 빠른 점검 | `brew` → Homebrew, `git`, `gh`, `mise`, `herdr` → 같은 이름 formula, `omp` → mise `github:can1357/oh-my-pi` | Homebrew는 선행 조건, 나머지는 기존 개발 환경. 빠른 점검 기준이지 모든 하위 명령이 여섯 개를 요구하는 것은 아님 |
| `mise.toml` | `python = 3.14`, `node = lts`, `uv = latest` | Python은 기존 계열과 일치. Node의 LTS와 앱 기본 26을 같은 값으로 가정하지 않는다. uv는 앱의 brew판과 프로젝트의 mise판을 구분 |
| `scripts/setup.sh`, `scripts/doctor.sh` | `codegraph` → mise `npm:@colbymchenry/codegraph` | 앱은 `1.6.7`, dotfiles 전역은 `latest`. 기존 실행본·설정이 있으면 소유자를 고른 뒤 버전 차이만 표시 |
| `scripts/omp-upgrade.sh` | `omp` → `github:can1357/oh-my-pi` | 전역 mise 업그레이드와 MARU 전용 설치는 다른 위치다. 같은 바이너리 링크를 두 관리자가 갱신하지 않도록 선택 |
| `scripts/pr-followup.sh` | `gh` + `jq` | `gh` 기존, `jq` 신규. 설치 완료와 GitHub 인증 성공을 구분 |
| `scripts/doctor.sh` 선택 경고 | `HandBrakeCLI` → formula `handbrake`, `claude` → cask `claude-code`, `codex` → cask `codex` | 미디어 작업과 선택 에이전트에만 노출. CLI를 인식해도 기존 설치 채널은 임의 변경하지 않음 |
| `scripts/ops-agent.sh`의 Orca 경로 | `orca` → Orca.app 필요 | **미확인**: 이 근거만으로 Homebrew ID나 배포처를 정할 수 없다. 설치 안내·경로 확인만 제공 |

추가로 dotfiles `dot_config/mise/config.toml`에는 `npm:kordoc`, `pipx:mlx-whisper`, `pipx:huggingface-hub`가 있다. 뒤의 두 항목은 Python 3.14 지정이 있다. 각각 문서·음성 변환·모델 다운로드의 선택 후보이며 위 빠른 점검의 필수 도구가 아니다. `whisper.cpp`와 `mlx-whisper`를 이름이 비슷하다는 이유로 합치지 않는다. 이 세 항목도 Brewfile 157개와 별도다.

## 4. 리뉴얼에서 제안하는 선택 순서

1. **현재 환경 유지** — 기존 3개 작업 환경의 표준 차이부터 보여 준다. 추가 묶음은 모두 미선택으로 시작한다. 서버에서 `herdr`·`ghostty`처럼 desktop 선언이 필요한 항목은 선언 파일 유무와 지원 범위를 먼저 표시한다.
2. **개발 + 에이전트** — `git`, `gh`, `mise`, `herdr`, OMP와 프로젝트 런타임 상태를 먼저 비교한다. 코드 탐색은 기존 CodeGraph 경로로 연결한다. PR 후속 처리는 `jq`, 미디어는 `handbrake`, 추가 에이전트는 `claude-code` 또는 `codex`만 선택한다. Herdr 플러그인·Git 훅·프로젝트 신뢰는 패키지 설치와 분리한다.
3. **실행 + 프로젝트** — 기존 `bruno`, `dbeaver-community`와 프로젝트가 요구하는 Java·Node·DB를 우선한다. 새 도구는 `jq`, `yq`, `ripgrep` 등 필요한 것만 고른다. 서비스 시작·포트 변경과 사내 인증 설정은 하지 않는다.
4. **운영 + 승인 장비** — 기본 5개 범위를 유지한다. 추가 진단 도구는 `btop`, `dust`, `procs` 등 승인 목록에서만 고른다. 장비용 패키지와 대화 앱을 로컬 Mac 설치로 바꾸지 않는다. VPN·필터·외부 tap·스토어는 관리자 검토 전까지 차단한다.

### 분야별로 선택할 앱과 도구

아래는 위 목록을 용도별로 다시 찾는 표다. **추가 제안**은 비교한 Brewfile과 앱 설치 목록 밖의 패키지로, ID도 배포처 검증 전의 후보다. 위 수량에는 넣지 않는다.

| 분야 | 우선 선택할 기존 선언 | 추가 제안·선택 기준 |
|---|---|---|
| 영상 | cask `iina`(재생), `obs`(녹화), `effectcraft`(합성) · formula `ffmpeg`, `handbrake`(변환) | 편집이 필요할 때만 Shotcut(cask 후보 `shotcut`). 녹화 권한과 변환 출력 경로를 분리한다. |
| 이미지 | cask `flowvision`(열람), `photocraft`(보정), `vectorcraft`(벡터), `upscayl`(확대) · formula `imagemagick`(일괄 처리) | SVG 편집 대안은 Inkscape(cask 후보 `inkscape`). 원본 보존과 색상 프로필 유지 여부를 확인한다. |
| 임베디드 | cask `kicad`(회로·기판), `gcc-arm-embedded`(툴체인) · formula `platformio`, `open-ocd`, `probe-rs/probe-rs/probe-rs`, `stlink`, `dfu-util` | 보드·칩·프로브가 정해진 뒤 호환되는 도구만 고른다. PlatformIO가 관리하는 컴파일러와 별도 툴체인을 중복 설치하지 않는다. |
| 리버싱 · 본인 산출물 호환성 | formula `ghidra` · 이미 설치된 개발 도구의 `file`, `otool`, `nm` 가용 여부 확인 | 먼저 본인 빌드의 아키텍처·동적 라이브러리·공개 심볼 차이를 읽기 전용으로 비교한다. 필요할 때만 LLVM(formula 후보 `llvm`)을 검토한다. |
| 법률 문서 | cask `hancom-word`, `microsoft-word` · formula `poppler`, `tesseract`, `tesseract-lang`, `pandoc` | 판례·법령 출처 정리에는 Zotero(cask 후보 `zotero`). 원문·시행일·쪽 번호를 유지하고 OCR 결과는 원문과 대조한다. 비공개 자료의 외부 전송·동기화는 기본 해제한다. |
| 공공데이터 | cask `bruno`(API), `dbeaver-community`(조회), `microsoft-excel`(표) · formula `jq`, `yq` | 대용량 CSV·Parquet은 DuckDB(formula 후보 `duckdb`), 공간정보는 QGIS(cask 후보 `qgis`). 제공기관·기준일·이용 조건·인코딩·좌표계를 확인한다. |

### 설치 전후의 안전 조건

| 단계 | 동작과 중단 기준 |
|---|---|
| 1. 읽기 전용 비교 | 앱 버전, 승인한 저장소 및 선언 변경, 대상 장비, 관리자 종류, 전체 패키지 ID, 버전, 실제 경로, 앱 번들·설치 기록을 비교한다. `brew bundle`, `chezmoi apply`, `mise trust`, `doctor --fix`, 작업 초기화는 실행하지 않는다. Brewfile은 실행하지 않고 허용된 선언만 읽는다. 해석할 수 없는 선언은 확인 필요로 남긴다. |
| 2. 중복·충돌 해소 | 같은 장비·관리자·ID·설치 범위는 한 번만 계획한다. `/usr/bin/git`과 Homebrew Git, mise shim과 brew `uv`, MARU 전용 OMP와 전역 OMP, 기존 앱과 cask, 시스템·사용자 글꼴을 별도로 표시한다. 공급원이나 소유권이 다르면 기본은 기존 유지다. `git-credential-manager`는 기존 인증 도우미와 관리자 승인 여부를 먼저 확인한다. |
| 3. 변경안 승인 | 도구별 추가·갱신·유지·보류와 그 이유, 실제 버전·경로·의존성·디스크 사용량·서명 또는 해시·관리자 요청을 표시한다. 확인할 수 없는 값은 미확인으로 쓴다. 외부 공급원, 구매, 시스템 확장, 네트워크 변경은 묶음 승인에서 제외한다. 선언·대상·기록이 달라지면 승인을 폐기한다. |
| 4. 선택 적용 | 승인된 관리자와 ID만 사용한다. 선행 도구 → 런타임 → 개별 패키지 순으로 적용하고, 이미 충족한 항목은 건너뛴다. 실패 시 의존 항목을 보류하고 성공한 항목만 기록한다. 전체 bundle 적용, 자동 로그인, 서비스 시작, 설정 덮어쓰기는 하지 않는다. |
| 5. 확인과 복구 | 실행 경로·버전·번들·관리 기록을 다시 비교한다. 실패 사유와 다시 선택할 항목을 보여 준다. 이번 변경으로 새로 생겼고 기록이 일치하며 다른 환경에서 쓰지 않는 항목만 제거 후보로 삼는다. 기존 설치, 외부 관리, 변경된 파일, 공유 의존성, 사용자 데이터는 유지한다. 갱신 전 버전 복원이 보장되지 않으면 승인 전에 명시한다. |

**완료 판정 예시:** desktop 사용자가 PR 묶음만 선택하고 `gh`가 이미 준비된 경우 변경안에는 `jq`만 남아야 한다. 기존 전역 OMP와 MARU 링크가 충돌하면 어느 쪽도 교체하지 않아야 한다. server 장비에서는 App Store와 desktop 묶음이 따라오지 않아야 한다. 같은 상태에서 다시 비교하면 완료한 항목을 재설치하지 않아야 한다.

## 근거 위치

- 앱: [설치 안내](install.md), [설치 정책](../Resources/Policies/maru-install-v1.json), [표준](../Resources/Policies/maru-standards-v1.json), [런타임](../Resources/Policies/maru-runtimes-v1.json), [마법사](../Sources/CLI/ops.py), [패키지 관리](../Sources/CLI/package_catalog.py), [경로·소유권](../Sources/CLI/workbench.py).
- 별도 기능: [Studio 정책](../Resources/Policies/maru-studio-v1.json), [Studio 동작](../Sources/CLI/studio.py), [운영 장비](../Sources/CLI/ops_worker.py), [로컬 모델 실행기](../Sources/App/LocalLLMInstall.swift), [코드 탐색](../Sources/CLI/code_graph.py), [에이전트 인식](../Sources/CLI/agent_hub.py), [네트워크 점검](../Sources/CLI/network.py).
- 연결 저장소: 표에 적은 각 파일은 상단 리비전의 저장소 루트 기준이다. dotfiles의 `dot_config/mise/conf.d/20-maru.toml.tmpl`은 `docs/maru-runtimes-v1.json`에서 기본 버전을 가져온다. 이 전역 기본값과 agent-workbench 루트 `mise.toml`의 프로젝트 조건을 별개로 비교한다.
