import SwiftUI
import AppKit

private struct TreeSnapshot: Decodable {
    struct Detail: Decodable {
        struct LinkedTask: Decodable {
            let summary: String
            let active: Bool
        }
        let task: LinkedTask?
        let commit, protected: String
        let code: SprintTreeCode
        let files: [String]
    }
    let trees: [Inventory.Worktree]
    let selected: String
    let detail: Detail?
    let warning: String?
    var current: Inventory.Worktree? { trees.first { $0.path == selected } }
}

private struct TreeResponse: Decodable {
    let message: String
    let token: String?
}

private struct TreeApproval {
    let key, value, token, message: String
}

struct ProjectTrees: View {
    let project: Inventory.Project
    let navigate: (Int,String?) -> Void

    var body: some View {
        if project.worktrees.isEmpty && !project.worktreeError {
            Section {
                WBNotice("Git 프로젝트에서 워크트리를 관리할 수 있습니다.",symbol:"arrow.triangle.branch")
            }
        } else {
            TreeManager(root:project.path,navigate:navigate).id(project.path)
        }
    }
}

private struct TreeManager: View {
    let root: String
    let navigate: (Int,String?) -> Void
    @EnvironmentObject private var store: SprintStore
    @AppStorage("workspaceTreesEnabled") private var treesEnabled = true
    @ViewState private var snapshot: TreeSnapshot?
    @ViewState private var requestedPath: String?
    @ViewState private var branch = ""
    @ViewState private var busy = false
    @ViewState private var notice = ""
    @ViewState private var error = ""
    @ViewState private var patch = ""
    @ViewState private var pending: TreeApproval?
    @ViewState private var showAgents = false
    @ViewState private var refresh = 0

