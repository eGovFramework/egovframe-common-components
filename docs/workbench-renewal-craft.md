# Storytold Craft 결과물 — 파일을 선택하면 바로 보기

[리뉴얼 계획](workbench-renewal-plan.md) · [디자인 시안](workbench-renewal-design.md) · [문서 작업대](workbench-renewal-documents.md)

**열어 봐야 할 것은 도구가 아니라 결과물이다.** 예를 들어 에이전트가 로고를 수정하면 해당 작업 아래에 수정된 그림을 띄운다. Space로 확대하고 이전 커밋과 비교한다. ‘VectorCraft로 편집’에서 고친 뒤 저장하면 같은 위치에서 갱신한다. 기획·코드·이미지·문서가 서로 다른 앱에 있어도 스프린트의 같은 결과물 이력에서 이어간다.

[Storytold 공개 저장소](https://github.com/storytold)와 `agent-workbench`의 `mcp/servers.json` 및 과제별 렌더 예제를 대조했다. **1차 5종은 연결 정의가 있는 후보, 2·3차는 공개 문서에서 확인한 제품을 기준으로 한 제안**이다. 지원 파일·내보내기·MCP·Mac 네이티브 실행 여부를 개별 판본에서 검증한 뒤 기능별로 열어야 한다. 제품 이름에서 확장자를 추측하지 않는다.

## 1. 어디서 볼 수 있나

- **프로젝트 → 결과물**: 파일/썸네일 보기, 변경된 결과만 보기, 유형·작업·커밋·만든 사람·검토 상태별 필터. 기존 ‘문서 및 산출물’과 같은 항목을 참조한다. 디자인은 이 화면의 전용 보기다.
- **워크트리·PR/MR**: 소스 차이 옆에서 이전/현재 렌더링을 비교한다. 이진 파일이라도 보이는 차이를 확인한다. 원격 파일 다운로드는 승인된 저장소·판본에 한정한다.
- **Herdr·OMP·스프린트**: 선택한 과제의 출력 파일과 제출본을 작업 기록에 연결한다. 중간 결과, 아직 만들고 있는 출력, 검토 대기, 확정본을 분리한다. 에이전트가 ‘완료’라고 말하는 것만으로 표시하지 않는다.
- **파일 열기·드래그 앤 드롭**: Git 밖의 파일과 사용자가 선택한 외장·네트워크 드라이브도 같은 뷰어로 연다. 디렉터리 전체 수집·지식 색인·원격 업로드는 하지 않는다.

## 2. 제품별 첫 화면과 편집 동선

| 순서·도구 | 확인할 입력·근거 | 앱 안에서 먼저 볼 결과 → 편집·전달 |
|---|---|---|
| 1 [FigCraft](https://github.com/storytold/figcraft) 0.8.0 | `.figcraft`, 프레임·레이어 | 프레임 썸네일 → 1:1 비교·속성 변경·원본 사본, PNG/SVG/PDF. `.fig`는 실험적 교환 |
| 1 [VectorCraft](https://github.com/storytold/vectorcraft) 0.14.0 | `.vectorcraft`, SVG | 아트보드·투명 배경 → 확대·경로/글꼴 경고, SVG·PNG·PDF |
| 1 [PhotoCraft](https://github.com/storytold/photocraft) 0.11.1 | `.pcraft`, PSD 등 지원 입력 | 합성 이미지 → 보정 전후·픽셀 확대·레이어 정보, PNG. 레이어 원본 별도 보존 |
| 1 [CADCraft](https://github.com/storytold/cadcraft) 0.10.0 | DXF, 지원하는 DWG 판본 | 도면 맞춤 → 레이어·치수·단위 확인, SVG/PNG/PDF. 빠진 외부 참조 경고 |
| 1 [EffectCraft](https://github.com/storytold/effectcraft) 0.13.0 | 컴포지션·타임라인 | 현재 프레임 PNG → 선택 구간 저해상도 재생 → 승인 후 MP4 또는 이미지 시퀀스 |
| 2 [WordCraft](https://github.com/storytold/wordcraft)·[PdfCraft](https://github.com/storytold/pdfcraft) | DOCX·PDF | 쪽 미리보기·검색·페이지 비교 → 외부 교정·붙임 연결. HWP/HWPX 지원으로 간주하지 않음 |
| 2 [GridCraft](https://github.com/storytold/gridcraft) | XLSX | 시트 탭·표 범위 → 인쇄 범위·값 비교, 문서 표로 연결. 미계산 수식 표시 |
| 2 [DeckCraft](https://github.com/storytold/deckcraft)·[DesignCraft](https://github.com/storytold/designcraft) | 발표 자료·PPTX, 페이지 레이아웃·IDML | 슬라이드/펼침면 목록 → 전체 화면 검토·교정용 PDF·그림 연결 |
| 2 [LightCraft](https://github.com/storytold/lightcraft) | RAW/DNG와 보정 정보 | 원본 대비 보정 화면 → 색·자르기 비교·전달용 JPEG. 카메라 원본 보존 |
| 3 [AniCraft](https://github.com/storytold/anicraft)·[FilmCraft](https://github.com/storytold/filmcraft) | `.anicraft` 또는 영상 편집 프로젝트와 연결 미디어 | 대표 프레임·누락 소스 → 구간 재생·타임코드 의견. 실제 렌더와 프록시 구분 |
| 3 [SoundCraft](https://github.com/storytold/soundcraft)·[LoopCraft](https://github.com/storytold/loopcraft) | 오디오 세션·렌더된 WAV | 파형·시간 → 구간 반복·트랙/믹스 비교. 자동 재생·플러그인 자동 실행 없음 |
| 3 [TextureCraft](https://github.com/storytold/texturecraft)·[MaterialCraft](https://github.com/storytold/materialcraft) | `.tcraft`, 재질 그래프와 텍스처 맵 | 표준 장면 PNG → 채널·조명 비교. 고해상도 GPU 렌더는 선택 실행 |

[FontCraft](https://github.com/storytold/fontcraft)는 누락 글꼴 진단과 라이선스 확인, [Craft Launcher](https://github.com/storytold/craft-launcher)는 설치 위치·열기 경로 후보로 본다. [StencilCraft](https://github.com/storytold/stencilcraft)는 초기 개발 상태이므로 실험 목록에 둔다. 장비 동작은 미리보기와 분리한다. [craft-skills](https://github.com/storytold/craft-skills)는 개발 지침 후보이며 설치 가능한 사용자 스킬 모음이라고 가정하지 않는다. 보조 라이브러리·서버·테스트 자료·가상화 관리 도구를 문서 편집기로 잘못 나열하지 않는다.

## 3. ‘바로 보기’를 성립시키는 처리 순서

1. **결과물 식별**: 선택한 프로젝트·작업 ID, 입력 파일 판본, 연결 자산·글꼴·도구 버전, 출력 파일·렌더 옵션·시간 구간을 한 결과물로 묶는다. 원본 옆에 같은 이름의 PNG가 있다고 최신 결과로 단정하지 않는다.
2. **빠른 표시**: 확인된 캐시·내장 썸네일·연결된 렌더 파일을 먼저 표시한다. 일반 이미지·PDF·영상은 macOS Image I/O·PDFKit·AVKit 또는 지원 Quick Look을 우선한다. 편집 앱을 띄우거나 MCP를 연결하지 않아도 표준 출력은 볼 수 있어야 한다. 최신 확인 전에는 ‘이전 미리보기’로 표시한다.
3. **필요할 때만 생성**: 지원하는 원본은 검증된 CLI로 사본을 별도 임시 공간에서 렌더한다. 보이는 프레임·첫 쪽·선택 구간을 먼저, 전체 출력은 요청 시에만 만든다. 긴 작업은 진행·취소를 제공한다. 문서가 지시한 임의 스크립트, 프로젝트의 `recipe.sh`, 외부 플러그인·URL은 미리보기 목적으로 실행하지 않는다. 격리가 안 되는 외부 원본은 안전한 기존 출력만 연다.
4. **저장 후 갱신**: 파일 교체·연속 저장을 묶어 한 번 처리하고 중간 파일은 건너뛴다. 직전 요청보다 늦게 끝난 렌더는 버린다. 경로가 바뀌거나 NAS가 끊기면 오래된 결과를 최신으로 바꾸지 않는다. 장시간 캐시는 사용자별 용량 제한과 전체 지우기를 제공한다.
5. **수정·인계**: 호환성이 확인된 제품에 ‘사본 편집’을 제공한다. MCP의 실행 앱 연결은 문서·범위·권한 확인 후 사용한다. 원본 덮어쓰기·외부 게시·Git 추가는 독립 승인이다. 제출본은 선택한 판본과 해시를 고정하고 이후 수정과 분리한다.
6. **실패 처리**: 렌더러 미설치·판본 불일치·미지원 코덱·글꼴 누락·손상·접근 거절을 나눠 보여 준다. ‘사용 가능한 출력 열기 / 해당 도구 준비 / 다른 뷰어 선택’으로 복구한다. 미리보기 실패를 빈 파일로 취급하지 않는다.

## 4. 인수 기준

- 각 제품에서 `기존 출력 보기 / 원본에서 생성 / 외부 앱 편집 / MCP 편집 / 내보내기`를 독립적으로 표시한다. 시험한 앱·CLI 버전, macOS·칩, 지원 형식과 제한을 남긴다. 1차 다섯 도구는 실제 예제 파일을 열고 저장 후 자동 갱신과 비교·복원을 각각 검증한다.
- 성능 목표는 기준 장비의 작은 로컬 예제에서 캐시 적중 시 첫 표시 p95 300ms 이하, 원본 렌더는 1초 안에 상태·취소 노출이다. 무거운 영상·3D·원격 볼륨의 완성 시각을 약속하지 않는다. 차가운 실행과 재방문을 나눠 기록한다.
- 연속 저장, 동일 이름의 다른 워크트리, 원본 교체, 외부 볼륨 분리, 손상 파일, 한글 파일명, 취소, 앱 재시작, 권한 회수 시 잘못된 결과 노출·원본 변경·외부 전송이 없어야 한다. 새 파일이 바뀌어도 승인했던 시안은 그 판본으로 남아야 한다.
