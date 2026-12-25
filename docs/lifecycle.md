# 개발 도구 설치와 제거

## 관리 범위

MARU는 연결된 chezmoi-dotfiles의 Brewfile, Brewfile.desktop, dot_config/mise/config.toml에서 허용된 항목을 확인한다. 선언이 없으면 새 설치와 업데이트를 차단한다. 새 Mac에서 연결하지 않은 경우에만 관리 → 개발 환경에서 정식 앱에 포함된 프로필을 사용한다. 변경 직전에 개인 서명을 확인하며 저장 경로가 사라졌거나 origin이 다르면 대체 목록으로 우회하지 않는다. 전체 chezmoi apply와 Homebrew 자체 설치·삭제는 실행하지 않는다. 앱은 관리 → 개발 환경 화면에서 Ghostty, Bruno, DBeaver와 Proton Mail·Pass·Drive를 지원한다.

- Homebrew는 Herdr CLI, mise, Starship, ClamAV, uv, gh, chezmoi, git을 담당한다. 이미 실행 파일이나 패키지 디렉터리가 있으면 외부 관리로 표시한다.
- OMP는 mise의 github:can1357/oh-my-pi를 전용 데이터 폴더에 설치하고 ~/.local/bin/omp에 연결한다. 기존 링크를 덮어쓰지 않는다. OMP를 제거한 후에만 MARU가 설치한 mise를 제거할 수 있다.
- 기록은 ~/Library/Application Support/MARU WorkBench/packages/ 아래에 저장한다. 도구별 JSON에는 버전, 실행 파일 경로, 파일 번호, 수정 시각과 크기가 있다. history.jsonl에는 시각, 동작, 대상, 시작과 완료 버전 또는 실패가 남는다.

## 문제 해결

1. 한 번에 한 도구만 변경한다. 실행 중인 도구를 먼저 종료한다. Homebrew가 필요로 하는 의존성도 바뀔 수 있다.
2. 파일이 바뀌거나 실행 경로가 달라지면 변경을 중단한다. 개발 도구에서 명령어 위치와 기록을 비교한다. 설치 도중 실패한 패키지는 외부 관리로 보일 수 있다. 기록을 임의로 만들지 않는다.
3. 제거 시 Homebrew의 설치된 의존 패키지를 확인하고 자동 정리를 끈다. OMP는 기록한 버전과 연결만 제거한다. 이전 버전 캐시, 다른 버전, 사용자 설정 및 인증 파일은 남을 수 있다. 관리 → 개발 환경에서 일괄 설치가 중단되면 성공 항목을 유지한다. 실패 항목은 다시 점검해 아직 필요한 항목만 선택한다. 동시에 같은 작업을 재실행할 수 없다. 사용자가 별도로 되돌리기를 승인하면 해당 기록에 남아 있는 도구만 역순으로 제거한다.
4. 실제 프로젝트, inbox, SSH 키와 보고서는 삭제 대상에 포함하지 않는다.

검증은 저장소 루트에서 `make test-cli T="test_workbench test_ops"`로 실행한다. 임시 저장소와 모의 Homebrew로 설치, 업데이트, 제거, 재설치, 외부 변경, 실패와 워크트리 조회를 확인한다.
