import SwiftUI

private struct GitAccountReply: Decodable, Sendable {
    var hosts, tools, projects, users: [String]?
    var host, active, auth, access, ssh, name, email: String?
}

@MainActor private final class GitAccountState: ObservableObject {
    @Published var listing = GitAccountReply()
    @Published var account = GitAccountReply()
    @Published var author = GitAccountReply()
    @Published var host = "github.com"
    @Published var addition = ""
    @Published var project = ""
    @Published var sshResult = ""
    @Published var name = ""
    @Published var email = ""
    @Published var busy = false
    @Published var message = ""

    var tool: String { host == "github.com" ? "gh" : "glab" }
    var installed: Bool { listing.tools?.contains(tool) == true }

    func perform(_ action: String, _ extra: [String] = [], input: String? = nil) {
        guard !busy else { return }
        busy = true
        message = ""
        let args = [action] + extra
        Task {
            do {
                let response = try await Task.detached {
                    let text = try query("git-accounts", args, input: input)
                    return try JSONDecoder().decode(GitAccountReply.self, from: Data(text.utf8))
                }.value
                busy = false
                switch action {
                case "install-cli":
                    perform("list")
                case "list":
                    listing = response
                    if listing.hosts?.contains(host) != true { host = "github.com" }
                    if !project.isEmpty && listing.projects?.contains(project) != true { selectProject(""); return }
                    perform("author", [project])
                case "add", "remove":
                    addition = ""
                    host = action == "add" ? response.host ?? "gitlab.com" : "gitlab.com"
                    perform("list")
                case "author", "set", "inherit":
                    // A list refresh must not overwrite unsaved author fields.
                    if action == "author" ? name == (author.name ?? "") : extra.last == "name" {
                        name = response.name ?? ""
                    }
                    if action == "author" ? email == (author.email ?? "") : extra.last == "email" {
                        email = response.email ?? ""
                    }
                    author = response
                    if action != "author" { message = "Git 작성자 설정을 변경했습니다." }
                case "ssh": sshResult = response.ssh ?? ""
                case "terminal", "terminal-ssh": message = "터미널에서 브라우저 인증을 마친 뒤 계정을 다시 확인하세요."
                default: account = response
                }
            } catch {
                busy = false
                message = error.localizedDescription
            }
        }
    }

    func selectProject(_ path: String) {
        project = path
        author = GitAccountReply()
        name = ""
        email = ""
        perform("author", [path])
    }

    func addHost() {
        let value = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { perform("add", [value]) }
    }

    func check(_ action: String = "status", user: String? = nil) {
        account = GitAccountReply()
        perform(action, [host] + (user.map { [$0] } ?? []))
    }
}

struct GitAccountsPanel: View {
    let remote: (String) -> Void
    let ssh: () -> Void
    let packages: () -> Void
    @StateObject private var state = GitAccountState()
    @ViewState private var logout = false
    @ViewState private var remove = false
    @ViewState private var login = false
    @ViewState private var grantSSH = false
    @ViewState private var installCLI = false
    @ViewState private var addingHost = false

