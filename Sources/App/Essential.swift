import AppKit
import SwiftUI

private struct EssentialStatus: Decodable {
    struct Repo: Decodable, Identifiable {
        let name, path, origin, branch, latest, status, message, tracking: String
        let saved, dirty: Bool
        let ahead, behind: Int
        let alternatives, actions, staged, unstaged, untracked: [String]
        var id: String { name }
        var title: String { name == "agents-workbench" ? "agent-workbench" : name }
        var ready: Bool { status == "ready" }
        var state: String {
            switch status {
            case "ready": return dirty ? "로컬 변경 있음" : "연결됨"
            case "missing": return "폴더 없음"
            case "conflict": return "경로 충돌"
            default: return "확인 필요"
            }
        }
    }
    let repos: [Repo]
    let base, login: String
    let git, gh, ssh: Bool
    var connected: Int { repos.lazy.filter(\.ready).count }
}

private func essentialQuery<T: Decodable & Sendable>(_ type: T.Type, _ args: [String]) async throws -> T {
    try await Task.detached(priority:.utility) {
        try JSONDecoder().decode(type,from:queryData("essential",args))
    }.value
}

private struct EssentialRequest {
    struct Review: Decodable { let summary, token: String }
    struct Result: Decodable { let message: String }
    let name, action: String
    let path: String?
    init(_ name: String, _ action: String, _ path: String? = nil) {
        self.name = name; self.action = action; self.path = path
    }
    func arguments(_ token: String? = nil) -> [String] {
        [token == nil ? "review" : "apply",name,action] + [token,path].compactMap { $0 }
    }
}

private struct EssentialPlan: Identifiable {
    let id = UUID()
    let title: String
    let steps: [(EssentialRequest,EssentialRequest.Review)]
}

@MainActor private final class EssentialSetup: ObservableObject {
    @Published var status: EssentialStatus?
    @Published var plan: EssentialPlan?
    @Published var progress = ""
    @Published var notice = ""
    @Published var failure = ""
    @Published var location = ""
    var busy: Bool { !progress.isEmpty }

    func reload() {
        guard !busy else { return }
        location = ""; notice = ""; failure = ""; progress = "로컬 경로와 origin 확인 중"
        Task { await refresh() }
    }

    private func refresh() async {
        defer { progress = "" }
        do { status = try await essentialQuery(EssentialStatus.self,["status"]) }
        catch {
            location = ""; status = nil
            failure += (failure.isEmpty ? "" : "\n") + "상태 확인 실패 · " + error.localizedDescription
        }
    }

    func review(_ title: String, _ requests: [EssentialRequest], batch: Bool = false) {
        guard !busy, let first = requests.first else { return }
        location = batch ? "base" : first.name
        notice = ""; failure = ""; progress = "작업 확인 중"
        Task {
            defer { progress = "" }
            var steps: [(EssentialRequest,EssentialRequest.Review)] = []
            for item in requests {
                progress = "\(title) 사전 확인 · \(steps.count+1)/\(requests.count)"
                do {
                    let preview = try await essentialQuery(EssentialRequest.Review.self,item.arguments())
                    steps.append((item,preview))
                } catch {
                    failure = "\(item.name) · \(error.localizedDescription)\n실행하지 않았습니다. 상태를 다시 확인하세요."
                    return
                }
            }
            plan = EssentialPlan(title:title,steps:steps)
        }
    }

    func apply(_ approved: EssentialPlan) {
        guard !busy, plan?.id == approved.id else { return }
        plan = nil; progress = approved.title
        Task {
            for (index,step) in approved.steps.enumerated() {
                let (item,review) = step
                progress = "\(approved.title) · \(index+1)/\(approved.steps.count) · \(item.name)"
                do {
                    let result = try await essentialQuery(EssentialRequest.Result.self,item.arguments(review.token))
                    notice += (notice.isEmpty ? "" : "\n") + item.name + " · " + result.message
                } catch {
                    failure = item.name + " · " + error.localizedDescription
                    if index+1 < approved.steps.count { failure += "\n나머지 작업은 중단했습니다." }
                    break
                }
            }
            progress = "변경 후 로컬 상태 확인 중"
            await refresh()
        }
    }

