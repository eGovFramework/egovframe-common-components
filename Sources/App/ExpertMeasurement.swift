import Foundation

// A closed catalog. A passage supplies values, never expressions, commands or rule definitions.
struct ExpertMeasurement {
    let rule: ExpertRule
    let fields: [String]
    private let check: ([String], ExpertTarget) -> Bool?

    private init(_ id: String, _ title: String, _ expected: String, _ action: String, _ format: String,
                 check: @escaping ([String], ExpertTarget) -> Bool?) {
        rule = ExpertRule(id: id, title: title, expected: expected, action: action)
        fields = format.components(separatedBy: ",")
        self.check = check
    }

    var template: String { fields.map { "<\($0)>" }.joined(separator: ",") }

    func fact(_ value: Substring, target: ExpertTarget, date: Date, reference: ExpertReference) -> ExpertFact {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        let valid = parts.count == fields.count && parts.allSatisfy {
            !$0.isEmpty && $0.utf8.count <= 128 && $0.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)
            } && !["unknown", "null", "none", "n-a", "미확인", "-"].contains($0.lowercased())
        }
        let result = valid ? check(parts, target) : nil
        let state: ExpertState = result.map { $0 ? .pass : .fail } ?? .unknown
        // Store numeric evidence and the designated reviewer code, not the source passage.
        let observation: String
        if result == nil {
            observation = "측정 형식 또는 필수값 확인 필요 · \(template)"
        } else if rule.id == "reviewer" {
            observation = "확인 담당자 · " + parts[0] + " · " + state.rawValue
        } else {
            observation = zip(fields, parts).map { name, value in
                name + " " + (Self.number(value) != nil ? value : "원문 참조")
            }.joined(separator: " · ")
        }
        return ExpertFact(target: target, ruleID: rule.id, state: state, observed: observation, date: date, reference: reference)
    }

    private static func number(_ value: String) -> Int? {
        guard value.utf8.count <= 15, value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(value)
    }

    private static func numeric(_ id: String, _ title: String, _ expected: String, _ action: String, _ fields: String,
                                _ test: @escaping ([Int]) -> Bool) -> Self {
        Self(id, title, expected, action, fields) { parts, _ in
            let values = parts.compactMap(number)
            return values.count == parts.count ? test(values) : nil
        }
    }

    private static func day(_ text: String) -> Int? {
        guard text.count == 8, let n = number(text), n >= 10000101 else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        let date = DateComponents(calendar: calendar, year: n / 10000, month: n / 100 % 100, day: n % 100)
        return date.isValidDate ? n : nil
    }

    private static let reviewer = Self("reviewer", "담당자 확인", "자격 있는 담당자가 예외·안전 조건을 확인한 기록과 시각",
                                       "담당자 식별자와 실제 확인 시각을 별도 기록하세요. 최종 판단은 담당자에게 맡기세요.",
                                       "담당자코드,approved또는rejected") { values, _ in
        guard ["approved", "rejected"].contains(values[1]), values[0].count <= 40 else { return nil }
        return values[1] == "approved"
    }

    private static let catalogs = Dictionary(uniqueKeysWithValues: ExpertDomain.allCases.map { ($0, build($0)) })

    static func catalog(_ domain: ExpertDomain) -> [Self] { catalogs[domain] ?? [] }

    private static func build(_ domain: ExpertDomain) -> [Self] {
        switch domain {
        case .development:
            return [
                Self("ci", "필수 CI", "변경 SHA 일치, 필수 검사 전부 통과 및 생략 0건", "기준 브랜치의 필수 검사 목록과 해당 SHA의 CI 원문을 연결하세요.", "기준브랜치,CI변경SHA,필수수,통과수,생략수") { p, target in
                    guard [40, 64].contains(p[1].count), p[1].allSatisfy(\.isHexDigit), let total = number(p[2]), let passed = number(p[3]), let skipped = number(p[4]) else { return nil }
                    return p[1].lowercased() == target.commit && total > 0 && passed == total && skipped == 0
                },
                numeric("reviews", "모듈·리뷰", "전체 모듈의 버전·락 확인, 필수 승인 충족, 미해결 변경 요청 없음", "모듈별 락과 리뷰 원문에서 누락을 확인하세요.", "모듈수,버전락확인수,필수승인수,승인수,미해결수") {
                    $0[0] > 0 && $0[0] == $0[1] && $0[3] >= $0[2] && $0[4] == 0
                }
            ]
        case .video:
            return [
                numeric("timing", "자막 시간축", "큐 존재, 순서 오류·겹침 없음, 마지막 종료가 영상 길이 이내", "가변 프레임률을 반영한 원본 시간축으로 큐를 재검사하세요.", "영상ms,큐수,순서오류수,겹침수,마지막종료ms") {
                    $0[1] > 0 && $0[2] == 0 && $0[3] == 0 && $0[4] > 0 && $0[4] <= $0[0]
                },
                numeric("captions", "정답 자막 표본", "승인 표본 글자 오류율 5% 이하, 무음 오인·고유명사 오류 없음", "무음 및 고유명사 표본과 정답 자막을 대조하세요.", "정답글자수,삽입삭제치환수,무음표본수,오인수,고유명사수,오류수") {
                    $0[0] > 0 && $0[1] <= $0[0] / 20 && $0[2] > 0 && $0[3] == 0 && $0[4] > 0 && $0[5] == 0
                }
            ]
        case .image:
            return [
                numeric("pixels", "출력 크기·방향", "재개봉한 출력의 방향 보정 후 너비·높이와 알파 유무가 명세와 일치", "변환본을 다시 열고 방향을 적용한 뒤 픽셀 크기를 재세요.", "명세폭,명세높이,출력폭,출력높이,명세알파0또는1,출력알파0또는1") {
                    $0[0] > 0 && $0[1] > 0 && $0[0] == $0[2] && $0[1] == $0[3] && $0[4] <= 1 && $0[4] == $0[5]
                },
                Self("profile", "색 관리·위치 노출", "명세 ICC와 색 공간 일치, GPS 태그 없음", "출력 파일에 ICC를 포함하고 위치 태그를 제거한 뒤 다시 읽으세요.", "명세ICC,출력ICC,명세색공간,출력색공간,GPS태그수") { p, _ in
                    guard let gps = number(p[4]) else { return nil }
                    return p[0] == p[1] && p[2] == p[3] && gps == 0
                }
            ]
        case .embedded:
            return [
                reviewer,
                Self("board", "보드·전압·핀", "리비전·칩 일치, 데이터시트 전압 범위 내, 핀 충돌 없음", "보드 실크와 데이터시트 개정을 대조하세요. 실물 동작은 별도 시험이 필요합니다.", "명세리비전,실물리비전,명세칩,실물칩,사양서개정,최저mV,최고mV,공급mV,핀충돌수") { p, _ in
                    guard let low = number(p[5]), let high = number(p[6]), let supply = number(p[7]), let pins = number(p[8]) else { return nil }
                    return p[0] == p[1] && p[2] == p[3] && low > 0 && low <= supply && supply <= high && pins == 0
                },
                numeric("memory", "빌드·메모리", "빌드 종료 코드 0, RAM·Flash 사용량이 각각 예약 영역 제외 용량 이내", "링커 맵과 예약 영역을 다시 계산하세요. 보드에는 쓰지 않습니다.", "종료코드,RAM총B,예약B,사용B,Flash총B,예약B,사용B") {
                    $0[0] == 0 && $0[3] > 0 && $0[3] <= $0[1] - $0[2] && $0[6] > 0 && $0[6] <= $0[4] - $0[5]
                }
            ]
        case .reversing:
            return [
                Self("symbols", "슬라이스·심볼", "허가된 빌드의 OS·아키텍처 및 dSYM UUID 일치", "같은 빌드·슬라이스에서 생성한 dSYM과 대조하세요.", "빌드ID,대상OS,출력OS,대상아키텍처,출력아키텍처,출력UUID,dSYM_UUID") { p, _ in
                    guard let binary = UUID(uuidString: p[5]), let symbols = UUID(uuidString: p[6]) else { return nil }
                    return p[1] == p[2] && p[3] == p[4] && binary == symbols
                },
                numeric("abi", "공개 ABI·의존성", "모든 대상 슬라이스 확인, 미해결 공개 ABI·동적 의존성 불일치 없음", "공개 헤더와 의존성 버전을 확인하세요. 심볼 제거만으로 기능 삭제를 단정하지 마세요.", "대상슬라이스수,확인수,ABI불일치수,의존성불일치수") {
                    $0[0] > 0 && $0[0] == $0[1] && $0[2] == 0 && $0[3] == 0
                }
            ]
        case .legal:
            return [
                reviewer,
                Self("effective", "기준일 효력", "공포일 ≤ 시행일 ≤ 기준일 < 효력 종료일 (YYYYMMDD, 종료 미정은 open)", "공식 연혁·시행일과 부칙·경과 규정을 담당자가 재확인하세요.", "공포일,시행일,기준일,종료일") { p, target in
                    guard let issued = day(p[0]), let start = day(p[1]), let asOf = day(p[2]), let end = p[3] == "open" ? Int.max : day(p[3]) else { return nil }
                    if target.artifact == "edition", let selected = day(target.commit), asOf != selected { return false }
                    return issued <= start && start <= asOf && asOf < end
                },
                Self("citation", "원문 판본", "공식 원문(official)의 관할·법령 ID·조항·판본이 인용과 일치", "OCR·요약이 아닌 공식 원문 링크와 조·항·호·목을 확인하세요.", "원문유형,관할,인용관할,법령ID,인용ID,조항,인용조항,원문판본,인용판본") { p, _ in
                    p[0] == "official" && p[1] == p[2] && p[3] == p[4] && p[5] == p[6] && p[7] == p[8]
                }
            ]
        case .publicData:
            return [
                Self("dimensions", "결합 기준", "두 자료의 단위·코드북 판본·좌표계·기준 시점 일치", "단위를 환산하고 행정구역 코드와 좌표계를 동일 기준으로 맞추세요.", "단위A,단위B,코드북A,코드북B,좌표계A,좌표계B,기준시점A,기준시점B") { p, _ in
                    p[0] == p[1] && p[2] == p[3] && p[4] == p[5] && p[6] == p[7]
                },
                numeric("join", "일대일 결합 품질", "페이지 완전, 중복 키·결측·식별 위험 없음, 결합 전후 행 수 일치", "제공기관 원본의 페이지·고유 키·결측과 재배포 조건을 다시 확인하세요.", "전체페이지,수집페이지,중복키수,결측수,결합전행수,결합후행수,식별위험수") {
                    $0[0] > 0 && $0[0] == $0[1] && $0[2] == 0 && $0[3] == 0 && $0[4] > 0 && $0[4] == $0[5] && $0[6] == 0
                }
            ]
        case .release, .network, .model: return []
        }
    }
}
