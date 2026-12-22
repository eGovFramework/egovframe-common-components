## 변경 내용
<!-- 사용자가 겪던 문제와 달라지는 동작 -->

## 관련 Issue와 명세
<!-- 관련 #번호, specs/ 경로, 수용 조건별 결과, 남은 문제 -->

## 검증
<!-- 실행한 명령과 결과. 실행하지 않은 검사는 적지 않습니다. -->
- [ ] 변경한 모듈의 테스트
- [ ] `make check`
- [ ] 업그레이드에 영향이 있으면 `make upgrade-check PREVIOUS=<이전 ZIP>`
- [ ] 변경한 화면을 [사용성 검증 기준](https://github.com/leejongyoung/maru-workbench/blob/main/docs/development.md#%EC%82%AC%EC%9A%A9%EC%84%B1-%EA%B2%80%EC%A6%9D-%EA%B8%B0%EC%A4%80)으로 확인

미검증 항목:

## 확인
- [ ] 기존 개인 설정과 세션 유지
- [ ] 권한·설치·파일 변경에는 승인 절차 유지 ([SECURITY.md](https://github.com/leejongyoung/maru-workbench/blob/main/SECURITY.md))
- [ ] 새 파일을 [배치 규칙](https://github.com/leejongyoung/maru-workbench/blob/main/docs/architecture.md#%EB%B0%B0%EC%B9%98-%EA%B7%9C%EC%B9%99)에 맞는 폴더에 추가
- [ ] 사용자에게 보이는 변경을 CHANGELOG의 미배포 항목에 기록
- [ ] 비밀 값, 개인 경로, 보고서, 빌드 산출물 없음
