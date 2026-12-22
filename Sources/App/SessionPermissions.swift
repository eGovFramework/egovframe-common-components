import SwiftUI

struct SessionPermissions: View {
    private struct Report: Decodable {
        struct Project: Decodable, Identifiable { let id, label, path, mode:String }
        let defaultMode,issue:String
        let predictions:Bool
        let projects:[Project]
    }
    private struct Change { let id, label, mode:String }
    private static let choices = ["full","develop","read","ask"]
    private static let titles = ["full":"전체 허용","develop":"개발 권한","read":"읽기 전용","ask":"직접 승인","inherit":"기본값 사용"]
    @ViewState private var report:Report?
    @ViewState private var selection=""
    @ViewState private var pending:Change?
    @ViewState private var confirmPredictions=false
    @ViewState private var busy=false
    @ViewState private var issue=""
    let initialPath:String?
    let refresh:Int

    private func load(_ args:[String]) async {
        guard !busy else {return}
        busy=true
        defer {busy=false}
        do {
            let result = try await Task.detached {
                try JSONDecoder().decode(Report.self,from:queryData("session-permissions",args))
            }.value
            if !result.projects.contains(where:{$0.id==selection}) {
                selection = result.projects.first(where:{$0.path==initialPath})?.id ?? result.projects.first?.id ?? ""
            }
            report=result
            issue=result.issue
        } catch { issue=error.localizedDescription }
    }
    private func picker(_ key:String,_ label:String,_ current:String)->some View {
        Picker(key=="default" ? "기본 권한":"프로젝트 권한",selection:Binding(get:{current},set:{mode in
            if mode != current { pending=Change(id:key,label:label,mode:mode) }
        })) {
            if key != "default" {Text("기본값 사용").tag("inherit")}
            ForEach(Self.choices,id:\.self){mode in Text(Self.titles[mode]!).tag(mode)}
        }
    }
    var body:some View {
        Section("Mac 및 모바일 · 새 세션") {
            if let report { picker("default","기본 권한",report.defaultMode) }
            if busy {ProgressView().controlSize(.small)}
            if !issue.isEmpty {Text(issue).foregroundStyle(.orange)}
            Text("MARU에서 시작한 OMP·Claude·Codex에 적용됩니다. 이미 열린 세션은 권한이 바뀌지 않습니다. 낮은 권한으로 전환할 때는 기존 세션도 종료하세요.").foregroundStyle(.secondary)
        }.disabled(busy).task(id:refresh){await load(["status"])}
        .confirmationDialog("세션 권한을 변경할까요?",isPresented:Binding(get:{pending != nil},set:{if !$0 {pending=nil}}),titleVisibility:.visible,presenting:pending){change in
            Button("저장"){Task {await load(["set",change.id,change.mode])}}
        } message:{change in
            Text(change.label+" → "+Self.titles[change.mode]!+"\n전체 허용은 모바일에서도 파일 삭제·셸 명령을 별도 확인 없이 실행할 수 있습니다.")
        }
        if let report {
            Section("자동 완성") {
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
                Text("새 관리형 OMP와 Herdr OMP는 답변마다 전체 대화를 모델에 한 번 더 보냅니다. 꺼도 실행 중인 OMP에는 적용되지 않으므로 해당 세션을 종료하고 다시 시작하세요.").font(.caption).foregroundStyle(.secondary)
                Text("Mac과 모바일 채팅의 추천은 이 Mac에서 생성합니다.").font(.caption).foregroundStyle(.secondary)
                Text("추천을 선택하면 입력창만 채웁니다. 꺼도 @파일과 /작업은 사용할 수 있습니다.").font(.caption).foregroundStyle(.secondary)
            }.disabled(busy)
        }
        if let report, !report.projects.isEmpty {
            Section("프로젝트별 설정") {
                Picker("프로젝트",selection:$selection) {
                    ForEach(report.projects){p in Text(p.label).tag(p.id)}
                }
                if let p=report.projects.first(where:{$0.id==selection}) {
                    Text(verbatim:p.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    picker(p.id,p.label,p.mode)
                    LabeledContent("적용 권한",value:Self.titles[p.mode=="inherit" ? report.defaultMode:p.mode]!)
                }
            }.disabled(busy)
        }
        Section("권한 범위") {
            Label("전체 허용 · 도구 승인 생략, 셸 명령과 파일 변경 허용",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            Text("개발 권한 · 작업공간 편집 중심. 실행기별로 셸 또는 외부 경로 접근을 확인할 수 있습니다.")
            Text("읽기 전용 · 파일 조회 및 검색 중심. Codex는 읽기 전용 샌드박스를 사용합니다.")
            Text("직접 승인 · 도구의 기본 확인 절차를 사용합니다. 승인 요청은 Mac에서 확인하세요.")
            Text("로그인, macOS 개인정보 보호, 조직 정책, 모델 전송 제한은 그대로 유지됩니다.").foregroundStyle(.secondary)
        }
    }
}
