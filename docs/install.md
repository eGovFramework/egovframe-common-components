# MARU WorkBench 10.0.0-rc.2 설치 안내

Apple Silicon Mac과 macOS 14 이상에서 사용하는 개인용 로컬 빌드입니다. Apple 공증과 기관 배포 서명은 별도로 준비해야 합니다. macOS에서 실행을 차단하면 조직의 승인된 배포 절차나 신뢰하는 소스 빌드를 이용하세요.

## 10.0 비공개 출시 후보

정식 앱과 함께 사용할 때는 install-preview.command로 설치하세요. 개발판이 이미 있다면 미리보기를 종료한 뒤 압축을 푼 폴더에서 `./install-preview.command --upgrade`를 실행하세요. 기존 미리보기와 동일한 CLI인지 확인하고 이전 앱을 별도로 보관합니다. 정식 앱의 예약과 복원은 미리보기에서 변경할 수 없습니다. 두 앱은 로컬 작업 데이터와 도구 설정을 공유합니다. Apple 공증 전이며 실제 Mac mini 추론 및 조직 배포 시험은 별도입니다.

## 새 Mac

1. Xcode Command Line Tools를 설치합니다. 패키지 설치에는 /opt/homebrew/bin/brew가 필요합니다.
2. 압축을 풀고 install.command를 실행합니다. 앱은 ~/Applications, CLI는 ~/.local/bin에 설치합니다. 기존 앱이나 CLI가 있으면 중단합니다. 설치만 하려면 터미널에서 ./install.command --offline을 실행합니다.
3. 선택적으로 GitHub CLI 설치와 웹 인증을 진행합니다. 복제할 저장소를 하나씩 확인합니다. 계정 접근이 필요한 경우 사용자가 직접 로그인합니다. 저장소 복제를 건너뛰었다면 앱의 저장소 화면에서 로컬 복제본을 연결하세요.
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