    func open(_ repo: EssentialStatus.Repo, sourcetree: Bool = false) {
        let folder = URL(fileURLWithPath:repo.path,isDirectory:true)
        location = repo.name; notice = ""; failure = ""
        if !sourcetree {
            if !NSWorkspace.shared.open(folder) { failure = "Finder에서 저장소를 열 수 없습니다." }
            return
        }
        let workspace = NSWorkspace.shared
        guard let app = workspace.urlForApplication(withBundleIdentifier:"com.torusknot.SourceTreeNotMAS")
                ?? workspace.urlForApplication(withBundleIdentifier:"com.torusknot.SourceTree") else {
            failure = "Sourcetree를 찾지 못했습니다. 설치 후 다시 시도하세요."
            return
        }
        workspace.open([folder],withApplicationAt:app,configuration:.init()) { _, error in
            if let error { Task { @MainActor in self.failure = error.localizedDescription } }
        }
    }
}

struct EssentialPanel: View {
    let repositoryName: String?
    let openProject: (String) -> Void
    let accounts, ssh, install: () -> Void
    @StateObject private var setup = EssentialSetup()
    @ViewState private var offline = false
    @ViewState private var useSSH = false
    private var cloneAction: String { useSSH ? "clone-ssh" : "clone" }

    var body: some View {
        Section {
            if let status = setup.status {
                let connected = status.connected
                let dirty = status.repos.lazy.filter { $0.ready && $0.dirty }.count
                HStack(spacing: 16) {
                    WBMetric("저장소 연결", value: "\(connected)/\(status.repos.count)", symbol: "externaldrive.connected.to.line.below",
                             tint: connected == status.repos.count ? .teal : .indigo)
                    WBMetric("연결 필요", value: "\(status.repos.count - connected)개", symbol: "folder.badge.questionmark",
                             tint: connected == status.repos.count ? .secondary : .orange)
                    WBMetric("로컬 변경", value: "\(dirty)개 저장소", symbol: "pencil", tint: dirty > 0 ? .indigo : .secondary)
                }
                if connected != status.repos.count {
                    WBNotice("연결 필요 · " + status.repos.lazy.filter { !$0.ready }.map(\.title).joined(separator: ", "),
                             symbol: "exclamationmark.circle", tint: .orange)
                }
            }
            feedback("")
        } footer: {
            Text("시작할 때는 이 Mac의 경로와 origin만 확인합니다. 복제와 동기화는 원격 상태를 확인한 뒤 승인하면 실행합니다.")
        }
        .onAppear { if setup.status == nil { setup.reload() } }
        .onWorkbenchRefresh { if setup.plan == nil { setup.reload() } }
        .sheet(item:$setup.plan) { plan in confirmation(plan) }
        if let status = setup.status {
            let focused = status.repos.first { $0.name == repositoryName || $0.title == repositoryName }
            Group {
                if let focused { repository(focused,status) }
                preparation(status)
                destinations(status)
                ForEach(status.repos) { repo in
                    if repo.id != focused?.id { repository(repo,status) }
                }
                Section {
                    Button(status.connected == status.repos.count ? "설치할 항목 검토" : "남은 저장소 연결 건너뛰고 설치 항목 검토",
                           systemImage:"shippingbox",action:install)
                } header: {
                    WBSectionTitle("3 · 개발 환경 준비", symbol: "shippingbox")
                } footer: {
                    Text("복제만으로 설정 파일을 적용하거나 스크립트를 실행하지 않습니다.")
                }
            }.disabled(setup.busy)
        }
    }

    @ViewBuilder private func feedback(_ location: String) -> some View {
        if setup.location == location && (setup.busy || setup.plan != nil || !setup.notice.isEmpty || !setup.failure.isEmpty) {
            VStack(alignment:.leading,spacing:6) {
                if setup.busy {
                    HStack { ProgressView().controlSize(.small); Text(setup.progress) }
                }
                if !setup.notice.isEmpty { WBNotice(setup.notice, symbol: "checkmark.circle", tint: .teal).textSelection(.enabled) }
                if !setup.failure.isEmpty {
                    SecurityWarning(setup.failure)
                    Button("로컬 상태 다시 확인", systemImage: "arrow.clockwise") { setup.reload() }
                        .disabled(setup.busy || setup.plan != nil)
                }
            }
        }
    }

