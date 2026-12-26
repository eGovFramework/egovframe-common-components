import SwiftUI

struct MediaCraft {
    struct Frame: Identifiable {
        let id: Int
        let name: String
        let dimensions: String
    }
    var frames = [Frame]()
    var summary = ""

    init(_ source: ArtifactFile) throws {
        switch source.ext {
        case "figcraft":
            let bytes: Data
            if source.data.starts(with: [80, 75, 3, 4]) {
                var package = try MediaArchive(source.data)
                bytes = try package.read("document.json")
            } else { bytes = source.data }
            guard bytes.count <= 12 << 20 else { throw ArtifactError("프레임 목록 분석 한도를 넘었습니다.") }
            let document = try JSONDecoder().decode(Design.self, from: bytes)
            frames = document.nodes.values.compactMap { node in
                guard node.type == "frame" else { return nil }
                let dimensions = [node.width, node.height].compactMap { $0?.formatted() }.joined(separator: " × ")
                return Frame(id: node.id, name: node.name ?? "이름 없음", dimensions: dimensions)
            }.sorted { $0.id < $1.id }
            summary = "프레임 \(frames.count)개 · 전체 노드 \(document.nodes.count)개"
        case "dxf":
            guard source.data.count <= 8 << 20, let text = String(data: source.data, encoding: .utf8), !text.contains("\0") else {
                throw ArtifactError("UTF-8 텍스트 DXF만 도면 정보를 표시합니다.")
            }
            var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).makeIterator()
            var layers = Set<String>(), dimensions = 0, references = 0, units = "지정 없음", unitCode = false
            while let raw = lines.next(), let content = lines.next() {
                let code = raw.trimmingCharacters(in: .whitespaces), value = content.trimmingCharacters(in: .whitespaces)
                if unitCode && code == "70" {
                    units = ["0": "단위 없음", "1": "in", "2": "ft", "4": "mm", "5": "cm", "6": "m", "7": "km"][value] ?? "코드 \(value)"
                }
                unitCode = code == "9" && value == "$INSUNITS"
                if code == "8" { layers.insert(value) }
                if code == "0" && value == "DIMENSION" { dimensions += 1 }
                if code == "1" && !value.isEmpty && ["dwg", "dxf", "png", "jpg", "tif"].contains((value as NSString).pathExtension.lowercased()) { references += 1 }
            }
            summary = "단위 \(units) · 치수 \(dimensions)개 · 사용 레이어 \(layers.count)개: " + layers.sorted().prefix(12).joined(separator: ", ")
            if references > 0 { summary += " · 외부 참조 후보 \(references)개는 읽지 않았습니다." }
        case "svg":
            let text = String(decoding: source.data.prefix(1 << 20), as: UTF8.self)
            var warnings = [String]()
            if text.contains("<text") || text.contains("font-family") { warnings.append("글꼴 대체 가능 · 윤곽선 변환 확인") }
            if text.contains("href=") || text.contains("url(") { warnings.append("참조 경로 확인 · 외부 자산 제외") }
            if text.contains("<script") { warnings.append("스크립트 포함 · 실행하지 않음") }
            if !warnings.isEmpty { summary = "SVG 앞부분 · " + warnings.joined(separator: " · ") }
        case "psd":
            let bytes = source.data
            guard bytes.count >= 26 else { throw ArtifactError("PSD 헤더 손상") }
            func number(_ index: Int, _ size: Int) throws -> Int {
                guard index + size <= bytes.count else { throw ArtifactError("PSD 레이어 정보 손상") }
                return bytes[index..<(index + size)].reduce(0) { ($0 << 8) | Int($1) }
            }
            summary = try "채널 \(number(12, 2))개 · \(number(22, 2))비트"
            if try number(4, 2) == 1 {
                var offset = 26
                for _ in 0..<2 { offset += try 4 + number(offset, 4) }
                if try number(offset, 4) >= 6, try number(offset + 4, 4) >= 2 {
                    let count = try number(offset + 8, 2)
                    summary += " · 기본 레이어 \(abs(Int(Int16(truncatingIfNeeded: count))))개"
                }
            }
        default: break
        }
    }

    private struct Design: Decodable {
        struct Node: Decodable {
            let id: Int
            let type: String
            let name: String?
            let width: Double?
            let height: Double?
        }
        let nodes: [String: Node]
    }
}

struct MediaCraftInspector: View {
    let source: ArtifactFile
    @Binding var selection: String
    @ViewState private var metadata: MediaCraft?
    @ViewState private var failure = ""

    var body: some View {
        VStack(alignment: .leading) {
            if let metadata {
                if !metadata.summary.isEmpty { Text(metadata.summary).font(.caption).textSelection(.enabled) }
                if !metadata.frames.isEmpty {
                    Menu("프레임 선택") {
                        ForEach(metadata.frames) { frame in
                            Button("\(frame.name) · \(frame.dimensions) (#\(frame.id))") { selection = String(frame.id) }
                        }
                    }.fixedSize()
                }
            }
            if !failure.isEmpty { Text(failure).font(.caption).foregroundStyle(.orange) }
        }
        .task(id: source.digest) {
            failure = ""; metadata = nil
            do {
                let details = try await Task.detached { [source] in try MediaCraft(source) }.value
                try Task.checkCancellation()
                metadata = details
            } catch { if !Task.isCancelled { failure = "원본 정보 미지원 · " + error.localizedDescription } }
        }
    }
}
