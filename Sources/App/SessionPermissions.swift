import SwiftUI

struct SessionPermissions: View {
    private struct Report: Decodable {
        struct Project: Decodable, Identifiable { let id, label, path, mode:String }
        let defaultMode,issue:String
        let predictions:Bool
        let projects:[Project]
        var inheritedCount: Int { projects.reduce(0) { $0 + ($1.mode == "inherit" ? 1 : 0) } }
    }
    private struct Change { let id, label, mode:String }
    private static let choices = ["full","develop","read","ask"]
    private static let titles = ["full":"전체 허용","develop":"개발 권한","read":"읽기 전용","ask":"직접 승인","inherit":"기본값 사용"]
    private static func consequence(_ mode: String) -> String {
        switch mode {
        case "full": "모바일에서도 파일 삭제와 셸 명령을 별도 확인 없이 실행할 수 있습니다."
        case "develop": "작업공간 편집을 허용합니다. 실행기에 따라 셸 명령이나 외부 경로 접근은 확인을 요청할 수 있습니다."
        case "read": "파일 조회와 검색 중심입니다. Codex는 읽기 전용 샌드박스를 사용합니다."
        case "ask": "도구의 기본 확인 절차를 사용합니다. 승인 요청은 Mac에서 확인하세요."
        default: "새 세션에 기본 권한을 적용합니다."
        }
    }

