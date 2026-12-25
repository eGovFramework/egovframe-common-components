# 005 · 인수 검사

| 작업 | 재현 경로 |
| --- | --- |
| SP-01 설정과 복원 | `swift test --filter MacPreferencesTests` → 별도 계정에서 변경·외부 변경·복원 |
| SP-02 일정과 실행 | `swift test --filter Sprint` → `make test-cli T="test_sprint_guard test_relay"` → 수면·재시작·알림 중복 |
| SP-03 자료와 승인 | `MARU_UI_REVIEW=1 swift test --filter InterfaceReview` → 자료 선택, 부분 승인과 되돌리기 |
| SP-04 외부 서비스 | `make test-cli T="test_sprint_github test_sprint_remote"` → 시험 계정에서 승인 후 게시·권한 철회 |

배포 전 이전 안정판을 지정해 `make upgrade-check PREVIOUS=이전ZIP`을 실행한다. 실제 권한 부여·외부 게시·유료 모델 사용은 별도 동의를 받고 수행한다.
