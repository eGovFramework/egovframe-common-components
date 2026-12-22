import SwiftUI
import AppKit

struct EnvironmentCheck: Decodable {
    struct Item: Decodable, Identifiable {
        let id, category, state, detail: String
        let label: String?
        let required: Bool
        let conditional: Bool?
        var section: String { conditional == true ? "조건부 필수" : (required ? "필수 항목" : "선택 항목") }
        var status: String {
            if conditional == true && !required { return "해당 없음" }
            return ["ready":"확인","missing":"누락","different":"기준 차이","unknown":"미확인","unconfigured":"미구성"][state] ?? "미확인"
        }
    }
    let rows: [Item]
    let settings: [ScopeSetting]?
    let source, profile, revision, token: String
    let saved, previous: String?
    let notice: String?
    let probed: Bool?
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
    @Published var configuring: EnvironmentCheck.Item?
    @Published var scope = false
    @Published var library = false
    @Published var saved: URL?
    func load(_ key:String? = nil,export:Bool = false,probe:Bool = false) {
        guard !busy else { return }
        if let key { profile = key; saved = nil; issuesOnly = false }
        var args = [profile]
        if profile == "llm" && (probe || export) { args.append("probe") }
        if export,let report { args += ["export",report.token] }
        let request = args
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                let result = try await Self.read(request)
                if let path = result.saved { saved = URL(fileURLWithPath:path) }
                report = result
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
        Section("환경 기준") {
            Picker("비교 기준",selection:Binding(get:{model.profile},set:{model.load($0)})) {
                Text("개발환경").tag("personal")
                Text("실행환경").tag("si")
                Text("운영환경").tag("public")
                Text("로컬 LLM 환경").tag("llm")
            }.pickerStyle(.segmented).labelsHidden()
            if model.busy { ProgressView().controlSize(.small) }
            if !model.error.isEmpty { Text(model.error).foregroundStyle(.orange).textSelection(.enabled) }
            if model.profile == "llm" {
                Text("Brain 서버 기준입니다. 이 Mac의 설치 여부와 무관합니다. 개인 네트워크 프로필에서 기존 SSH 연결로 도구·모델과 서비스 상태만 읽습니다.").foregroundStyle(.secondary)
                HStack {
                    Button("Brain 서버 점검",systemImage:"server.rack") { model.load(probe:true) }
                    Button("모델·LoRA 보관함…",systemImage:"externaldrive") { model.library = true }
                }
            } else {
                Text(["personal":"eGovFrame 5.0 개발 도구 · 구현, 단위 테스트와 빌드",
                      "si":"eGovFrame 5.0 웹 MVC 예제 기준 · 로컬 라이브러리는 실제 배포 상태와 다를 수 있습니다.",
                      "public":"모니터링·소통·백업·보안 기능을 확인합니다. 서버는 자동 조회하지 않습니다."][model.profile] ?? "")
                if let data = model.report, data.profile == model.profile, data.settings != nil {
                    Button("적용 범위·제품 선택…",systemImage:"slider.horizontal.3") { model.scope = true }
                }
            }
        }.disabled(model.busy)
        .sheet(isPresented:$model.library) { ModelLibrarySheet() }
        .sheet(isPresented:$model.scope) {
            if let data = model.report, let settings = data.settings {
                EnvironmentScope(profile:data.profile,settings:settings) { report in
                    model.report = report
                    model.saved = nil
                    model.error = ""
                }
            }
        }
        .sheet(item:$model.configuring) { row in
            OperationsSheet(category:row.id) { model.load() }
        }
        if let data = model.report, data.profile==model.profile {
            if let notice = data.notice { Text(notice).foregroundStyle(.orange).textSelection(.enabled) }
            Section {
                HStack(spacing:18) {
                    ZStack {
                        Circle().stroke(.secondary.opacity(0.15),lineWidth:7)
                        Circle().trim(from:0,to:CGFloat(data.ready)/CGFloat(max(data.required.count,1)))
                            .stroke(jade,style:StrokeStyle(lineWidth:7,lineCap:.round)).rotationEffect(.degrees(-90))
                        Text(String(data.ready)+"/"+String(data.required.count)).bold().monospacedDigit()
                    }.frame(width:76,height:76).padding(6)
                    VStack(alignment:.leading,spacing:5) {
                        Text(data.probed == false ? "Brain 서버 미확인" : (data.ready==data.required.count ? "필수 항목 모두 확인" : "필수 항목 "+String(data.required.count-data.ready)+"개 점검 필요")).font(.title3.bold())
                        Text((data.source=="dotfiles" ? "chezmoi-dotfiles":"앱 내장 기준 포함")+" · "+data.revision).font(.caption.monospaced())
                        Text(data.profile == "llm" ? "Tailscale은 선택 항목이지만 기존 접속 경로에 따라 필요할 수 있습니다." : "기관 승인과 보안 적합성은 별도 확인이 필요합니다.").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("점검표 저장…",systemImage:"square.and.arrow.down") { model.confirm = true }.buttonStyle(.borderedProminent).tint(jade).disabled(data.probed == false)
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
                Text((data.profile == "llm" ? "SSH로 Brain 상태를 다시 확인합니다. " : "")+"프로필, 기준 식별자, 도구명과 판정만 저장합니다. 파일은 외부에 전송하지 않습니다.")
            }
            if data.probed != false { Section("이전 점검표와 비교") {
                Text(data.previous ?? "이 프로필에 저장한 점검표가 없습니다.").foregroundStyle(.secondary)
                if data.previous != nil && data.changes.isEmpty { Text("변경 없음") }
                ForEach(data.changes,id:\.self) { Text($0) }
            } }
            ForEach(["필수 항목","조건부 필수","선택 항목"],id:\.self) { section in
                let rows = data.rows.filter { row in
                    row.section == section && (!model.issuesOnly || (row.state != "ready" && (row.required || row.state != "unconfigured")))
                }
                if !rows.isEmpty {
                    Section(section) {
                        ForEach(rows) { row in
                            HStack {
                                if row.state=="unconfigured" && !row.required {
                                    Image(systemName:"circle.dashed").foregroundStyle(.secondary)
                                } else {
                                    Image(systemName:row.state=="ready" ? "checkmark.circle.fill":"exclamationmark.circle")
                                        .foregroundStyle(row.state=="ready" ? jade:Color.orange)
                                }
                                VStack(alignment:.leading) {
                                    Text(row.label ?? row.id).font(.headline)
                                    Text(row.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                                }
                                Spacer()
                                Text(row.status)
                                if row.category == "environment" && ["monitor","notify"].contains(row.id) {
                                    Button("구성…") { model.configuring = row }
                                        .accessibilityLabel((row.label ?? row.id)+" 구성").disabled(model.busy)
                                } else if row.category == "environment" && ["muse","dots","duet"].contains(row.id) {
                                    Button("연동") { navigate(28,row.id) }
                                } else if row.state != "ready" && row.category != "environment" {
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
