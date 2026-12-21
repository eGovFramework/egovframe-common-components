import SwiftUI
import AppKit

struct EnvironmentCheck: Decodable {
    struct Item: Decodable, Identifiable {
        let id, category, state, detail: String
        let required: Bool
        var status: String {
            ["ready":"확인","missing":"누락","different":"버전 차이","unknown":"미확인"][state] ?? "미확인"
        }
    }
    let rows: [Item]
    let source, profile, revision, token: String
    let saved, previous: String?
    let changes: [String]
    var required: [Item] { rows.filter{$0.required} }
    var ready: Int { required.filter{$0.state=="ready"}.count }
}

@MainActor final class Standards: ObservableObject {
    @Published var profile = "personal"
    @Published var report: EnvironmentCheck?
    @Published var error = ""
    @Published var busy = false
    @Published var confirm = false
    @Published var issuesOnly = false
    @Published var saved: URL?
    func load(_ key:String? = nil,export:Bool = false) {
        guard !busy else { return }
        if let key { profile = key; saved = nil }
        var args = [profile]
        if export,let report { args += ["export",report.token] }
        let request = args
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                let result = try await Self.read(request)
                if let path = result.saved {
                    saved = URL(fileURLWithPath:path)
                    report = try await Self.read([profile])
                } else { report = result }
            } catch { self.error = error.localizedDescription; report = nil }
        }
    }
    nonisolated static func read(_ args:[String]) async throws -> EnvironmentCheck {
        try JSONDecoder().decode(EnvironmentCheck.self,from:Data(query("baseline",args).utf8))
    }
}

struct StandardsPanel: View {
    @ObservedObject var model: Standards
    let navigate: (Int,String)->Void
    let jade = Color(red:0.12,green:0.49,blue:0.45)
    var body: some View {
        Section("개발 환경 기준") {
            Picker("비교 기준",selection:Binding(get:{model.profile},set:{model.load($0)})) {
                Text("개인").tag("personal")
                Text("SI 프로젝트").tag("si")
                Text("공공기관").tag("public")
            }.pickerStyle(.segmented).labelsHidden()
            if model.busy { ProgressView().controlSize(.small) }
            if !model.error.isEmpty { Text(model.error).foregroundStyle(.orange).textSelection(.enabled) }
            Text("도구 설치 상태와 홈 버전을 확인합니다. 네트워크 정책은 유지됩니다.").foregroundStyle(.secondary)
        }.disabled(model.busy)
        if let data = model.report, data.profile==model.profile {
            Section {
                HStack(spacing:18) {
                    ZStack {
                        Circle().stroke(.secondary.opacity(0.15),lineWidth:7)
                        Circle().trim(from:0,to:CGFloat(data.ready)/CGFloat(max(data.required.count,1)))
                            .stroke(jade,style:StrokeStyle(lineWidth:7,lineCap:.round)).rotationEffect(.degrees(-90))
                        Text(String(data.ready)+"/"+String(data.required.count)).bold().monospacedDigit()
                    }.frame(width:76,height:76).padding(6)
                    VStack(alignment:.leading,spacing:5) {
                        Text(data.ready==data.required.count ? "필수 항목 모두 확인" : "필수 항목 "+String(data.required.count-data.ready)+"개 점검 필요").font(.title3.bold())
                        Text((data.source=="dotfiles" ? "chezmoi-dotfiles":"앱 내장 기준 포함")+" · "+data.revision).font(.caption.monospaced())
                        Text("기관 승인과 보안 적합성은 별도 확인이 필요합니다.").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("점검표 저장…",systemImage:"square.and.arrow.down") { model.confirm = true }.buttonStyle(.borderedProminent).tint(jade)
                    if let url = model.saved {
                        Button("파일 보기"){ NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Spacer()
                    Toggle("확인 필요만",isOn:$model.issuesOnly).toggleStyle(.checkbox)
                }
            }.disabled(model.busy)
            .confirmationDialog("이 Mac에 JSON 점검표를 저장할까요?",isPresented:$model.confirm,titleVisibility:.visible) {
                Button("점검표 저장") { model.load(export:true) }
                Button("취소",role:.cancel) {}
            } message: {
                Text("프로필, 기준 식별자, 도구명과 판정만 저장합니다. 파일은 외부에 전송하지 않습니다.")
            }
            Section("이전 점검표와 비교") {
                Text(data.previous ?? "이 프로필에 저장한 점검표가 없습니다.").foregroundStyle(.secondary)
                if data.previous != nil && data.changes.isEmpty { Text("변경 없음") }
                ForEach(data.changes,id:\.self) { Text($0) }
            }
            ForEach([true,false],id:\.self) { required in
                let rows = data.rows.filter{$0.required==required && (!model.issuesOnly || $0.state != "ready")}
                if !rows.isEmpty {
                    Section(required ? "필수 항목":"선택 항목") {
                        ForEach(rows) { row in
                            HStack {
                                Image(systemName:row.state=="ready" ? "checkmark.circle.fill":"exclamationmark.circle")
                                    .foregroundStyle(row.state=="ready" ? jade:Color.orange)
                                VStack(alignment:.leading) {
                                    Text(row.id).font(.headline)
                                    Text(row.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(row.status)
                                if row.state != "ready" {
                                    Button("관리") { navigate(row.category=="runtime" ? 11:10,data.profile) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
