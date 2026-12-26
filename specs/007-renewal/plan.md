# 007 · 구현과 복구

[실행 순서](../../docs/workbench-renewal-complete.md#wb-implementation) · [작업별 인수 조건](tasks.md)

기존 WorkPage 경로와 프로젝트 식별자를 유지한다. 저장소 진단은 CLI가 근거와 해소 경로를 제공하고 SwiftUI가 선택·비교를 맡는다. 기존 사용자 데이터와 설치 소유권을 이전하기 전에 사본에서 읽기·복원부터 검증한다. 미지원 플랫폼이나 안정적인 복구가 불가능한 기능은 쓰기를 열지 않는다.
