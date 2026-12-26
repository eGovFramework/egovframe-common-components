import SwiftUI

struct MediaCraft {
    struct Frame: Identifiable {
        let id: Int
        let name: String
        let dimensions: String
    }
    struct TextLayer: Identifiable {
        let id: Int
        let text: String
        let visible: Bool
    }
    var frames = [Frame]()
    var textLayers = [TextLayer]()
    var compositions = [String]()
    var references = [String]()
    var summary = ""

    // FigCraft 0.8 accepts standalone document.json. Never flatten an image, history or branch archive.
    private static func design(_ source: ArtifactFile) throws -> (Data, Bool) {
        guard source.ext == "figcraft" else { throw MediaProject.invalid }
        if source.data.starts(with: [80, 75, 3, 4]) {
            var package = try MediaArchive(source.data)
            let simple = package.names.allSatisfy { $0 == "document.json" || $0 == "thumbnail.png" }
            return (try package.read("document.json"), simple)
        }
        return (source.data, true)
    }

    static func saveTextCopy(_ source: ArtifactFile, layer: TextLayer, text: String, visible: Bool, to target: URL) throws {
        let (data, simple) = try design(source)
        var design = try MediaProject.object(data)
        let key = String(layer.id)
        guard simple, design["format"] as? String == "figcraft", design["version"] as? Int == 1,
              (design["imageIndex"] as? [Any])?.isEmpty == true, text.utf8.count <= 64 << 10,
              var nodes = design["nodes"] as? [String: MediaProject.Object], var node = nodes[key],
              node["id"] as? Int == layer.id, node["type"] as? String == "text", node["characters"] as? String == layer.text,
              (node["runs"] as? [Any])?.isEmpty != false, (node["bound"] as? MediaProject.Object)?.isEmpty != false,
              (node["prop_refs"] as? MediaProject.Object)?.isEmpty != false,
              target.pathExtension.lowercased() == "figcraft" else {
            throw ArtifactError("단일 문서의 일반 문구만 수정합니다. 복합 문서는 FigCraft에서 사본을 편집하세요.")
        }
        node["characters"] = text
        node["visible"] = visible
        if node["name"] as? String == layer.text { node["name"] = text }
        nodes[key] = node
        design["nodes"] = nodes
        let result = try JSONSerialization.data(withJSONObject: design)
        guard result.count <= 12 << 20 else { throw MediaProject.invalid }
        try source.checkCurrent()
        try ArtifactFile.create(result, at: target)
    }

