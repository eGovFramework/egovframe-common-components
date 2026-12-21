# MARU WorkBench 2.0 Beta → 3.0 → 4.0

## 목표
Apple Silicon용 MARU에서 dotfiles 정책에 따라 Java 프로젝트, 로컬 개발 서비스, 터미널, 연결 진단과 복구를 관리한다. 9~17단계의 로컬 베타를 구현하고 기존 Mac과 임시 홈에서 검증한 설치 패키지를 준비한다. 3.0에서 다중 저장소를 관리하고 4.0에서 프로필별 표준 점검과 공유용 결과를 제공하며 세 버전을 비공개 GitHub에 출시한다.

## 작업 체크리스트
- [x] 09 eGovFrame·Spring Boot 선언 및 Wrapper 확인, Tomcat·Gradle 선택 설치
- [x] 10 PostgreSQL·MariaDB·Redis 패키지와 임시 서비스 관리
- [x] 11 OrbStack 설치 및 로컬 Docker 컨테이너 제어
- [x] 12 개인·SI·공공기관 저장소와 Java·Node·Python 시작 프로젝트 생성
- [x] 13 Ghostty·Herdr·OMP 실행 및 청자·쪽빛 테마 백업과 복구
- [x] 14 SSH 설정 점검과 Tailscale·Proton VPN·AdGuard·LuLu 연동
- [x] 15 ClamAV 검사 추이 및 주간 통합 보고서
- [x] 16 프로필별 설치 목록 저장과 정책에 맞는 누락 항목 복구
- [x] 17a 임시 홈의 오프라인 설치와 CLI 프로젝트 생성 통합 테스트
- [x] 17b 선택 패키지와 서비스의 설치 소유권 및 상태 변경 보호 검증
- [x] 17c 2.0 Beta 버전과 화면 탐색 정리
- [x] 17d 설치·운영·검증 문서와 dotfiles 정책 관리 지침
- [x] 17e 전체 회귀 테스트, 빌드 및 배포 ZIP 검증
- [x] 17f 이전 앱 백업, 로컬 설치 및 GUI 점검
- [x] 17g 코드 잔여물 및 두 저장소 변경 범위 확인

- [ ] 17h 비공개 v2.0.0-beta.1 릴리스와 자산 확인
- [ ] 30a 프로젝트 목록 및 Git·기술 스택·버전 차이 분석
- [ ] 30b 프로젝트 전환과 상세 점검, 작업 폴더 즐겨찾기
- [ ] 30c 3.0 안내·검증 및 비공개 릴리스
- [ ] 40a 개인·SI·공공기관 개발 환경 표준과 누락·변경 점검
- [ ] 40b 공유용 비식별 점검표 내보내기 및 이전 결과 비교
- [ ] 40c 4.0 대시보드와 운영 안내
- [ ] 40d 4.0 빌드·설치·GUI·회귀 검증
- [ ] 40e 비공개 4.0 릴리스, 원격 자산 및 저장소 최종 검증

- [ ] 50a 기존 Home·Brain 운영 자료를 바탕으로 다중 기기·Splash·Qwen4 연동 설계 및 검증 계획 작성

## 검증 명령
- MARU에서 `/usr/bin/python3 -B -m unittest`, `bash test-repos.sh`, `./package.sh`, `bash test-release.sh`
- dotfiles에서 `node --test tests/*.test.mjs`
- 양쪽에서 `git diff --check`와 `git status --short`

## 시도 및 실패 로그
- 09~16 단계별 Swift 빌드와 단위 테스트를 통과했다. 16단계까지 51건이다.
- 10 외부 설치 모의 테스트에서 설치 버튼이 노출돼 경로 확인에 설치된 keg 정보도 포함했다. 재검증을 통과했다.
- 15 zsh의 path 변수에 보고서 경로를 넣어 grep을 찾지 못했다. report로 바꾸고 실제 통합 보고서 집계를 확인했다.
- 17a 임시 홈 설치, 6개 화면의 CLI, 3종 프로젝트 생성, 중복·만료 요청 차단 통과.
- 17b Homebrew 설치 영수증 교체와 서비스 포트 점유 변경을 검증했다. 테스트 53건 통과.
- 2.0 Beta 빌드·ZIP·임시 설치, MARU 53건, dotfiles 40건, 저장소·인증 모의 테스트 통과.
- 설치본 2.0.0-beta.1의 개요와 새 화면 6개를 확인했다. 기존 앱은 로컬 backups에 보존했다.
