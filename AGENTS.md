CodeGraph로 호출부부터 찾고 변경한 Python 모듈과 Swift 화면만 검증한다. 릴리스는 패키지·업그레이드도 검사한다.
파일 위치는 docs/architecture.md의 배치 규칙을 따른다. Sources/CLI는 번들의 Contents/Resources로 그대로 복사되므로 배포할 파일만 두고 하위 폴더로 나누지 않는다. 루트의 build.sh와 앱 출력 위치는 설치본의 소스 업데이트가 사용하므로 옮기지 않는다.
Git 요약은 RTK, 긴 비민감 로그는 Context Mode로 필요한 구간만 검색한다. 정확한 판정은 원본으로 한다. QMD는 공개 도구 문서만 사용한다. 비공개 자료를 공유 색인이나 Contributor 모델에 보내지 않는다.
