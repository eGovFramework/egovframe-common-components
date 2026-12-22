import SwiftUI
import AppKit

private struct TreeSnapshot: Decodable {
    struct Detail: Decodable {
        struct LinkedTask: Decodable {
            let summary: String
            let active: Bool
        }
        let task: LinkedTask?
        let commit, remote, protected: String
        let conflicts, count: Int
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
            Section("워크트리") {
                Label("Git 프로젝트에서 워크트리를 관리할 수 있습니다.",systemImage:"arrow.triangle.branch")
                    .foregroundStyle(.secondary)
            }
        } else {
            TreeManager(root:project.path,navigate:navigate).id(project.path)
        }
    }
}

private struct TreeManager: View {
    let root: String
    let navigate: (Int,String?) -> Void
    @ViewState private var snapshot: TreeSnapshot?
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
                Label("워크트리",systemImage:"point.3.connected.trianglepath.dotted").font(.headline)
                Spacer()
                if busy { ProgressView(snapshot == nil ? "워크트리 불러오는 중" : "처리 중").controlSize(.small) }
                Button("새로고침",systemImage:"arrow.clockwise") {
                    refresh += 1
                    load(snapshot?.selected)
                }.keyboardShortcut("r").help("워크트리 새로고침 (⌘R)")
            }
            if !error.isEmpty { Text(verbatim:error).foregroundStyle(.red).textSelection(.enabled) }
            if !notice.isEmpty { Text(verbatim:notice).textSelection(.enabled) }
            if let snapshot {
                Picker("브랜치 · \(snapshot.trees.count)개",selection:Binding(get:{snapshot.selected},set:{load($0)})) {
                    ForEach(snapshot.trees) { tree in
                        Text(verbatim:tree.branch+" · "+tree.directory.lastPathComponent+"  "+tree.summary).tag(tree.path)
                    }
                }
                if let tree = snapshot.current { treeInfo(tree,snapshot) }
                DisclosureGroup("새 브랜치와 워크트리 만들기") {
                    Text("기본 워크트리의 HEAD에서 시작합니다. 새 폴더는 프로젝트 옆에 만듭니다.")
                        .foregroundStyle(.secondary)
                    HStack {
                        TextField("새 브랜치 이름",text:$branch).textFieldStyle(.roundedBorder)
                        Button("생성 검토…") { plan("create",branch) }
                            .disabled(branch.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .disabled(busy)
        .onAppear { if snapshot == nil { load(nil) } }
        .confirmationDialog("워크트리 작업 확인",isPresented:Binding(get:{pending != nil},set:{if !$0 { pending = nil }}),
                            titleVisibility:.visible,presenting:pending) { request in
            Button(request.key == "remove" ? "워크트리 삭제" : "승인 후 실행",
                   role:request.key == "remove" ? .destructive : nil) { apply(request) }
            Button("취소",role:.cancel) {}
        } message: { request in Text(verbatim:request.message) }
        Section {
            Toggle("8단계 작업 · 승인 및 검증",isOn:$showAgents)
            Text("분리된 작업에서 계획부터 운영 준비까지 검토하고, 테스트한 커밋만 병합합니다.")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        if showAgents, let page = StudioPage.at(21) {
            StudioPanel(page:page,refresh:refresh,initialFolder:root)
        }
    }

    @ViewBuilder private func treeInfo(_ tree:Inventory.Worktree,_ snapshot:TreeSnapshot) -> some View {
        HStack {
            Text(verbatim:tree.path).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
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
                }.fixedSize()
            }
        }
        if let warning = snapshot.warning { Text(verbatim:warning).foregroundStyle(.orange) }
        if let detail = snapshot.detail {
            LabeledContent("최근 커밋") { Text(verbatim:detail.commit).textSelection(.enabled) }
            LabeledContent("추적 브랜치 · 로컬 기준",value:detail.remote)
            if let task = detail.task {
                LabeledContent("연결 작업") { Text(verbatim:task.summary).textSelection(.enabled) }
                if task.active && !showAgents {
                    Button("작업 단계 보기") { showAgents = true; refresh += 1 }
                }
            }
            HStack {
                Text(detail.count == 0 ? "커밋 전 변경 없음" : "커밋 전 변경 파일 \(detail.count)개")
                if detail.conflicts > 0 { Text("충돌 \(detail.conflicts)개").foregroundStyle(.red) }
                Spacer()
                Button(patch.isEmpty ? "diff 보기" : "diff 닫기") {
                    if patch.isEmpty { request(["diff",root,tree.path]) { patch = $0.message } }
                    else { patch = "" }
                }
            }
            if !detail.files.isEmpty {
                DisclosureGroup("변경 목록 · 인덱스 / 작업 폴더 (?? 미추적)") {
                    if detail.count > detail.files.count { Text("처음 200개만 표시합니다.") }
                    code(detail.files.joined(separator:"\n"))
                }
            }
            if !patch.isEmpty { code(patch) }
            if !detail.protected.isEmpty {
                Label(detail.protected,systemImage:"lock").foregroundStyle(.secondary)
            } else {
                Button("워크트리 삭제 검토…",role:.destructive) { plan("remove",tree.path) }
            }
        }
    }

    private func code(_ value:String) -> some View {
        ScrollView([.horizontal,.vertical]) {
            Text(verbatim:value).font(.body.monospaced()).textSelection(.enabled).fixedSize()
        }.frame(maxWidth:.infinity,minHeight:100,maxHeight:320,alignment:.topLeading)
    }

    private func load(_ path:String?) {
        run(["status",root]+(path.map{[$0]} ?? [])) { (result:TreeSnapshot) in
            snapshot = result
            patch = ""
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
            if approval.key == "create" { branch = "" }
            if approval.key == "create" || approval.key == "remove" { load(nil) }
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
                    try JSONDecoder().decode(T.self,from:Data(query("project-trees",args).utf8))
                }.value
                busy = false
                done(result)
            } catch {
                busy = false
                self.error = error.localizedDescription
            }
        }
    }
}