    private func scope(_ mode: String, title: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            WBIcon(mode == "full" ? "exclamationmark.triangle.fill" : "lock.shield",
                   tint: mode == "full" ? .orange : .indigo)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(Self.consequence(mode)).font(.callout)
                    .foregroundStyle(mode == "full" ? Color.primary : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }
    @ViewState private var report:Report?
    @ViewState private var selection=""
    @ViewState private var pending:Change?
    @ViewState private var confirmPredictions=false
    @ViewState private var busy=false
    @ViewState private var issue=""
    @ViewState private var stale = false
    @ViewState private var saved = ""
    let initialPath:String?
    let refresh:Int

    private func load(_ args:[String]) async {
        guard !busy else {return}
        busy=true
        saved = ""
        defer {busy=false}
        do {
            let result = try await Task.detached {
                try JSONDecoder().decode(Report.self,from:queryData("session-permissions",args))
            }.value
            if !result.projects.contains(where:{$0.id==selection}) {
                selection = result.projects.first(where:{$0.path==initialPath})?.id ?? ""
            }
            report=result
            stale=false
            issue=result.issue
            switch args.first {
            case "set":
                let target = result.projects.first { $0.id == args[1] }?.label ?? "기본 권한"
                saved = "\(target) · \(Self.titles[args[2]]!) 저장됨"
            case "predictions": saved = result.predictions ? "다음 요청 추천 켜짐" : "다음 요청 추천 꺼짐"
            default: break
            }
        } catch {
            stale = true
            issue=error.localizedDescription
        }
    }
    private func picker(_ key:String,_ label:String,_ current:String)->some View {
        Picker(key=="default" ? "기본 권한":"프로젝트 권한",selection:Binding(get:{current},set:{mode in
            if mode != current { pending=Change(id:key,label:label,mode:mode) }
        })) {
            if key != "default", let report {
                Text("기본값 사용 · \(Self.titles[report.defaultMode]!)").tag("inherit")
            }
            ForEach(Self.choices,id:\.self){mode in Text(Self.titles[mode]!).tag(mode)}
        }
    }
    private func confirmation(_ change: Change) -> String {
        let effective = change.mode == "inherit" ? (report?.defaultMode ?? change.mode) : change.mode
        let inherited = change.mode == "inherit" ? " · " + Self.titles[effective]! : ""
        let title = Self.titles[change.mode]!
        let impact: String
        if change.id == "default" {
            let count = report?.inheritedCount ?? 0
            impact = "기본값을 사용하는 프로젝트 \(count)개와 새 프로젝트에 적용합니다. 별도로 지정한 권한은 유지합니다."
        } else {
            impact = report?.projects.first { $0.id == change.id }?.path ?? ""
        }
        return "\(change.label) → \(title)\(inherited)\n\(impact)\n\(Self.consequence(effective))\n이미 열린 세션에는 적용되지 않습니다."
    }

    private var defaultsSection: some View {
        Section {
            if let report {
                let assigned = report.projects.count - report.inheritedCount
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 124))], alignment: .leading, spacing: 12) {
                    WBMetric("기본 권한", value: Self.titles[report.defaultMode]!, symbol: "lock.shield",
                             tint: report.defaultMode == "full" ? .orange : .indigo)
                    WBMetric("기본값 사용", value: "\(report.projects.count - assigned)개", symbol: "folder")
                    WBMetric("프로젝트 지정", value: "\(assigned)개", symbol: "folder.badge.gearshape")
                }
                picker("default","기본 권한",report.defaultMode).disabled(stale)
                WBNotice(Self.consequence(report.defaultMode), symbol: report.defaultMode == "full" ? "exclamationmark.triangle" : "info.circle",
                         tint: report.defaultMode == "full" ? .orange : .secondary)
            }
            if busy && report == nil { WBLoading("권한 확인 중…") }
            else if busy { WBInlineProgress("권한 갱신 중…") }
            if !issue.isEmpty {
                WBRecovery(title: stale && report != nil ? "갱신 실패 · 이전 설정입니다" : "세션 권한 확인 필요", detail: issue) {
                    Task { await load(["status"]) }
                }
            }
            if !saved.isEmpty { WBNotice(saved, symbol: "checkmark.circle", tint: .teal) }
            WBNotice("이미 열린 세션은 권한이 바뀌지 않습니다. 권한을 낮출 때는 기존 세션도 종료하세요.", symbol: "exclamationmark.circle", tint: .orange)
            DisclosureGroup("권한별 차이 보기") {
                ForEach(Self.choices, id: \.self) { mode in scope(mode, title: Self.titles[mode]!) }
            }
        } header: {
            WBSectionTitle("Mac 및 모바일 · 새 세션", symbol: "lock.shield")
        } footer: {
            Text("OMP·Claude·Codex는 선택한 권한을 적용합니다. Antigravity·Copilot·Muse CLI는 직접 승인에서만 시작할 수 있으며 각 도구의 기존 허용 설정도 적용됩니다. 다른 권한은 OMP 모델을 이용하세요.")
        }
        .disabled(busy).task(id:refresh){await load(["status"])}
        .onChange(of: initialPath) { _, path in
            selection = report?.projects.first { $0.path == path }?.id ?? ""
        }
        .confirmationDialog("세션 권한을 변경할까요?",isPresented:Binding(get:{pending != nil},set:{if !$0 {pending=nil}}),titleVisibility:.visible,presenting:pending){change in
            Button("저장"){Task {await load(["set",change.id,change.mode])}}
        } message:{change in
            Text(verbatim: confirmation(change))
        }
    }

    var body: some View {
        defaultsSection
        if let report {
            projectSection(report)
            predictionSection(report).disabled(stale)
        }
    }

    private func projectSection(_ report: Report) -> some View {
        Section {
            if report.projects.isEmpty {
                WBNotice(issue.isEmpty ? "등록된 프로젝트가 없습니다. 프로젝트 모음에서 저장소를 등록하면 권한을 따로 지정할 수 있습니다." : "프로젝트 목록을 확인한 뒤 다시 시도하세요.", symbol: "folder")
            } else {
                Picker("프로젝트",selection:$selection) {
                    Text("프로젝트 선택").tag("")
                    ForEach(report.projects) { p in
                        Text("\(p.label) · \(Self.titles[p.mode]!)").tag(p.id)
                    }
                }
                if let p = report.projects.first(where: { $0.id == selection }) {
                    let effective = p.mode == "inherit" ? report.defaultMode : p.mode
                    Text(verbatim: p.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    scope(effective, title: (p.mode == "inherit" ? "기본값 적용 · " : "프로젝트 지정 · ") + Self.titles[effective]!)
                    picker(p.id,p.label,p.mode)
                    if p.mode != "inherit" {
                        Button("기본값으로 되돌리기…", systemImage: "arrow.uturn.backward") {
                            pending = Change(id: p.id, label: p.label, mode: "inherit")
                        }
                    }
                } else {
                    WBNotice("프로젝트를 선택해 실제 적용 권한을 확인하세요. 별도로 지정한 권한은 기본값을 바꿔도 유지됩니다.", symbol: "folder")
                }
            }
        } header: {
            WBSectionTitle("프로젝트별 설정", symbol: "folder.badge.gearshape")
        }.disabled(busy || stale)
    }

    private func predictionSection(_ report: Report) -> some View {
            Section {
                Toggle("다음 요청 추천 · 최대 4개", isOn:Binding(get:{report.predictions},set:{on in
                    if on { confirmPredictions=true }
                    else { Task {await load(["predictions","off"])} }
                }))
                .alert("다음 요청 추천을 켤까요?",isPresented:$confirmPredictions) {
                    Button("취소",role:.cancel) {}
                    Button("동의하고 켜기") { Task {await load(["predictions","on"])} }
                } message: {
                    Text("새 관리형 OMP와 Herdr OMP 세션에서 답변마다 코드와 도구 결과를 포함한 전체 대화를 선택한 모델에 한 번 더 전송합니다. 외부 모델 제공자에게 민감한 정보가 전달되거나 추가 비용이 발생할 수 있습니다. Mac과 모바일 채팅의 로컬 추천도 함께 켜집니다.")
                }
                WBNotice("켜면 새 관리형 OMP와 Herdr OMP는 답변마다 전체 대화를 모델에 한 번 더 보냅니다. 추가 비용이 발생할 수 있습니다. 꺼도 실행 중인 OMP는 종료하고 다시 시작해야 합니다.", symbol: "arrow.up.circle", tint: .orange)
                WBNotice("Mac과 모바일 채팅의 추천은 이 Mac에서 생성합니다. 추천을 선택하면 입력창만 채웁니다.", symbol: "desktopcomputer")
            } header: {
                WBSectionTitle("자동 완성", symbol: "text.cursor")
            } footer: {
                Text("추천을 꺼도 @파일과 /작업은 사용할 수 있습니다.")
            }.disabled(busy)
    }
}