    var body: some View {
        Group {
            Section {
                HStack {
                    Picker("호스트", selection: $state.host) {
                        ForEach(state.listing.hosts ?? [state.host], id: \.self) { host in
                            Text((host == "github.com" ? "GitHub · " : "GitLab · ") + host).tag(host)
                        }
                    }.onChange(of: state.host) { _, _ in
                        state.account = GitAccountReply()
                        state.sshResult = ""
                        state.message = ""
                    }
                    if !["github.com", "gitlab.com"].contains(state.host) {
                        Button("목록에서 제거…") { remove = true }
                            .confirmationDialog("\(state.host)을 목록에서 제거할까요?", isPresented: $remove, titleVisibility: .visible) {
                                Button("제거", role: .destructive) { state.perform("remove", [state.host]) }
                            } message: { Text("CLI에서 로그아웃하지 않습니다.") }
                    }
                    if state.busy { ProgressView("처리 중…").controlSize(.small) }
                }
                DisclosureGroup("자체 호스팅 GitLab 추가", isExpanded: $addingHost) {
                    HStack {
                        TextField("호스트 이름", text: $state.addition, prompt: Text("git.example.com"))
                            .onSubmit { state.addHost() }
                        Button("추가") { state.addHost() }
                            .disabled(state.addition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Text("신뢰하는 HTTPS 호스트만 등록하세요. 등록만으로는 서버에 접속하지 않습니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !state.message.isEmpty { Text(state.message).textSelection(.enabled) }
            } header: { Text("Git 계정") }
            .onAppear { state.perform("list") }
            .onWorkbenchRefresh { state.perform("list") }
            Section {
                if state.installed {
                    accountActions
                } else if state.listing.tools != nil {
                    HStack {
                        Button("\(state.tool) 설치…") { installCLI=true }
                            .confirmationDialog("Homebrew로 \(state.tool)을 설치할까요?",isPresented:$installCLI,titleVisibility:.visible) {
                                Button("설치"){state.perform("install-cli",[state.host,"--approve"])}
                            } message: { Text("brew install --formula \(state.tool)\n필수 저장소 연결 전에도 설치할 수 있습니다. 의존성이 추가될 수 있습니다.") }
                        Button("패키지 관리", action:packages)
                        Link("Homebrew 안내",destination:URL(string:"https://brew.sh/ko/")!)
                    }
                }
                LabeledContent("저장소 API", value: state.account.access ?? "미확인")
                LabeledContent("SSH · 기본 키와 에이전트", value: state.sshResult.isEmpty ? "미확인" : state.sshResult)
                HStack {
                    Button("SSH 연결 확인") { state.perform("ssh", [state.host]) }
                    Button("SSH 키 관리", action: ssh)
                    Spacer()
                    Button("원격 저장소 보기") { remote(state.host) }
                }
                Text("SSH는 기존 호스트 지문으로만 검사합니다. CLI 인증과 별개이며 목록 조회가 개별 저장소의 복제·쓰기 권한을 보장하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("로그인 및 접근 권한") }
            authorSection
        }
        .disabled(state.busy)
    }

    @ViewBuilder private var accountActions: some View {
        let active = state.account.active ?? ""
        LabeledContent(state.tool + (active.isEmpty ? "" : " · @" + active), value: state.account.auth ?? "미확인")
        HStack {
            Button("계정 및 접근 확인") { state.check() }
            Button(active.isEmpty ? "브라우저 로그인…" : "다른 계정으로 로그인…") { login = true }
                .confirmationDialog("\(state.host)에 로그인할까요?", isPresented: $login, titleVisibility: .visible) {
                    Button("터미널에서 계속") { state.perform("terminal", [state.host]) }
                } message: {
                    Text("CLI의 브라우저 인증을 사용합니다. 키체인을 사용할 수 없으면 CLI가 평문으로 저장할 수 있습니다. GitLab은 호스트당 한 계정이며 재로그인 시 교체됩니다. 자체 서버는 OAuth 앱 설정이 필요할 수 있습니다.")
                }
            let other = (state.account.users ?? []).filter { $0 != active }
            if !other.isEmpty {
                Menu("계정 전환") {
                    ForEach(other, id: \.self) { user in
                        Button("@" + user) { state.check("switch", user: user) }
                    }
                }.fixedSize()
            }
            if !active.isEmpty {
                Button("로그아웃…") { logout = true }
                    .confirmationDialog("\(state.host) \(active) 로컬 로그아웃", isPresented: $logout, titleVisibility: .visible) {
                        Button("로그아웃", role: .destructive) { state.check("logout", user: active) }
                    } message: { Text("이 Mac의 CLI 자격 증명을 제거합니다. HTTPS 인증에 영향을 줄 수 있습니다. 서버 토큰은 취소하지 않습니다.") }
            }
        }
        if state.host == "github.com" && !active.isEmpty {
            Button("GitHub SSH 관리 권한 승인…") { grantSSH = true }
                .confirmationDialog("@\(active)에 SSH 공개키 관리 권한을 추가할까요?", isPresented: $grantSSH, titleVisibility: .visible) {
                    Button("터미널에서 계속") { state.perform("terminal-ssh", [state.host, active]) }
                } message: {
                    Text("GitHub CLI에 SSH 공개키 조회·등록·삭제 권한(admin:public_key)을 부여합니다. 이 단계에서는 키를 변경하지 않습니다.")
                }
        }
    }

    private var authorSection: some View {
        Section {
            Picker("적용 범위", selection: Binding(get: { state.project }, set: { state.selectProject($0) })) {
                Text("전역 · 이 Mac의 사용자").tag("")
                ForEach(state.listing.projects ?? [], id: \.self) { path in Text(path).tag(path) }
            }
            authorRow("이름", key: "name", text: $state.name, stored: state.author.name)
            authorRow("이메일", key: "email", text: $state.email, stored: state.author.email)
            Text("선택한 설정 파일의 값만 표시합니다. 저장소에 지정한 값이 전역보다 우선하며, 변경은 이후 커밋에만 적용됩니다. 로그인 계정에는 영향을 주지 않습니다.")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("Git 커밋 작성자") }
    }

    private func authorRow(_ label: String, key: String, text: Binding<String>, stored: String?) -> some View {
        let canSave = stored != nil && !text.wrappedValue.isEmpty && text.wrappedValue != stored
        let save = {
            if canSave { state.perform("set", [state.project, key], input: text.wrappedValue) }
        }
        return HStack {
            TextField(label, text: text).onSubmit(save)
            Button("저장", action: save)
                .accessibilityLabel("\(label) 저장")
                .disabled(!canSave)
            if !state.project.isEmpty {
                Button("로컬 지정 해제") { state.perform("inherit", [state.project, key]) }
                    .accessibilityLabel("\(label) 로컬 지정 해제")
                    .disabled(stored?.isEmpty != false)
            }
        }
    }
}
