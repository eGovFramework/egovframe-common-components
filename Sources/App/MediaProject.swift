import SwiftUI

// Project paths are labels only. Never resolve a reference relative to a project or an archive.
struct MediaProject {
    typealias Object = [String: Any]
    var sections = [MediaOffice.Section]()
    var references = [String]()
    let notice = "프로젝트 정보 · 재생하려면 출력 또는 프록시를 연결하세요. 연결 파일·플러그인은 읽지 않습니다."
    static let invalid = ArtifactError("지원하지 않는 프로젝트 구조·판본이거나 분석 한도 초과입니다. 기존 출력을 연결하세요.")

    static func object(_ data: Data) throws -> Object {
        guard data.count <= 12 << 20, let result = try JSONSerialization.jsonObject(with: data) as? Object else { throw invalid }
        return result
    }

    static func name(_ path: String) -> String {
        String(path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? "")
    }

    static func list(_ items: [Object]) -> String {
        items.enumerated().map { "\($0.offset + 1). " + ($0.element["name"] as? String ?? "이름 없음") }.joined(separator: "\n")
    }

    init(_ file: ArtifactFile) throws {
        let root: Object
        var package: MediaArchive?
        if file.ext == "scraftz" {
            var archive = try MediaArchive(file.data)
            let sessions = archive.names.filter { $0.lowercased().hasSuffix(".scraft") }
            guard sessions.count == 1, let name = sessions.first else { throw Self.invalid }
            root = try Self.object(archive.read(name))
            package = archive
        } else { root = try Self.object(file.data) }
        var paths = [String]()
        switch file.ext {
        case "anicraft":
            guard root["format"] as? String == "anicraft", let document = root["document"] as? Object,
                  let scenes = document["scenes"] as? [Object], !scenes.isEmpty, scenes.count <= 512 else { throw Self.invalid }
            let stage = document["stage"] as? Object
            let size = ["width", "height", "fps"].compactMap { (stage?[$0] as? NSNumber)?.stringValue }
            let dimensions = size.count == 3 ? "\(size[0]) × \(size[1]) · \(size[2]) fps\n" : ""
            for (index, scene) in scenes.enumerated() {
                guard let layers = (scene["timeline"] as? Object)?["layers"] as? [Object] else { throw Self.invalid }
                sections.append(.init(title: scene["name"] as? String ?? "장면 \(index + 1)",
                                      text: dimensions + "레이어 \(layers.count)개\n" + Self.list(layers)))
            }
        case "fcproj":
            guard root["format"] as? String == "filmcraft.project", let project = root["project"] as? Object,
                  let items = project["items"] as? [String: Object], items.count <= 20_000 else { throw Self.invalid }
            var sequences = [String]()
            for item in items.values {
                guard let kind = item["kind"] as? Object else { continue }
                if kind["Sequence"] != nil { sequences.append(item["name"] as? String ?? "이름 없음") }
                if let clip = kind["Media"] as? Object, let media = clip["media"] as? Object,
                   let path = (media["File"] as? Object)?["path"] as? String { paths.append(path) }
            }
            sections.append(.init(title: project["name"] as? String ?? "영상 프로젝트",
                                  text: "항목 \(items.count)개 · 시퀀스 \(sequences.count)개\n" + sequences.sorted().joined(separator: "\n")))
        case "scraft", "scraftz":
            guard let tracks = root["tracks"] as? [Object] else { throw Self.invalid }
            sections.append(.init(title: "트랙 \(tracks.count)개", text: Self.list(tracks)))
            paths = (root["sources"] as? [Object] ?? []).compactMap { $0["path"] as? String }
        case "loopproj":
            guard let channels = root["channels"] as? [Object], let tracks = root["tracks"] as? [Object] else { throw Self.invalid }
            sections.append(.init(title: "트랙 \(tracks.count)개", text: Self.list(tracks)))
            sections.append(.init(title: "채널 \(channels.count)개", text: Self.list(channels)))
            for channel in channels {
                guard let plugin = channel["plugin"] as? Object else { continue }
                if let sample = plugin["sample"] as? String { paths.append(sample) }
                if let samples = plugin["samples"] as? [String] { paths += samples }
            }
        default: throw Self.invalid
        }
        paths = Set(paths.filter { !$0.isEmpty }).sorted()
        guard paths.count <= 8192 else { throw Self.invalid }
        if !paths.isEmpty {
            references = paths.filter { package?.contains($0) != true }.map(Self.name)
            let label = package == nil ? "외부 참조" : "꾸러미에서 누락 \(references.count)개"
            let listing = paths.map { path in
                let state = package == nil ? "미확인" : package?.contains(path) == true ? "목록에 있음" : "누락"
                return "\(state) · \(Self.name(path))"
            }
            sections.append(.init(title: label, text: listing.joined(separator: "\n")))
        }
    }
}

struct MediaReferenceCheck: View {
    let names: [String]
    @ViewState private var message = ""
    @ViewState private var busy = false

    var body: some View {
        VStack(alignment: .leading) {
            Button("외부 참조 \(names.count)개 · 파일명 대조…") {
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = true
                panel.resolvesAliases = false
                guard panel.runModal() == .OK else { return }
                let files = panel.urls
                busy = true
                Task { @MainActor in
                    defer { busy = false }
                    do { message = try await Task.detached { [names] in try Self.compare(names, with: files) }.value }
                    catch { message = error.localizedDescription }
                }
            }.disabled(busy)
            if !message.isEmpty { Text(message).lineLimit(3).help(message) }
        }.font(.caption)
    }

    nonisolated static func compare(_ names: [String], with files: [URL]) throws -> String {
        var selected = [String: Int]()
        for file in files {
            _ = try ArtifactFile.revision(file)
            selected[file.lastPathComponent, default: 0] += 1
        }
        let counts = Dictionary(names.lazy.map { ($0, 1) }, uniquingKeysWith: +)
        let missing = names.filter { selected[$0] != 1 || counts[$0] != 1 }
        return "선택에서 누락·동명 \(missing.count)개 · 내용 일치 미확인 " + missing.prefix(12).joined(separator: ", ")
    }
}