    private func confirmation(_ plan: EssentialPlan) -> some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing: 12) {
                WBIcon("checklist")
                Text(plan.title + " 확인").font(.title3.bold())
            }
            if plan.steps.count > 1 {
                WBNotice("표시된 순서로 실행합니다. 실패하면 중단하며 완료된 복제는 유지합니다.", symbol: "exclamationmark.triangle", tint: .orange)
            }
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(plan.steps.indices,id:\.self) { index in
                        if index > 0 { Divider() }
                        if plan.steps.count > 1 {
                            Text("\(index + 1) · \(plan.steps[index].0.name)").font(.headline)
                        }
                        Text(verbatim: plan.steps[index].1.summary).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            Divider()
            HStack {
                Spacer()
                Button("취소") { setup.plan = nil }.keyboardShortcut(.cancelAction)
                Button(plan.title) { setup.apply(plan) }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(minWidth: 520, idealWidth: 580, minHeight: 360, idealHeight: 440)
    }

    private func preparation(_ status: EssentialStatus) -> some View {
        Section {
            HStack {
                WBBadge(status.git ? "Git 설치됨" : "Git 필요", symbol: status.git ? "checkmark.circle" : "exclamationmark.triangle",
                        tint: status.git ? .teal : .orange)
                Spacer()
                Toggle("오프라인으로 계속",isOn:$offline).toggleStyle(.switch)
            }
            if !status.git || (!offline && useSSH && !status.ssh) {
                Button("도구 설치…",action:install)
            }
            if offline {
                WBNotice("기존 폴더 연결과 경로 설정만 사용합니다. 원격 작업을 하려면 오프라인을 끄세요.", symbol: "network.slash")
            } else {
                Picker("복제 방식",selection:$useSSH) {
                    Text("HTTPS").tag(false); Text("SSH").tag(true)
                }.pickerStyle(.segmented)
                if useSSH {
                    Text(status.ssh ? "SSH 사용 가능 · GitHub 계정에 공개 키가 등록되어 있어야 합니다." : "SSH 도구가 필요합니다.")
                } else {
                    Text(!status.gh ? "HTTPS 복제에는 GitHub CLI(gh)가 필요합니다." : status.login.isEmpty ? "로컬 계정 미확인 · GitHub CLI 로그인 후 복제 단계에서 인증을 확인하세요." : "GitHub CLI · @\(status.login) (로컬 설정)")
                }
                HStack {
                    Button(status.gh ? "계정 및 로그인…" : "GitHub CLI 설치 및 로그인…",action:accounts)
                    Button("SSH 키 설정…",action:ssh)
                }
            }
        } header: {
            WBSectionTitle("1 · Git 및 비공개 저장소 인증", symbol: "key")
        }
    }

    private func canClone(_ status: EssentialStatus) -> Bool {
        !offline && status.git && (useSSH ? status.ssh : status.gh)
    }

    private func destinations(_ status: EssentialStatus) -> some View {
        let missing = status.repos.filter { $0.status == "missing" }
        return Section {
            LabeledContent("기본 상위 폴더") { pathText(status.base) }
            DisclosureGroup("기본 폴더 설정") {
                HStack {
                    Button("폴더 변경…") {
                        if let path = choose("새 저장소의 기본 상위 폴더를 선택하세요.") {
                            setup.review("기본 폴더 변경",[EssentialRequest("base","set",path)])
                        }
                    }
                    Button("기본값 복원…") { setup.review("기본값 복원",[EssentialRequest("base","reset")]) }
                }
                Text("기존 폴더는 이동하거나 삭제하지 않습니다. 복제 전에 각 저장소의 경로를 확인하세요.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !offline && !missing.isEmpty {
                Button("없는 저장소 \(missing.count)개 복제…",systemImage:"arrow.down.to.line") {
                    setup.review("저장소 \(missing.count)개 복제",missing.map { EssentialRequest($0.name,cloneAction,$0.path) },batch:true)
                }.buttonStyle(.borderedProminent)
                    .disabled(!canClone(status) || !missing.allSatisfy { $0.actions.contains(cloneAction) })
            }
            feedback("base")
        } header: {
            WBSectionTitle("2 · 기존 폴더 연결 또는 복제", symbol: "folder.badge.plus")
        }
    }

    private func repository(_ repo: EssentialStatus.Repo, _ status: EssentialStatus) -> some View {
        Section {
            HStack {
                WBIcon(repo.ready ? "folder" : "folder.badge.questionmark", tint: repo.ready ? .indigo : .orange)
                Text(repo.title).font(.headline).textSelection(.enabled)
                Spacer()
                WBBadge(repo.state, symbol: !repo.ready ? "exclamationmark.circle" : repo.dirty ? "pencil" : "checkmark.circle",
                        tint: !repo.ready ? .orange : repo.dirty ? .indigo : .teal)
            }
            LabeledContent(repo.saved ? "저장한 경로" : "로컬 경로") { pathText(repo.path) }
            if !repo.ready && !repo.origin.isEmpty { LabeledContent("origin") { pathText(repo.origin) } }
            if !repo.message.isEmpty && repo.message != "연결됨" && repo.message != repo.state {
                Text(repo.message).textSelection(.enabled)
            }
            if repo.ready {
                connected(repo)
                DisclosureGroup("연결 정보 및 경로 관리") {
                    if !repo.origin.isEmpty { LabeledContent("origin") { pathText(repo.origin) } }
                    if !repo.latest.isEmpty { pathText(repo.latest) }
                    folderActions(repo)
                }
            } else {
                folderActions(repo)
            }
            if !offline && !repo.ready {
                HStack {
                    if repo.status == "missing" {
                        Button("표시된 경로에 복제…") { clone(repo,repo.path) }
                    }
                    Button("다른 위치에 복제…") {
                        if let parent = choose("선택한 폴더 아래에 \(repo.title) 폴더를 새로 만듭니다.") {
                            clone(repo,URL(fileURLWithPath:parent).appendingPathComponent(repo.title).path)
                        }
                    }
                }.disabled(!canClone(status) || !repo.actions.contains(cloneAction))
            }
            feedback(repo.name)
        }
    }

    @ViewBuilder private func folderActions(_ repo: EssentialStatus.Repo) -> some View {
        if repo.actions.contains("adopt") {
            ForEach(repo.alternatives,id:\.self) { path in
                HStack {
                    pathText(path); Spacer()
                    Button("발견한 폴더 연결…") { adopt(repo,path) }
                }
            }
        }
        HStack {
            Button(repo.ready ? "폴더 변경…" : "기존 폴더 선택…") {
                if let path = choose(repo.title + "의 Git 최상위 폴더를 선택하세요. 연결 전에 origin을 확인합니다.") { adopt(repo,path) }
            }.disabled(!repo.actions.contains("adopt"))
            if repo.saved && repo.actions.contains("reset") {
                Button("저장 경로 해제…") { setup.review("경로 해제 · 파일 유지",[EssentialRequest(repo.name,"reset")]) }
            }
        }
    }

    @ViewBuilder private func connected(_ repo: EssentialStatus.Repo) -> some View {
        HStack {
            Label(repo.branch.isEmpty ? "분리된 HEAD" : repo.branch,systemImage:"arrow.triangle.branch")
            Spacer()
            if repo.tracking.isEmpty { Text("추적 브랜치 없음") }
            else {
                Text("\(repo.tracking) 대비 ↑\(repo.ahead) ↓\(repo.behind)")
                    .help("마지막 Fetch 기준 · 앞섬 / 뒤처짐")
                    .accessibilityLabel("마지막 Fetch 기준 \(repo.tracking) 대비 \(repo.ahead)개 앞섬, \(repo.behind)개 뒤처짐")
            }
        }.font(.callout.monospaced()).textSelection(.enabled)
        if repo.dirty {
            DisclosureGroup("커밋하지 않은 변경 · 푸시에 포함되지 않음") {
                VStack(alignment:.leading,spacing:8) {
                    changes("스테이징",repo.staged)
                    changes("미스테이징",repo.unstaged)
                    changes("미추적",repo.untracked)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }
        HStack {
            Button("프로젝트 열기", systemImage: "folder") { openProject(repo.path) }
                .accessibilityLabel("\(repo.title) 프로젝트 열기")
            Button("Finder") { setup.open(repo) }.accessibilityLabel("\(repo.title) Finder에서 열기")
            Button("Sourcetree") { setup.open(repo,sourcetree:true) }.accessibilityLabel("\(repo.title) Sourcetree에서 열기")
        }
        if !offline {
            HStack {
                ForEach(["fetch","pull","push"],id:\.self) { action in
                    Button(action.capitalized + "…") {
                        setup.review(action.capitalized,[EssentialRequest(repo.name,action)])
                    }.disabled(!repo.actions.contains(action))
                }
            }
        }
    }

    @ViewBuilder private func changes(_ title: String, _ files: [String]) -> some View {
        if !files.isEmpty {
            Text("\(title) \(files.count)개").font(.callout.weight(.medium))
            pathText(files.joined(separator:"\n"))
        }
    }

    private func pathText(_ value: String) -> some View {
        Text(value).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
    }

    private func adopt(_ repo: EssentialStatus.Repo, _ path: String) {
        setup.review("기존 폴더 연결",[EssentialRequest(repo.name,"adopt",path)])
    }

    private func clone(_ repo: EssentialStatus.Repo, _ path: String) {
        setup.review(useSSH ? "SSH 복제" : "HTTPS 복제",[EssentialRequest(repo.name,cloneAction,path)])
    }

    private func choose(_ message: String) -> String? {
        let picker = NSOpenPanel()
        picker.message = message; picker.prompt = "선택"
        picker.canChooseDirectories = true; picker.canChooseFiles = false
        return picker.runModal() == .OK ? picker.url?.path : nil
    }
}
