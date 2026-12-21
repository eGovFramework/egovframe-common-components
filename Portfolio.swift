import SwiftUI
import AppKit

struct Inventory: Decodable {
    struct Project: Identifiable,Decodable {
        let id, group, name, path, branch: String
        let stack, notes: [String]
        let attention: Bool
        var url: URL { URL(fileURLWithPath:path,isDirectory:true) }
        var scope: String { ["personal":"개인","si":"SI","public":"공공기관"][group] ?? group }
    }
    let projects:[Project]
    let active:[String:String]
}

@MainActor final class Portfolio: ObservableObject {
    @Published var snapshot: Inventory?
    @Published var recent = UserDefaults.standard.stringArray(forKey:"recentProjects") ?? []
    static func updated(_ previous:[String],_ path:String)->[String] {
        Array(([path] + previous.filter{$0 != path}).prefix(3))
    }
    func record(_ path:String) {
        recent = Self.updated(recent,path)
        UserDefaults.standard.set(recent,forKey:"recentProjects")
    }
    @Published var search = ""
    @Published var scope = "all"
    @Published var selected = Set<String>()
    @Published var favorites = Set(UserDefaults.standard.stringArray(forKey:"favoriteProjects") ?? [])
    @Published var busy = false
    @Published var error = ""
    var matches:[Inventory.Project] {
        let rows = (snapshot?.projects ?? []).filter { item in
            let filter = scope == "all" || scope == item.group ||
                (scope == "star" && favorites.contains(item.id)) || (scope == "check" && item.attention)
            let text = ([item.name,item.branch]+item.stack).joined(separator:" ")
            return filter && (search.isEmpty || text.localizedCaseInsensitiveContains(search))
        }
        return rows.sorted { a,b in
            if favorites.contains(a.id) != favorites.contains(b.id) { return favorites.contains(a.id) }
            return a.id.localizedStandardCompare(b.id) == .orderedAscending
        }
    }
    func star(_ id:String) {
        if !favorites.insert(id).inserted { favorites.remove(id) }
        UserDefaults.standard.set(Array(favorites).sorted(),forKey:"favoriteProjects")
    }
    func refresh() {
        guard !busy else { return }
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                snapshot = try await Task.detached {
                    try JSONDecoder().decode(Inventory.self,from:Data(query("studio",["inventory"]).utf8))
                }.value
            } catch { self.error = error.localizedDescription; snapshot = nil }
        }
    }
}

struct PortfolioPanel: View {
    @ObservedObject var model:Portfolio
    let navigate:(Int,String?)->Void
    var body: some View {
        Section {
            HStack {
                Label("프로젝트 모음",systemImage:"square.grid.2x2").font(.title2.bold())
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("프로젝트 만들기",systemImage:"plus"){ navigate(15,nil) }
            }
            TextField("저장소, 브랜치 또는 기술 검색",text:$model.search).textFieldStyle(.roundedBorder)
            Picker("영역",selection:$model.scope) {
                Text("전체").tag("all")
                Text("즐겨찾기").tag("star")
                Text("개인").tag("personal")
                Text("SI").tag("si")
                Text("공공기관").tag("public")
                Text("버전 확인").tag("check")
            }.pickerStyle(.segmented).labelsHidden()
            if !model.error.isEmpty { Text(model.error).foregroundStyle(.orange) }
            Text("로컬 추적 브랜치 기준입니다. 원격 변경을 가져오지 않습니다.").foregroundStyle(.secondary)
        }
        let items = model.matches
        Section("표시된 프로젝트 "+String(items.count)+"개") {
            if items.isEmpty && !model.busy { Text("조건에 맞는 저장소가 없습니다. ~/Developer 아래 개인·SI·공공기관 폴더를 확인하세요.").foregroundStyle(.secondary) }
            ForEach(items) { item in
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Button { model.star(item.id) } label: {
                            Image(systemName:model.favorites.contains(item.id) ? "star.fill":"star")
                                .foregroundStyle(.orange)
                        }.buttonStyle(.plain).help("즐겨찾기 전환")
                        Text(item.name).font(.headline).lineLimit(1).help(item.path)
                        Text(item.scope).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if item.attention { Label("버전 확인",systemImage:"exclamationmark.circle").foregroundStyle(.orange) }
                    }
                    Label(item.branch,systemImage:"arrow.triangle.branch").font(.callout.monospaced())
                    if !item.stack.isEmpty { Text(item.stack.joined(separator:"  ·  ")).foregroundStyle(.teal) }
                    if !item.notes.isEmpty {
                        DisclosureGroup("환경 선언 "+String(item.notes.count)+"개",isExpanded:Binding(get:{model.selected.contains(item.id)},set:{ on in
                            if on { model.selected.insert(item.id) } else { model.selected.remove(item.id) }
                        })) {
                            ForEach(item.notes.indices,id:\.self) { i in Text(item.notes[i]).font(.caption.monospaced()).textSelection(.enabled) }
                        }
                    }
                    HStack {
                        Button("Finder"){ NSWorkspace.shared.selectFile(nil,inFileViewerRootedAtPath:item.path) }
                        Button("런타임"){ navigate(11,item.path) }
                        Button("개발 시작…"){ navigate(16,item.path) }.buttonStyle(.borderedProminent)
                        Menu("AX") {
                            if item.group=="personal" { Button("프로젝트 로컬 AI"){navigate(20,item.path)} }
                            Button("에이전트 실행") { navigate(21,item.path) }
                            Button("공급망 점검") { navigate(23,item.path) }
                            Button("지식 및 산출물") { navigate(24,item.path) }
                        }.fixedSize()
                        if item.stack.contains("Maven") || item.stack.contains("Gradle") { Button("Java 점검"){ navigate(12,item.path) } }
                        if item.stack.contains("Docker") || item.stack.contains("Compose") { Button("컨테이너"){ navigate(14,item.path) } }
                    }.buttonStyle(.bordered)
                }.padding(.vertical,6)
            }
        }
    }
}
