# 설계 결정과 위험 관리

## 비교 근거

| 공식 자료 | 채택한 작업 방식 | MARU에서의 제약 |
| --- | --- | --- |
| [Linear 즐겨찾기](https://linear.app/docs/favorites) | 자주 쓰는 화면과 프로젝트의 사이드바 진입 | 화면은 정수 ID만, 프로젝트는 기존 로컬 즐겨찾기만 사용한다. |
| [GitHub Desktop](https://docs.github.com/en/desktop/overview/creating-your-first-repository-using-github-desktop) | 저장소와 브랜치를 먼저 식별하고 관련 작업으로 이동 | 원격 복제·프로젝트 생성은 별도 확인, 선택 자체로 명령 실행 금지. |
| [Docker Desktop](https://docs.docker.com/desktop/use-desktop/container) | 상태 필터와 대상별 조작, 필요할 때 상세 확인 | 자동 일괄 변경 대신 개별 승인과 기존 소유권 정책 유지. |
| [Raycast](https://manual.raycast.com/action-panel) | 검색 결과에서 단축키와 다음 동작 노출 | Return은 화면 또는 작성 창만 연다. 실행·삭제를 검색 결과에 넣지 않는다. |
| [Apple Split Views](https://developer.apple.com/design/human-interface-guidelines/split-views) | 상위 영역과 상세 선택을 나란히 표시 | 최소 폭에서 3열 고정 대신 탭과 전체 메뉴 사용. |

## 구현 경계

1. `Model`의 경로·히스토리와 `MenuGroup`을 유일한 탐색 기준으로 둔다. `WorkbenchPins`는 키보드·도구 막대·사이드바가 공유한다. 같은 이름의 메뉴는 프로필로 구분한다. `Portfolio`가 보유한 목록 외에 디스크를 탐색하지 않는다.
2. 공통 SwiftUI 컴포넌트는 표시만 담당한다. 각 패널이 조회와 승인 단계를 소유하고 CLI에서 정책·범위·버전 토큰을 재검증한다. 모바일은 기존 동일 출처 API와 CSP를 유지한다.
3. 고정된 빌드 번호 재사용 시 설치 거부가 발생했던 10.23.1 → 10.24.0 사례를 회귀 조건으로 둔다. `make candidate`는 입력 ZIP을 검증하고 지정 커밋의 임시 복제본에서 빌드한다. 직전판과 후보는 별도 홈에서 교체하고 되돌린다. 실패하면 임시 폴더만 폐기한다.
4. [추적표](../../docs/requirements/trace.md)에서 코드와 확인 절차를 찾는다. 체크박스는 구현 범위이며 배포 승인이 아니다. 실제 기기·보조 기술과 공증은 별도 판정한다. 배포 후 장애 시 **관리 → 앱 관리**에서 이전 서명본을 검토·복원한다.
