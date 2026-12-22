import SwiftUI
import AppKit

struct ProjectLocation: Decodable {
    let root:String
    let custom:Bool
}

@MainActor final class Locations: ObservableObject {
    @Published var current:ProjectLocation?
    @Published var busy = false
    @Published var error = ""
    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "기본 폴더로 사용"
        panel.message = "개인, SI, 공공기관 프로젝트를 보관할 상위 폴더를 선택하세요."
        if let root = current?.root {panel.directoryURL = URL(fileURLWithPath:root)}
        if panel.runModal() == .OK, let path = panel.url?.resolvingSymlinksInPath().path {
            update(["set",path])
        }
    }
    func update(_ args:[String] = []) {
        guard !busy else {return}
        busy = true
        error = ""
        Task {
            defer {busy = false}
            do {
                current = try await Task.detached {
                    try JSONDecoder().decode(ProjectLocation.self,from:Data(query("studio",["root"]+args).utf8))
                }.value
            } catch {
                self.error = error.localizedDescription
                if args.isEmpty {current = nil}
            }
        }
    }
}

struct ProjectSettings:View {
    @ObservedObject var locations:Locations
    var body:some View {
        Form {
            Section {
                HStack(spacing:12) {
                    Image(systemName:"folder.fill").font(.largeTitle).foregroundStyle(Color.accentColor)
                    VStack(alignment:.leading,spacing:4) {
                        Text("기본 프로젝트 폴더").font(.headline)
                        Text(locations.current?.root ?? "폴더 확인 필요")
                            .foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    }
                    Spacer()
                    Button("변경…"){locations.choose()}
                }.padding(.vertical,4)
                HStack {
                    Button("기본값 복원"){locations.update(["reset"])}.disabled(locations.current?.custom == false)
                    Spacer()
                    if locations.busy {ProgressView().controlSize(.small)}
                    if let root = locations.current?.root {
                        Button("Finder에서 열기"){NSWorkspace.shared.open(URL(fileURLWithPath:root))}
                            .disabled(!FileManager.default.fileExists(atPath:root))
                    }
                }
            } footer:{
                Text("선택한 폴더 아래 personal, si, public에서 프로젝트를 찾습니다. 경로를 바꿔도 기존 파일은 이동하지 않습니다.")
            }
            if !locations.error.isEmpty {Label(locations.error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)}
        }.formStyle(.grouped).frame(minWidth:480,idealWidth:520,minHeight:260,idealHeight:300).disabled(locations.busy)
         .onAppear {locations.update()}
    }
}

@MainActor final class ProjectDraft:ObservableObject {
    @Published var group = "personal" {
        didSet { if !templates.contains(kind) {kind = "java"} }
    }
    @Published var kind = "java"
    @Published var name = ""
    @Published var busy = false
    @Published var error = ""
    @Published var confirmation = false
    @Published var details = ""
    private var pending = [String]()
    var templates:[String] {["java","node","python"] + (group=="personal" ? [] : ["egov","spring"])}
    var valid:Bool {name.range(of:"^[a-z][a-z0-9-]{0,49}$",options:.regularExpression) != nil}
    var command:[String] { [["egov","spring"].contains(kind) ? "delivery":"projects","plan",group+"-"+kind,"--stdin"] }
    struct Response:Decodable {let token,message:String}
    func plan() {
        guard valid && !busy else {return}
        let args = command, input = name
        busy = true
        error = ""
        Task {
            defer {busy=false}
            do {
                let result = try await Task.detached {
                    try JSONDecoder().decode(Response.self,from:Data(query("studio",args,input:input).utf8))
                }.value
                details = result.message
                pending = [args[0],"apply",args[2],result.token,"--stdin"]
                confirmation = true
            } catch {self.error = error.localizedDescription}
        }
    }
    func create(_ done:@escaping (String)->Void) {
        guard !busy && !pending.isEmpty else {return}
        let args=pending, input=name
        pending=[]
        busy=true
        Task {
            defer {busy=false}
            do {
                _ = try await Task.detached {try query("studio",args,input:input)}.value
                done(input)
            } catch {self.error=error.localizedDescription}
        }
    }
}

struct NewProject:View {
    @ObservedObject var locations:Locations
    @StateObject private var draft=ProjectDraft()
    @FocusState private var nameFocused:Bool
    let done:(String?)->Void
    let names = ["java":"Java · Maven","node":"Node.js · pnpm","python":"Python","egov":"eGovFrame","spring":"Spring Boot"]
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Label("새 프로젝트",systemImage:"folder.badge.plus").font(.title2.bold())
            Form {
                TextField("이름",text:$draft.name,prompt:Text("예: order-api")).textFieldStyle(.roundedBorder)
                    .focused($nameFocused).onAppear {nameFocused=true}
                Picker("영역",selection:$draft.group) {
                    Text("개인").tag("personal")
                    Text("SI").tag("si")
                    Text("공공기관").tag("public")
                }.pickerStyle(.segmented)
                Picker("템플릿",selection:$draft.kind) {
                    ForEach(draft.templates,id:\.self){key in Text(names[key] ?? key).tag(key)}
                }
            }
            if let root=locations.current?.root {
                Label(root+"/"+draft.group+"/"+draft.name,systemImage:"folder").foregroundStyle(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            } else {Text("설정에서 기본 프로젝트 폴더를 확인하세요.")}
            if !draft.name.isEmpty && !draft.valid {Text("영문 소문자로 시작해 소문자, 숫자, 하이픈을 50자 이내로 입력하세요.").foregroundStyle(.secondary)}
            if !draft.error.isEmpty {Text(draft.error).foregroundStyle(.red)}
            HStack {
                if draft.busy {ProgressView().controlSize(.small)}
                Spacer()
                Button("취소"){done(nil)}.keyboardShortcut(.cancelAction)
                Button("생성 내용 확인…"){draft.plan()}.keyboardShortcut(.defaultAction)
                    .disabled(!draft.valid || locations.current == nil || locations.busy)
            }
        }.padding(24).frame(width:480).disabled(draft.busy).interactiveDismissDisabled(draft.busy)
         .confirmationDialog("이 위치에 프로젝트를 만들까요?",isPresented:$draft.confirmation,titleVisibility:.visible){
            Button("생성"){draft.create {done($0)}}
            Button("취소",role:.cancel){}
         } message:{Text(draft.details)}
    }
}
