# MARU WorkBench 설치 안내

Apple Silicon Mac과 macOS 14 이상에서 사용하는 개인용 로컬 빌드입니다. Apple 공증과 기관 배포 서명은 별도로 준비해야 합니다. macOS에서 실행을 차단하면 조직의 승인된 배포 절차나 신뢰하는 소스 빌드를 이용하세요.

## 비공개 정식판

ZIP과 체크섬을 함께 받은 뒤 해당 버전의 파일명으로 `shasum -a 256 -c MARU-WorkBench-11.4.2-arm64.zip.sha256`을 실행하세요. 기존 정식판은 앱 종료 후 압축을 푼 폴더에서 `./install.command --upgrade`로 교체합니다. **관리 → 앱 관리**에서 백업의 서명과 버전을 검토하고 복원할 수 있습니다. Preview와 정식판은 로컬 데이터를 공유하므로 Preview 정리 시 공용 데이터는 유지하세요.

11.1.1에서 개인용 인증서로 처음 전환합니다. 업데이트 후 업무 계정에 접근 제한이 표시되면 시스템 설정 → 개인정보 보호 및 보안 → 전체 디스크 접근 권한에서 설치된 MARU WorkBench의 허용 여부를 확인한 뒤 앱을 완전히 종료하고 다시 여세요.

## 새 Mac

1. Xcode Command Line Tools를 설치합니다. 패키지 설치에는 /opt/homebrew/bin/brew가 필요합니다.
2. 압축을 풀고 install.command를 실행합니다. 앱은 ~/Applications, CLI는 ~/.local/bin에 설치합니다. 기존 앱이나 CLI가 있으면 중단합니다. 설치만 하려면 터미널에서 ./install.command --offline을 실행합니다.
3. 필수 저장소가 누락되었다면 앱의 초기 설정 마법사에서 기존 폴더를 연결합니다. 복제하려면 **프로젝트 → Git 계정**에서 GitHub CLI를 설치하고 직접 로그인하세요. **관리 → 필수 저장소**에서 대상 경로를 검토하고 빠진 저장소만 복제하세요. HTTPS 복제에는 SSH 키가 필요하지 않습니다.
4. 관리 → 설치 및 복원에서 프로필을 선택합니다. 원하는 앱과 도구를 체크하고 목록을 확인한 후 설치합니다. 설치 프로필은 네트워크와 업무 프로필을 변경하지 않습니다.
5. 기존 설정과 인증정보를 확인한 다음 필요한 도구만 사용하세요. 설치가 자동으로 전체 dotfiles 설정을 적용하지는 않습니다.

Homebrew가 없으면 공식 설치 안내 https://brew.sh/ko/ 를 참고하세요. 기존 셸의 PATH에 ~/.local/bin이 없다면 절대 경로로 CLI를 사용합니다. 기술 지원을 위해 원본 설정 파일이나 인증정보를 외부로 전송하지 마세요.

## 기존 Mac

- GitHub 원격 확인 후 변경이 없는 main에서만 앞선 커밋으로 이동할 수 있습니다. MARU 자체 소스는 ~/Developer/personal/maru-workbench에 둡니다.
- MARU 빌드 및 교체는 소스 커밋의 build.sh를 실행합니다. 해당 커밋을 검토하고 신뢰할 때만 진행하세요. 앱을 다시 실행하면 새 버전이 반영됩니다.
- 앱 교체본은 ~/Library/Application Support/MARU WorkBench/backups/ 아래에 보관합니다. 이전 버전으로 돌아가려면 앱을 종료하고 현재 앱을 별도로 보관한 후 이전 .bundle을 MARU WorkBench.app으로 복사합니다.
- 터미널 설정 백업은 이 Mac에만 남습니다. 파일 안에 개인 값이 들어 있을 수 있으므로 외부 공유 전에 확인하세요.

### 개발 런타임
개발 도구에서 mise를 설치하고 개발 런타임에서 기본 도구 적용을 선택합니다.
dotfiles로 셸 설정을 관리하지 않는 경우 zsh 초기화 파일에 `eval "$(mise activate zsh)"`를 한 번 추가합니다.
새 터미널에서 `maru runtime status`와 `mise current`로 확인합니다.
앱 삭제 시 개발 도구와 프로젝트 설정은 유지됩니다. 필요한 설정 복원과 관리 버전 제거를 먼저 진행하세요.

## 설치 경로

Apple Silicon의 Homebrew 실행 파일은 /opt/homebrew/bin/brew다. 패키지 확인 창에 표시되는 경로를 확인한다. Syft, Gitleaks, Trivy는 /opt/homebrew/bin 아래 실행 파일이 해당 패키지의 Cellar 경로와 일치해야 검사할 수 있다. ClamAV는 clamscan과 freshclam을 모두 확인한다. Trivy의 로컬 DB는 별도로 준비한다.

앱 설치 대상은 /Applications다. Tailscale과 AdGuard의 패키지 설치 프로그램은 관리자 인증을 요청할 수 있다. 사용자 폴더의 앱이나 관리 외 설치는 덮어쓰지 않는다.
