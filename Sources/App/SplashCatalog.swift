import Foundation
import RegexBuilder
import SwiftUI

struct SplashModel: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let memoryGB: Int
    let sizeGB: Int

    static func load() throws -> [SplashModel] {
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let path = prefix + "/opt/splash/libexec/install/suggested-models.tsv"
            guard FileManager.default.fileExists(atPath: path) else { continue }
            return try parse(String(contentsOfFile: path, encoding: .utf8))
        }
        throw SprintIssue("Homebrew로 설치한 Splash의 추천 모델 목록을 찾을 수 없습니다.")
    }

    static func parse(_ tsv: String) throws -> [SplashModel] {
        // Splash accepts owner/repository and an optional GGUF quantization suffix.
        let token = #/[A-Za-z0-9](?:[A-Za-z0-9_-]{0,94}[A-Za-z0-9])?/#
        let modelID = Regex {
            token
            "/"
            #/[A-Za-z0-9](?:[A-Za-z0-9._-]{0,94}[A-Za-z0-9])?/#
            Optionally { ":"; token }
        }
        var models: [SplashModel] = []
        var ids: Set<String> = []
        for row in tsv.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }) where !row.hasPrefix("#") {
            let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 5,
                  fields[0].utf8.allSatisfy({ $0 < 128 }),
                  fields[0].wholeMatch(of: modelID) != nil,
                  !fields[0].contains(".."), !fields[0].contains("--"), !fields[0].contains(".git"),
                  fields[1].wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9 ._+-]*/#) != nil,
                  let memory = Int(fields[2]), memory > 0,
                  let size = Int(fields[3]), size > 0 else {
                throw SprintIssue("Splash 추천 모델 목록의 형식이 올바르지 않습니다.")
            }
            let id = String(fields[0])
            guard ids.insert(id).inserted else { throw SprintIssue("Splash 추천 모델 ID가 중복되었습니다.") }
            models.append(SplashModel(id: id, name: String(fields[1]), memoryGB: memory, sizeGB: size))
        }
        guard !models.isEmpty else { throw SprintIssue("Splash 추천 모델 목록이 비어 있습니다.") }
        return models
    }

    static func filtered(_ models: [SplashModel], query: String, memoryGB: Int?) -> [SplashModel] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return models.filter { model in
            if let memoryGB, model.memoryGB > memoryGB { return false }
            return text.isEmpty || model.name.localizedCaseInsensitiveContains(text) || model.id.localizedCaseInsensitiveContains(text)
        }
    }
}

struct SplashCatalogView: View {
    let disabled: Bool
    let select: (SplashModel) -> Void
    let offline: (SplashModel) -> Void
    @ViewState private var models: [SplashModel] = []
    @ViewState private var failure = ""
    @ViewState private var query = ""
    @ViewState private var fitsMemory = true
    @ViewState private var selectedID = ""

    private func reload() {
        do {
            models = try SplashModel.load()
            failure = ""
        } catch {
            models = []
            failure = error.localizedDescription
        }
    }

    var body: some View {
        Section("Splash 추천 모델") {
            if !failure.isEmpty {
                HStack {
                    WBNotice(failure, symbol: "exclamationmark.triangle")
                    Button("다시 읽기", action: reload)
                }
            } else {
                let memory = Int(ProcessInfo.processInfo.physicalMemory >> 30)
                let matches = SplashModel.filtered(models, query: query, memoryGB: fitsMemory ? memory : nil)
                HStack {
                    TextField("모델 이름 또는 ID 검색", text: $query).textFieldStyle(.roundedBorder)
                    Toggle("이 Mac의 메모리(\(memory) GB) 이내", isOn: $fitsMemory).toggleStyle(.checkbox)
                }
                if let selected = matches.first(where: { $0.id == selectedID }) ?? matches.first {
                    HStack {
                        Picker("모델", selection: Binding(get: { selected.id }, set: { selectedID = $0 })) {
                            ForEach(matches) { model in Text(model.id).tag(model.id) }
                        }.labelsHidden()
                        Button("오프라인 실행") { offline(selected) }.disabled(disabled)
                        Button("다운로드 후 실행…", systemImage: "arrow.down.circle") { select(selected) }
                            .disabled(disabled)
                    }
                    Text("\(selected.name) · 권장 메모리 \(selected.memoryGB) GB 이상 · 다운로드 약 \(selected.sizeGB) GB")
                        .font(.caption).foregroundStyle(selected.memoryGB > memory ? Color.orange : Color.secondary)
                } else if !models.isEmpty {
                    Text("조건에 맞는 모델이 없습니다. 검색어나 메모리 필터를 변경하세요.").foregroundStyle(.secondary)
                }
            }
        }.onAppear(perform: reload)
    }
}