    init(_ source: ArtifactFile) throws {
        switch source.ext {
        case "figcraft":
            let (bytes, simple) = try Self.design(source)
            guard bytes.count <= 12 << 20 else { throw ArtifactError("프레임 목록 분석 한도를 넘었습니다.") }
            let document = try JSONDecoder().decode(Design.self, from: bytes)
            frames = document.nodes.values.compactMap { node in
                guard node.type == "frame" else { return nil }
                let dimensions = [node.width, node.height].compactMap { $0?.formatted() }.joined(separator: " × ")
                return Frame(id: node.id, name: node.name ?? "이름 없음", dimensions: dimensions)
            }.sorted { $0.id < $1.id }
            summary = "프레임 \(frames.count)개 · 전체 노드 \(document.nodes.count)개"
            if simple, document.version == 1, document.format == "figcraft", document.imageIndex?.isEmpty == true {
                textLayers = document.nodes.values.compactMap { node in
                    guard node.type == "text", let text = node.characters, node.runs?.isEmpty != false,
                          node.bound?.isEmpty != false, node.prop_refs?.isEmpty != false else { return nil }
                    return TextLayer(id: node.id, text: text, visible: node.visible ?? true)
                }.sorted { $0.id < $1.id }
            } else { summary += " · 자산·이력 또는 다른 판본의 편집은 외부 앱에서 진행하세요." }
        case "pcraft", "tcraft":
            var archive = try MediaArchive(source.data)
            if source.ext == "pcraft" {
                let manifest = try MediaProject.object(archive.read("manifest.json"))
                guard let doc = manifest["document"] as? MediaProject.Object, let layers = doc["layers"] as? [MediaProject.Object] else {
                    throw MediaProject.invalid
                }
                summary = "최상위 레이어 \(layers.count)개 · " + layers.prefix(12).compactMap { $0["name"] as? String }.joined(separator: ", ")
            } else {
                let project = try MediaProject.object(archive.read("project.json"))
                guard let sets = project["texture_sets"] as? [MediaProject.Object] else { throw MediaProject.invalid }
                summary = "텍스처 세트 \(sets.count)개 · " + sets.prefix(12).compactMap { $0["name"] as? String }.joined(separator: ", ")
                if let layers = project["layers"] as? MediaProject.Object { summary += " · 레이어 \(layers.count)개" }
            }
        case "ecproj":
            let root = try MediaProject.object(source.data)
            guard let items = root["items"] as? [String: MediaProject.Object], items.count <= 20_000 else { throw MediaProject.invalid }
            for item in items.values {
                guard let kind = item["kind"] as? MediaProject.Object else { continue }
                if kind["type"] as? String == "Comp", let name = item["name"] as? String { compositions.append(name) }
                if kind["type"] as? String == "Footage", let path = kind["path"] as? String, !path.isEmpty {
                    references.append(MediaProject.name(path))
                }
            }
            compositions.sort()
            summary = "컴포지션 \(compositions.count)개 · 연결 미디어 자동 로드 안 함"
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
                if code == "1" && !value.isEmpty && ["dwg", "dxf", "png", "jpg", "tif"].contains((value as NSString).pathExtension.lowercased()) {
                    references += 1
                    self.references.append(MediaProject.name(value))
                }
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
        struct Entry: Decodable {}
        struct Node: Decodable {
            let id: Int
            let type: String
            let name: String?
            let width: Double?
            let height: Double?
            let characters: String?
            let visible: Bool?
            let runs: [Entry]?
            let bound: [String: Entry]?
            let prop_refs: [String: Entry]?
        }
        let format: String?
        let version: Int?
        let imageIndex: [Entry]?
        let nodes: [String: Node]
    }
}

struct MediaCraftInspector: View {
    let source: ArtifactFile
    @Binding var selection: String
    let saveText: ((MediaCraft.TextLayer, String, Bool) -> Void)?
    @ViewState private var layer: MediaCraft.TextLayer?
    @ViewState private var draft = ""
    @ViewState private var visible = true
    @ViewState private var metadata: MediaCraft?
    @ViewState private var failure = ""

    var body: some View {
        VStack(alignment: .leading) {
            if let metadata {
                if !metadata.summary.isEmpty { Text(metadata.summary).font(.caption).textSelection(.enabled) }
                if !metadata.references.isEmpty { MediaReferenceCheck(names: metadata.references) }
                if !metadata.compositions.isEmpty {
                    Menu("컴포지션 선택") {
                        ForEach(metadata.compositions.indices, id: \.self) { i in
                            Button(metadata.compositions[i]) { selection = metadata.compositions[i] }
                        }
                    }.fixedSize()
                }
                if let saveText, !metadata.textLayers.isEmpty {
                    DisclosureGroup("문구·가시성 사본 수정") {
                        Menu("문구 레이어 선택") {
                            ForEach(metadata.textLayers) { item in
                                Button("#\(item.id) · \(item.text.prefix(42))") { layer = item; draft = item.text; visible = item.visible }
                            }
                        }
                        if let layer {
                            Text("원문 #\(layer.id) · \(layer.text)").font(.caption).lineLimit(3)
                            TextField("바꿀 문구", text: $draft, axis: .vertical)
                            Toggle("레이어 표시", isOn: $visible)
                            Button("새 FigCraft 사본 저장·비교…") { saveText(layer, draft, visible) }
                                .disabled(draft == layer.text && visible == layer.visible)
                            Text("단일 JSON 사본으로 저장합니다. 줄바꿈·정렬은 렌더 후 확인하세요.").font(.caption)
                        }
                    }
                }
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
            failure = ""; metadata = nil; layer = nil
            do {
                let details = try await Task.detached { [source] in try MediaCraft(source) }.value
                try Task.checkCancellation()
                metadata = details
            } catch { if !Task.isCancelled { failure = "원본 정보 미지원 · " + error.localizedDescription } }
        }
    }
}
