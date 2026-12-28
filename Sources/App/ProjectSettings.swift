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
        panel.message = "개인, 업무, 기여 프로젝트를 보관할 상위 폴더를 선택하세요."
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
                    try JSONDecoder().decode(ProjectLocation.self,from:queryData("studio",["root"]+args))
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
                    WBIcon("folder.fill",size:42)
                    VStack(alignment:.leading,spacing:4) {
                        HStack {
                            Text("기본 프로젝트 폴더").font(.headline)
                            if let current=locations.current { WBBadge(current.custom ? "사용자 지정" : "기본값") }
                        }
                        Text(locations.current?.root ?? (locations.busy ? "위치 확인 중…" : "폴더 확인 필요"))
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
                Text("기본 위치는 개인(personal), 업무(si), 기여(public)입니다. 원격 분류를 갱신해도 기존 폴더는 이동하지 않습니다.")
            }.disabled(locations.busy)
            if !locations.error.isEmpty {
                WBNotice(locations.error,symbol:"exclamationmark.triangle",tint:.orange)
                Button("다시 확인"){locations.update()}.disabled(locations.busy)
            }
            EnergyBudgetSection()
            AdvancedFeaturesSection()
        }.formStyle(.grouped).frame(width:540,height:520)
         .onAppear {locations.update()}
    }
}

/// 고급 기능 스위치. 꺼져 있으면 전문·고급 화면이 사이드바·메뉴에서 감춰진다.
/// 검색(⌘K)과 단축키·고정·즐겨찾기는 영향을 받지 않는다.
struct AdvancedFeaturesSection: View {
    @AppStorage("advancedFeatures") private var advanced = true
    var body: some View {
        Section {
            Toggle("고급 기능 표시", isOn: $advanced)
            Text(advanced
                ? "회로·PCB, 디자인, 책 만들기, 워크트리, 파일 무결성, 원격 SSH 등 전문 화면이 사이드바에 표시됩니다."
                : "전문·고급 화면이 사이드바와 메뉴에서 감춰집니다. 검색(⌘K)으로는 항상 접근할 수 있습니다.")
                .font(.callout).foregroundStyle(.secondary)
        } header: {
            Text("기능")
        }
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
            HStack(spacing:12) {
                WBIcon("folder.badge.plus",size:42)
                VStack(alignment:.leading,spacing:3) {
                    Text("새 프로젝트").font(.title2.bold())
                    Text("생성 위치와 파일을 확인한 뒤에만 폴더를 만듭니다.").foregroundStyle(.secondary)
                }
            }
            Divider()
            Form {
                TextField("이름",text:$draft.name,prompt:Text("예: order-api")).textFieldStyle(.roundedBorder)
                    .focused($nameFocused).onAppear {nameFocused=true}
                Picker("분류",selection:$draft.group) {
                    Text("개인").tag("personal")
                    Text("업무").tag("si")
                    Text("기여").tag("public")
                }.pickerStyle(.segmented)
                Picker("템플릿",selection:$draft.kind) {
                    ForEach(draft.templates,id:\.self){key in Text(names[key] ?? key).tag(key)}
                }
            }
            if !draft.name.isEmpty && !draft.valid {
                WBNotice("영문 소문자로 시작해 소문자, 숫자, 하이픈을 50자 이내로 입력하세요.",symbol:"exclamationmark.triangle",tint:.orange)
            }
            if let root=locations.current?.root {
                VStack(alignment:.leading,spacing:6) {
                    WBSectionTitle("생성 위치",symbol:"folder")
                    Text(verbatim:root+"/"+draft.group+"/"+(draft.valid ? draft.name : ""))
                        .font(.callout.monospaced()).lineLimit(3).truncationMode(.middle).textSelection(.enabled)
                }.frame(maxWidth:.infinity,alignment:.leading).wbSurface()
            } else if locations.busy { ProgressView("폴더 확인 중…") }
            else {
                WBNotice("기본 프로젝트 폴더에 접근할 수 없습니다.",symbol:"folder.badge.questionmark",tint:.orange)
                HStack {
                    Button("폴더 선택…"){locations.choose()}
                    Button("다시 확인"){locations.update()}
                }
            }
            if !draft.error.isEmpty {WBNotice(draft.error,symbol:"exclamationmark.triangle",tint:.orange)}
            HStack {
                if draft.busy {ProgressView().controlSize(.small)}
                Spacer()
                Button("취소"){done(nil)}.keyboardShortcut(.cancelAction)
                Button("생성 내용 확인…"){draft.plan()}.keyboardShortcut(.defaultAction)
                    .disabled(!draft.valid || locations.current == nil || locations.busy)
            }
        }.padding(24).frame(width:480).background(Color(nsColor:.windowBackgroundColor))
         .disabled(draft.busy).interactiveDismissDisabled(draft.busy)
         .confirmationDialog("이 위치에 프로젝트를 만들까요?",isPresented:$draft.confirmation,titleVisibility:.visible){
            Button("생성"){draft.create {done($0)}}
            Button("취소",role:.cancel){}
         } message:{Text(draft.details)}
    }
}
