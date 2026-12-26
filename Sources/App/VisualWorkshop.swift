import SwiftUI
import WebKit
import CryptoKit
import UniformTypeIdentifiers

struct VisualBrief: Codable, Equatable {
    var brand="", audience="", headline="", copy="", action="", url="", rights=""
    var medium="웹", layout="편집형", ink="#183E5B", font="system-ui"
    var author="", reviewer="", review=""
    var approved=false
    var canPublish: Bool {
        ![brand,audience,headline,copy,action,rights,author,reviewer,review].contains { $0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty } &&
        author.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() != reviewer.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() && approved
    }
    var pageSize: CGSize {
        switch medium {
        case "포스터": return CGSize(width:842,height:1191)
        case "발표자료": return CGSize(width:1280,height:720)
        default: return CGSize(width:1440,height:900)
        }
    }
    var issues:[String] {
        var result=[String]()
        if headline.count>60 { result.append("제목이 깁니다. 좁은 화면의 줄바꿈을 확인하세요.") }
        if ["혁신적인","새로운 차원","무한한 가능성","차세대","게임 체인저"].contains(where:copy.contains) { result.append("본문에 추상적인 홍보 문구가 있습니다. 실제 사용 예시와 비교하세요.") }
        if medium=="웹", !validURL { result.append("주 동작에 연결할 HTTPS 주소가 필요합니다.") }
        if !validInk { result.append("색상은 #RRGGBB 형식이어야 합니다.") }
        else if contrast < 4.5 { result.append("흰색과의 명도 대비가 4.5:1 미만입니다.") }
        return result
    }
    var validURL:Bool {
        guard let c=URLComponents(string:url) else {return false}
        return c.scheme=="https" && c.host?.isEmpty==false && c.user==nil && c.password==nil
    }
    var validInk: Bool { ink.wholeMatch(of:#/^[#][0-9A-Fa-f]{6}$/#) != nil }
    var contrast:Double {
        guard validInk,let x=Int(ink.dropFirst(),radix:16) else { return 0 }
        func component(_ n:Int) -> Double {
            let c=Double(n & 255)/255
            return c<=0.04045 ? c/12.92 : pow((c+0.055)/1.055,2.4)
        }
        return 1.05/(0.05+0.2126*component(x>>16)+0.7152*component(x>>8)+0.0722*component(x))
    }
    static func escape(_ text:String)->String {
        text.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;")
    }
    func html(_ variant:String)->String {
        let e=Self.escape
        let typography = ["system-ui","serif","monospace"].contains(font) ? font : "system-ui"
        let text="<article>\(e(copy))</article>"
        let heading="<h1>\(e(headline))</h1>"
        let button=medium=="웹" && validURL ? "<a href=\"\(e(url))\">\(e(action)) →</a>" : "<strong>\(e(action))</strong>"
        let main=variant=="편집형" ? "\(heading)<section>\(text)\(button)</section>" : "<section>\(heading)\(button)</section>\(text)"
        let height=medium=="웹" ? "100vh" : "\(Int(pageSize.height))px"
        return """
        <!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <title>\(e(brand)) · \(e(headline))</title><style>
        :root{--ink:\(validInk ? ink : "#183E5B")}*{box-sizing:border-box}body{margin:0;color:var(--ink);background:white;font-family:\(typography);word-break:keep-all;overflow-wrap:anywhere}
        header{display:flex;justify-content:space-between;gap:1em;font-size:clamp(14px,1.4vw,22px);border-bottom:2px solid;padding-bottom:1em}
        main{min-height:\(height);padding:5vw 7vw;display:flex;flex-direction:column;justify-content:space-between;gap:4vw}
        h1{font-size:clamp(36px,7vw,118px);font-weight:750;letter-spacing:-.05em;line-height:1.09;margin:.35em 0;white-space:pre-line}
        article{white-space:pre-line;font:normal clamp(17px,2vw,30px)/1.6 system-ui;max-width:52ch}
        section{display:grid;grid-template-columns:minmax(0,3fr) minmax(0,2fr);align-items:end;gap:5vw}
        a,strong{font-size:clamp(18px,2.3vw,34px);color:inherit;line-height:1.35}a:focus-visible{outline:3px solid;outline-offset:6px}
        .contrast{color:white;background:var(--ink)}.contrast section{display:block}.contrast article{border-top:1px solid;padding-top:1em;margin-left:auto}
        @media(max-width:640px){section{display:block}article{margin:1em 0}main{padding:8vw 6vw;min-height:auto}header{flex-wrap:wrap}}
        @media print{*{print-color-adjust:exact}main{break-inside:avoid}}
        </style></head><body><main class="\(variant=="편집형" ? "editorial":"contrast")"><header><b>\(e(brand))</b><span>\(e(audience))</span></header>\(main)</main></body></html>
        """
    }
}

private struct VisualRenderer:NSViewRepresentable {
    let html:String
    final class Delegate:NSObject, WKNavigationDelegate {
        var last=""
        func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
            decisionHandler(action.request.url?.scheme == "about" ? .allow : .cancel)
        }
    }
    func makeCoordinator()->Delegate { Delegate() }
    func makeNSView(context:Context)->WKWebView {
        let configuration=WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript=false
        let web=WKWebView(frame:.zero,configuration:configuration)
        web.navigationDelegate=context.coordinator
        return web
    }
    func updateNSView(_ web:WKWebView,context:Context) {
        if html != context.coordinator.last { context.coordinator.last=html; web.loadHTMLString(html,baseURL:nil) }
    }
}

struct VisualWorkshop: View {
    let project:String?
    @ViewState private var brief=VisualBrief()
    @ViewState private var history:[VisualBrief]=[]
    @ViewState private var width=768
    @ViewState private var comparing=false
    @ViewState private var message=""
    @ViewState private var outputting=false
    private var key:String {
        "design."+SHA256.hash(data:Data((project ?? "local").utf8)).map { String(format:"%02x",$0) }.joined()
    }
    var body:some View {
        HSplitView {
            Form {
                Section(project.map { URL(fileURLWithPath:$0).lastPathComponent } ?? "이 Mac · 개인 작업") {
                    Picker("매체",selection:$brief.medium) { ForEach(["웹","포스터","발표자료"],id:\.self){ Text($0) } }
                    TextField("브랜드",text:$brief.brand); TextField("독자",text:$brief.audience)
                    TextField("제목",text:$brief.headline,axis:.vertical)
                    TextEditor(text:$brief.copy).frame(minHeight:90).accessibilityLabel("본문")
                    TextField("핵심 행동·일정",text:$brief.action)
                    if brief.medium=="웹" { TextField("연결할 HTTPS 주소",text:$brief.url) }
                    TextField("서체·원고 사용 근거",text:$brief.rights)
                }
                Section("시각 기준") {
                    Picker("글꼴",selection:$brief.font) { Text("시스템").tag("system-ui");Text("명조").tag("serif");Text("고정폭").tag("monospace") }
                    TextField("색상",text:$brief.ink)
                    Text(String(format:"명도 대비 %.2f:1",brief.contrast))
                    ForEach(brief.issues,id:\.self){ Text($0).foregroundStyle(.orange) }
                }
                Section("제작 및 교차 검토") {
                    TextField("제작자",text:$brief.author); TextField("검토자",text:$brief.reviewer)
                    TextField("검토 위치·근거·수정 제안",text:$brief.review,axis:.vertical)
                    Toggle("렌더링과 사용 권리 확인",isOn:$brief.approved)
                    Button("작업 판본 저장") { save() }
                    Menu("저장한 판본 \(history.count)개") {
                        ForEach(history.indices,id:\.self) { index in
                            let v=history[index]
                            Menu("\(history.count-index) · \(v.brand) · \(v.headline)") {
                                Button("전체 복귀") { brief=v }
                                Button("스타일만 채택") { brief.font=v.font;brief.ink=v.ink;brief.layout=v.layout }
                                Button("원고만 채택") { brief.headline=v.headline; brief.copy=v.copy;brief.action=v.action;brief.url=v.url }
                            }
                        }
                    }.disabled(history.isEmpty)
                    Menu("확정본 내보내기") {
                        ForEach(["html","pdf","png","json"],id:\.self) { ext in Button(ext.uppercased()) { export(ext) } }
                    }.disabled(!brief.canPublish || brief.contrast<4.5 || (brief.medium=="웹" && !brief.validURL) || outputting)
                    if !message.isEmpty { Text(message).textSelection(.enabled) }
                }
            }.formStyle(.grouped).frame(minWidth:280,idealWidth:350,maxWidth:440)
            VStack(alignment:.leading) {
                Picker("방향",selection:$brief.layout) { Text("편집형").tag("편집형");Text("대비형").tag("대비형") }.pickerStyle(.segmented)
                HStack {
                    Toggle("두 안 비교",isOn:$comparing)
                    if brief.medium=="웹" { Picker("폭",selection:$width) { ForEach([390,768,1440],id:\.self){ Text("\($0) px").tag($0) } }.labelsHidden() }
                }
                if brief.headline.isEmpty {
                    ContentUnavailableView("실제 원고로 시작하세요",systemImage:"textformat",description:Text("제목과 독자, 본문을 넣고 두 방향을 비교하세요."))
                } else {
                    ScrollView([.vertical,.horizontal]) {
                        HStack(alignment:.top) {
                            ForEach(comparing ? ["편집형","대비형"] : [brief.layout],id:\.self) { variant in
                                VisualRenderer(html:brief.html(variant)).frame(width:brief.medium=="웹" ? CGFloat(width):brief.pageSize.width,height:brief.pageSize.height)
                            }
                        }
                    }
                }
            }.padding().frame(minWidth:265,maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        }.task(id:key) {
            history = (UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode([VisualBrief].self,from:$0) }) ?? []
            brief=history.first ?? VisualBrief()
        }.onChange(of:brief) { old,new in
            var previous=old;previous.approved=new.approved
            if previous != new { brief.approved=false }
        }
    }
    private func save() {
        do {
            let next=Array(([brief]+history.filter{$0 != brief}).prefix(20))
            let data=try JSONEncoder().encode(next)
            guard data.count<1_000_000 else { throw SprintIssue("저장할 원고가 너무 큽니다.") }
            UserDefaults.standard.set(data,forKey:key);history=next;message="판본 저장됨"
        } catch { message=error.localizedDescription }
    }
    private func export(_ ext:String) {
        let panel=NSSavePanel();panel.nameFieldStringValue="design."+ext
        if let type=UTType(filenameExtension:ext) { panel.allowedContentTypes=[type] }
        guard panel.runModal() == .OK, let url=panel.url else { return }
        let value=brief
        outputting=true
        Task {
            defer { outputting=false }
            do {
                let data:Data
                switch ext {
                case "json":data=try JSONEncoder().encode(value)
                case "html":data=Data(value.html(value.layout).utf8)
                default: data=try await VisualOutput.render(value,format:ext,width:width)
                }
                try data.write(to:url,options:.atomic);message="저장 완료 · "+url.lastPathComponent
            } catch { message=error.localizedDescription }
        }
    }
}

@MainActor enum VisualOutput {
    static func render(_ brief:VisualBrief,format:String,width:Int) async throws -> Data {
        let frame=CGRect(origin:.zero,size:brief.medium=="웹" ? CGSize(width:width,height:900) : brief.pageSize)
        let config=WKWebViewConfiguration();config.websiteDataStore = .nonPersistent()
        let web=WKWebView(frame:frame,configuration:config)
        web.loadHTMLString(brief.html(brief.layout),baseURL:nil)
        for _ in 0..<100 {
            if !web.isLoading && web.url != nil { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        guard !web.isLoading, let rect=try await web.evaluateJavaScript("[document.documentElement.scrollWidth,document.documentElement.scrollHeight,document.querySelector('h1').innerText.length]") as? [Int],rect.count==3,rect[2]>0,rect[0]<=Int(frame.width),rect[1]<=10000 else { throw SprintIssue("렌더링 또는 가로 넘침을 확인하세요.") }
        guard brief.medium=="웹" || rect[1]<=Int(frame.height) else { throw SprintIssue("한 페이지를 넘었습니다. 원고 길이를 줄이세요.") }
        web.setFrameSize(.init(width:frame.width,height:CGFloat(rect[1])))
        if format=="pdf" { return try await web.pdf() }
        let image=try await web.takeSnapshot(configuration:nil)
        guard let raw=image.tiffRepresentation,let png=NSBitmapImageRep(data:raw)?.representation(using:.png,properties:[:]) else { throw SprintIssue("PNG 변환 실패") }
        return png
    }
}