    var body: some View {
        Section {
            HStack {
                WBSectionTitle("작업 위치",symbol:"arrow.triangle.branch")
                if let snapshot { Text("\(snapshot.trees.count)개").monospacedDigit().foregroundStyle(.secondary) }
                Spacer()
                if busy && snapshot == nil { WBLoading("워크트리 불러오는 중…") }
                else if busy { ProgressView("처리 중").controlSize(.small) }
                Button("새로고침",systemImage:"arrow.clockwise") {
                    refresh += 1
                    load(requestedPath)
                }.labelStyle(.iconOnly).keyboardShortcut("r").help("워크트리 새로고침 (⌘R)")
            }
            if !error.isEmpty {
                WBNotice(error,symbol:"exclamationmark.triangle",tint:.orange).textSelection(.enabled)
                if snapshot == nil && requestedPath != nil {
                    Button("기본 워크트리 불러오기") { load(nil) }
                }
            }
            if !notice.isEmpty { WBNotice(notice).textSelection(.enabled) }
            if let snapshot {
                Picker("브랜치",selection:Binding(get:{snapshot.selected},set:{load($0)})) {
                    ForEach(snapshot.trees) { tree in
                        Text(verbatim:tree.branch+" · "+tree.directory.lastPathComponent+"  "+tree.summary).tag(tree.path)
                    }
                }
                if let tree = snapshot.current { location(tree,snapshot) }
                if let warning = snapshot.warning {
                    WBNotice(warning,symbol:"exclamationmark.triangle",tint:.orange).textSelection(.enabled)
                }
            }
        }
        .disabled(busy)
        .onAppear { if snapshot == nil { load(requestedPath) } }
        .confirmationDialog("워크트리 작업 확인",isPresented:Binding(get:{pending != nil},set:{if !$0 { pending = nil }}),
                            titleVisibility:.visible,presenting:pending) { request in
            Button(request.key == "remove" ? "워크트리 삭제" : "승인 후 실행",
                   role:request.key == "remove" ? .destructive : nil) { apply(request) }
            Button("취소",role:.cancel) {}
        } message: { request in Text(verbatim:request.message) }
        if let snapshot {
            if let tree = snapshot.current, let detail = snapshot.detail {
                Section { review(tree,detail) }.disabled(busy)
                if treesEnabled {
                    Section("스프린트 연결") {
                        TreeSprintEditor(store:store,project:root,code:detail.code)
                            .id(detail.code.path)
                    }.disabled(busy)
                }
            }
            Section {
                if snapshot.trees.contains(where: { $0.primary && !$0.commit.isEmpty }) {
                    DisclosureGroup("새 브랜치와 워크트리 만들기") {
                        WBNotice("기본 워크트리의 HEAD에서 시작합니다. 승인하면 프로젝트 옆에 새 폴더를 만듭니다.")
                        HStack {
                            TextField("새 브랜치 이름",text:$branch).textFieldStyle(.roundedBorder)
                            Button("생성 검토…") { plan("create",branch) }
                                .disabled(branch.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        }
                    }
                } else {
                    WBNotice("기본 워크트리에서 첫 커밋을 만든 뒤 새로고침하세요.",symbol:"arrow.triangle.branch")
                }
                if let tree = snapshot.current, let detail = snapshot.detail {
                    if !detail.protected.isEmpty {
                        WBNotice("삭제 보호 · \(detail.protected)",symbol:"lock")
                    } else if store.data.workspaceLinks?.contains(where:detail.code.concerns) == true {
                        WBNotice("삭제 보호 · 스프린트 연결을 검토하고 해제하세요.",symbol:"lock")
                    } else {
                        Button("워크트리 삭제 검토…",role:.destructive) { plan("remove",tree.path) }
                    }
                }
            }.disabled(busy)
        }
        Section {
            Toggle("8단계 작업 · 승인 및 검증",isOn:$showAgents)
            WBNotice("분리된 작업에서 계획부터 운영 준비까지 검토하고, 테스트한 커밋만 병합합니다.",symbol:"checklist")
        }
        if showAgents, let page = StudioPage.at(21) {
            StudioPanel(page:page,refresh:refresh,initialFolder:root)
        }
    }

    @ViewBuilder private func location(_ tree:Inventory.Worktree,_ snapshot:TreeSnapshot) -> some View {
        HStack {
            Text(verbatim:tree.path).font(.callout.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal:false,vertical:true)
            Spacer()
            Button("경로 복사",systemImage:"doc.on.doc") {
                let board = NSPasteboard.general
                board.clearContents()
                board.setString(tree.path,forType:.string)
            }.labelStyle(.iconOnly).help("경로 복사")
            if snapshot.detail != nil {
                Button("Finder에서 열기",systemImage:"folder") { NSWorkspace.shared.open(tree.directory) }
                    .labelStyle(.iconOnly).help("Finder에서 열기")
                Menu("도구 열기") {
                    Button("터미널…",systemImage:"terminal") { plan("terminal",tree.path) }
                    Button("Herdr…") { plan("herdr",tree.path) }
                    Button("OMP…") { plan("omp",tree.path) }
                    Divider()
                    Button("도구 설정") { navigate(7,root) }
                }.fixedSize().help("도구 실행 전 위치와 권한을 확인합니다.")
            }
        }
    }

    @ViewBuilder private func review(_ tree:Inventory.Worktree,_ detail:TreeSnapshot.Detail) -> some View {
        let state = detail.code
        HStack(spacing:16) {
            WBMetric("커밋 전 변경",value:"\(state.count)개",symbol:"doc.on.doc")
            WBMetric("충돌",value:"\(state.conflicts)개",symbol:"arrow.triangle.branch",
                     tint:state.conflicts > 0 ? .orange : .secondary)
            Spacer(minLength:0)
            Button(patch.isEmpty ? "diff 보기" : "diff 닫기") {
                if patch.isEmpty { request(["diff",root,tree.path]) { patch = $0.message } }
                else { patch = "" }
            }.accessibilityLabel("\(tree.branch) 변경 비교 " + (patch.isEmpty ? "보기" : "닫기"))
        }
        if state.conflicts > 0 {
            WBNotice("변경 목록에서 충돌 파일을 확인하고 병합 전에 해결하세요.",symbol:"exclamationmark.triangle",tint:.orange)
        }
        LabeledContent("최근 커밋") { Text(verbatim:detail.commit).textSelection(.enabled) }
        LabeledContent("추적 브랜치 · 로컬 기준",value:state.remote).textSelection(.enabled)
        if !detail.files.isEmpty {
            DisclosureGroup("변경 목록 · 인덱스 / 작업 폴더 (?? 미추적)") {
                if state.count > detail.files.count {
                    WBNotice("처음 \(detail.files.count)개만 표시합니다.",tint:.orange)
                }
                code(detail.files.joined(separator:"\n"))
            }
        }
        if !patch.isEmpty {
            WBNotice("로컬 diff 미리보기 · 미추적 파일의 내용은 포함하지 않습니다.")
            code(patch)
        }
        if let task = detail.task {
            LabeledContent("연결 작업") { Text(verbatim:task.summary).textSelection(.enabled) }
            if task.active && !showAgents {
                Button("작업 단계 보기") { showAgents = true; refresh += 1 }
            }
        }
    }

    private func code(_ value:String) -> some View {
        ScrollView([.horizontal,.vertical]) {
            Text(verbatim:value).font(.callout.monospaced()).textSelection(.enabled).fixedSize().padding(8)
        }.frame(maxWidth:.infinity,minHeight:100,maxHeight:320,alignment:.topLeading)
            .background(.quaternary,in:RoundedRectangle(cornerRadius:8))
    }

    private func load(_ path:String?) {
        guard !busy else { return }
        requestedPath = path
        patch = ""
        run(["status",root]+(path.map{[$0]} ?? [])) { (result:TreeSnapshot) in
            snapshot = result
        }
    }

    private func plan(_ key:String,_ value:String) {
        request(["plan",root,key,value]) { response in
            if let token = response.token {
                pending = TreeApproval(key:key,value:value,token:token,message:response.message)
            }
        }
    }

    private func apply(_ approval:TreeApproval) {
        request(["apply",root,approval.key,approval.value,approval.token]) { response in
            notice = response.message
            if approval.key == "create" {
                branch = ""
                load(requestedPath)
            } else if approval.key == "remove" {
                load(nil)
            }
        }
    }

    private func request(_ args:[String],done:@escaping (TreeResponse)->Void) { run(args,done:done) }

    private func run<T:Decodable>(_ args:[String],done:@escaping (T)->Void) {
        guard !busy else { return }
        busy = true
        error = ""
        if args.first != "status" { notice = "" }
        Task { @MainActor in
            do {
                let result = try await Task.detached {
                    try JSONDecoder().decode(T.self,from:queryData("project-trees",args))
                }.value
                busy = false
                done(result)
            } catch {
                if args.first == "status" { snapshot = nil }
                busy = false
                self.error = error.localizedDescription
            }
        }
    }
}
