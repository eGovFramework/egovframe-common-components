import SwiftUI
import AppKit

@MainActor func openSourcetree(_ path:String) {
    let workspace = NSWorkspace.shared
    guard let app = workspace.urlForApplication(withBundleIdentifier:"com.torusknot.SourceTreeNotMAS") ?? workspace.urlForApplication(withBundleIdentifier:"com.torusknot.SourceTree") else {
        let alert = NSAlert()
        alert.messageText = "Sourcetree 설치를 확인하세요."
        alert.runModal()
        return
    }
    workspace.open([URL(fileURLWithPath:path)],withApplicationAt:app,configuration:.init()) { _, error in
        if let error { DispatchQueue.main.async { NSAlert(error:error).runModal() } }
    }
}

private struct CloneOptions:Decodable {
    let root:String, groups:[String], hosts:[String], lfs:Bool
}

private struct CloneRequest:Encodable {
    var url = "", branch = "", name = "", group = "personal", custom = "", helper = "", confirmed = ""
    var shallow = false, modules = false
    var kind, sha: String?
}

private struct CloneResult:Decodable {
    let path:String, host:String, auth:String, group:String, lfs:Bool, usesLFS:Bool?
}

struct ClonePanel:View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var request:CloneRequest
    @ViewState private var options:CloneOptions?
    @ViewState private var preview:CloneResult?
    @ViewState private var result:CloneResult?
    @ViewState private var busy = false
    @ViewState private var error = ""
    @ViewState private var host = ""
    @ViewState private var repository = ""
    @ViewState private var ssh = false
    @FocusState private var addressFocused: Bool
    @ViewState private var reload = 0
    let refresh:()->Void
    let openProject:(String)->Void

    init(url:String,branch:String,kind:String?,sha:String?,category:String?,refresh:@escaping ()->Void,openProject:@escaping (String)->Void) {
        _request = ViewState(initialValue:CloneRequest(url:url,branch:branch,group:category ?? "",kind:kind,sha:sha))
        self.refresh = refresh
        self.openProject = openProject
    }

    private var source: String {
        (host.isEmpty ? request.url : repository).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var revision: String {
        guard let sha = request.sha else { return request.branch.isEmpty ? "기본 브랜치" : request.branch }
        return (request.kind == "tag" ? "태그 " : "브랜치 ") + request.branch + " · " + sha
    }

    private var address:String {
        let path = source
        if request.sha != nil && ssh { return "ssh://git@" + path.dropFirst("https://".count) }
        if host.isEmpty || path.isEmpty { return path }
        return (ssh ? "ssh://git@" : "https://") + host + "/" + path + (path.hasSuffix(".git") ? "" : ".git")
    }

    private var helper:String {
        guard address.hasPrefix("https://"),let domain = URL(string:address)?.host?.lowercased() else {return ""}
        if domain == "github.com" {return "gh"}
        if domain == "gitlab.com" || options?.hosts.contains(domain) == true {return "glab"}
        return ""
    }

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(result == nil ? "저장소 복제" : "복제 완료").font(.title2.bold())
            if let result {
                Text(result.path).textSelection(.enabled)
                if result.usesLFS == true {
                    Text("LFS 사용 · \(result.lfs ? "설치됨" : "설치 필요"). 포인터만 받았습니다. 저장소의 LFS 서버를 검토한 뒤 git lfs pull을 실행하세요.").foregroundStyle(.orange)
                } else { Text("LFS 속성 없음").foregroundStyle(.secondary) }
                HStack {
                    Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:result.path)]) }
                    Button("Sourcetree로 열기") { openSourcetree(result.path) }
                }
            } else if let options {
                fields(options).disabled(busy)
            } else if error.isEmpty {
                ProgressView("복제 설정 불러오는 중…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !error.isEmpty {
                ScrollView {
                    Text(verbatim: error).foregroundStyle(.red).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 100)
            }
            HStack {
                if busy { ProgressView().controlSize(.small); Text(request.confirmed.isEmpty ? "확인 중…" : "복제 중…") }
                if !error.isEmpty {
                    if options == nil {
                        Button("다시 시도") { error = ""; reload += 1 }
                    } else if request.sha != nil {
                        Button("원격 새로고침") { dismiss(); refresh() }
                    }
                }
                Spacer()
                Button(result == nil ? "취소" : "닫기") { dismiss() }.keyboardShortcut(.cancelAction)
                if let result {
                    Button("프로젝트 열기") { dismiss(); openProject(result.path) }.keyboardShortcut(.defaultAction)
                } else if options != nil {
                    Button("복제 내용 확인…") { run(false) }.keyboardShortcut(.defaultAction)
                        .disabled(source.isEmpty)
                }
            }.disabled(busy)
        }
        .padding(20).frame(width:580,height:result == nil && (options != nil || error.isEmpty) ? 610 : nil)
        .interactiveDismissDisabled(busy)
        .task(id:reload) {
            do {
                let value = try await Task.detached {
                    try JSONDecoder().decode(CloneOptions.self,from:queryData("git-clone",["options"]))
                }.value
                try Task.checkCancellation()
                options = value
            } catch { self.error = error.localizedDescription }
        }
        .alert("이 위치에 새로 복제할까요?",isPresented:Binding(get:{preview != nil},set:{if !$0 {preview = nil}}),presenting:preview) { info in
            Button("취소",role:.cancel) {}
            Button("복제") { request.group = info.group; request.confirmed = info.path; run(true) }
        } message: { info in
            Text("\(address) · \(info.auth)\n\(ProjectCategory.title(info.group)) → \(info.path)\n\(revision)\n\(request.shallow ? "최근 커밋만" : "전체 이력") · 서브모듈 \(request.modules ? "포함" : "제외")\n후크나 프로젝트 스크립트를 실행하지 않습니다.")
        }
    }

    private func fields(_ value:CloneOptions) -> some View {
        Form {
            Section {
                if request.sha == nil {
                    Picker("호스트",selection:$host) {
                        Text("직접 입력").tag("")
                        ForEach(Array(Set(value.hosts + ["github.com","gitlab.com"])).sorted(),id:\.self) { Text($0).tag($0) }
                    }
                }
                if request.sha != nil {
                    Text(verbatim:address).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    Picker("연결",selection:$ssh) { Text("HTTPS").tag(false); Text("SSH").tag(true) }.pickerStyle(.segmented)
                    Text(verbatim:revision).font(.callout.monospaced()).textSelection(.enabled)
                } else if host.isEmpty {
                    TextField("HTTPS 또는 SSH",text:$request.url,prompt:Text("git@github.com:owner/repo.git"))
                        .focused($addressFocused)
                        .onAppear { if source.isEmpty { addressFocused = true } }
                } else {
                    Picker("연결",selection:$ssh) { Text("HTTPS").tag(false); Text("SSH").tag(true) }.pickerStyle(.segmented)
                    TextField("저장소",text:$repository,prompt:Text("그룹/저장소"))
                        .focused($addressFocused)
                        .onAppear { addressFocused = true }
                }
            } header: {
                Text("원격 저장소")
            } footer: {
                let tool = helper
                Text(tool.isEmpty ? "토큰을 입력하지 마세요. SSH는 확인된 호스트 키와 기본 키 또는 에이전트를 사용합니다." : "비공개 저장소는 \(tool) 로그인 계정을 사용합니다. 토큰을 입력하지 마세요.")
            }
            Section("저장 위치") {
                Picker("분류",selection:$request.group) {
                    if request.sha == nil { Text("자동 확인").tag("") }
                    ForEach(value.groups,id:\.self) { group in Text(ProjectCategory.title(group)).tag(group) }
                }.disabled(request.sha != nil).help(ProjectCategory.guide)
                if request.group.isEmpty {
                    Text("내용 확인 시 Git 계정으로 소유자와 Fork 여부를 조회합니다. 미등록 호스트는 직접 선택하세요.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    let destination = request.custom.isEmpty ? value.root + (request.group.isEmpty ? "" : "/"+request.group) : request.custom
                    Text(verbatim: destination).lineLimit(2).truncationMode(.middle)
                        .help(destination).textSelection(.enabled)
                    Spacer()
                    if !request.custom.isEmpty { Button("기본 위치로 복원") { request.custom = "" } }
                    Button("폴더 선택…") {
                        let panel = NSOpenPanel()
                        panel.prompt = "선택"
                        panel.directoryURL = URL(fileURLWithPath: destination, isDirectory: true)
                        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                        if panel.runModal() == .OK,let url = panel.url { request.custom = url.path }
                    }
                }
                TextField("폴더 이름",text:$request.name,prompt:Text("저장소 이름 사용"))
            }
            Section {
                if request.sha == nil {
                    TextField("브랜치 또는 태그",text:$request.branch,prompt:Text("기본 브랜치"))
                }
                Toggle("최근 커밋만 받기 (깊이 1)",isOn:$request.shallow)
                Toggle("같은 서버의 직접 서브모듈 포함",isOn:$request.modules)
            } header: {
                Text("복제 옵션")
            } footer: {
                Text("Git LFS \(value.lfs ? "설치됨" : "미설치") · 복제 후 사용 여부 확인, 대용량 원본은 별도로 받습니다.")
            }
        }.formStyle(.grouped)
    }

    private func run(_ confirmed:Bool) {
        busy = true; error = ""
        var payload = request
        payload.url = address
        payload.helper = helper
        Task {
            defer { busy = false; request.confirmed = "" }
            do {
                if payload.group.isEmpty { payload.group = try await lookupProjectCategory(payload.url) }
                let input = String(decoding:try JSONEncoder().encode(payload),as:UTF8.self)
                let info = try await Task.detached {
                    try JSONDecoder().decode(CloneResult.self,from:queryData("git-clone",[confirmed ? "clone":"plan"],input:input))
                }.value
                if confirmed { result = info } else { preview = info }
            } catch { self.error = error.localizedDescription }
        }
    }
}
