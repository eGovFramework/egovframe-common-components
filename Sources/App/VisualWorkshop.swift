import SwiftUI
import Foundation
import ImageIO
import WebKit
import CryptoKit
import UniformTypeIdentifiers

struct VisualBrief: Codable, Equatable {
    var brand="", audience="", headline="", copy="", action="", url="", rights=""
    var medium="웹", layout="편집형", ink="#183E5B", font="system-ui"
    var author="", reviewer="", review=""
    var approved=false
    // 이미지: 파일 경로는 저장하지 않고 프로젝트별 자산 저장소의 내용 해시(imageID)만 가진다.
    var imageID="", imageAlt="", imageCrop="중앙", imageRights=""
    var imageDecorative=false
    enum CodingKeys:String,CodingKey {
        case brand,audience,headline,copy,action,url,rights,medium,layout,ink,font,author,reviewer,review,approved
        case imageID,imageAlt,imageCrop,imageRights,imageDecorative
    }
    static let crops=["중앙","상단","하단","전체"]
    var hasImage:Bool { !imageID.isEmpty }
    /// 이미지가 있을 때 대체 텍스트(또는 장식 지정)와 이미지 사용 권리가 모두 필요하다.
    var imageReady:Bool {
        guard hasImage else { return true }
        let alt=imageAlt.trimmingCharacters(in:.whitespacesAndNewlines)
        return VisualAssetStore.validID(imageID) && !imageRights.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && (imageDecorative || !alt.isEmpty)
    }
    var canPublish: Bool {
        ![brand,audience,headline,copy,action,rights,author,reviewer,review].contains { $0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty } &&
        author.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() != reviewer.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() && approved && imageReady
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
        if hasImage {
            if !imageDecorative, imageAlt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { result.append("이미지의 대체 텍스트를 쓰거나 장식용으로 지정하세요.") }
            if imageAlt.count>150 { result.append("대체 텍스트가 깁니다. 핵심만 남기세요.") }
            if imageRights.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { result.append("이미지 사용 권리·출처가 필요합니다.") }
        }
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
    static func mime(_ d:Data)->String? {
        if d.starts(with:[0x89,0x50,0x4E,0x47]) { return "image/png" }
        if d.starts(with:[0xFF,0xD8,0xFF]) { return "image/jpeg" }
        return nil
    }
    private func figure(type:String,base64:String)->String {
        let fit:String
        switch imageCrop {
        case "전체": fit="contain;object-position:center"
        case "상단": fit="cover;object-position:top"
        case "하단": fit="cover;object-position:bottom"
        default: fit="cover;object-position:center"
        }
        let alt=imageDecorative ? "" : Self.escape(imageAlt)
        return "<figure><img src=\"data:\(type);base64,\(base64)\" alt=\"\(alt)\" style=\"object-fit:\(fit)\"></figure>"
    }
    /// image: 프로젝트 자산 저장소에서 읽은 가공 완료 이미지. nil이면 이미지 없이(누락 포함) 렌더링한다.
    func html(_ variant:String,image:Data?=nil)->String {
        guard hasImage, let image, let type=Self.mime(image) else { return build(variant,picture:"") }
        return build(variant,picture:figure(type:type,base64:image.base64EncodedString()))
    }
    /// 미리보기용: 이미 인코딩해 둔 이미지를 재사용해 입력할 때마다 base64를 다시 만들지 않는다.
    func html(_ variant:String,payload:VisualImagePayload?)->String {
        guard hasImage, let payload, payload.id == imageID else { return build(variant,picture:"") }
        return build(variant,picture:figure(type:payload.mime,base64:payload.base64))
    }
    private func build(_ variant:String,picture:String)->String {
        let e=Self.escape
        // 발표자료(1280x720)는 그림이 있을 때만 여백·제목 크기를 줄여 한 장에 담는다.
        let compact = !picture.isEmpty && medium=="발표자료"
        let imageHeight=medium=="웹" ? "clamp(180px,32vw,420px)" : "\(Int(pageSize.height*0.28))px"
        let typography = ["system-ui","serif","monospace"].contains(font) ? font : "system-ui"
        let text="<article>\(e(copy))</article>"
        let heading="<h1>\(e(headline))</h1>"
        let button=medium=="웹" && validURL ? "<a href=\"\(e(url))\">\(e(action)) →</a>" : "<strong>\(e(action))</strong>"
        // 편집형: 제목 아래에 이미지, 대비형: 이미지가 맨 위.
        let main=variant=="편집형" ? "\(heading)\(picture)<section>\(text)\(button)</section>" : "\(picture)<section>\(heading)\(button)</section>\(text)"
        let height=medium=="웹" ? "100vh" : "\(Int(pageSize.height))px"
        return """
        <!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <title>\(e(brand)) · \(e(headline))</title><style>
        :root{--ink:\(validInk ? ink : "#183E5B")}*{box-sizing:border-box}body{margin:0;color:var(--ink);background:white;font-family:\(typography);word-break:keep-all;overflow-wrap:anywhere}
        header{display:flex;justify-content:space-between;gap:1em;font-size:clamp(14px,1.4vw,22px);border-bottom:2px solid;padding-bottom:1em}
        main{min-height:\(height);padding:5vw 7vw;display:flex;flex-direction:column;justify-content:space-between;gap:4vw}
        h1{font-size:clamp(36px,7vw,118px);font-weight:750;letter-spacing:-.05em;line-height:1.09;margin:.35em 0;white-space:pre-line}
        article{white-space:pre-line;font:normal clamp(17px,2vw,30px)/1.6 system-ui;max-width:52ch}
        section{display:grid;grid-template-columns:minmax(0,3fr) minmax(0,2fr);align-items:end;gap:5vw}
        a,strong{font-size:clamp(18px,2.3vw,34px);color:inherit;line-height:1.35}a:focus-visible{outline:3px solid;outline-offset:6px}
        figure{margin:0}img{display:block;width:100%;height:\(imageHeight);background:rgba(0,0,0,.06)}
        .contrast{color:white;background:var(--ink)}.contrast section{display:block}.contrast article{border-top:1px solid;padding-top:1em;margin-left:auto}
        @media(max-width:640px){img{height:56vw}section{display:block}article{margin:1em 0}main{padding:8vw 6vw;min-height:auto}header{flex-wrap:wrap}}
        .compact{padding:3vw 5vw;gap:2vw}.compact h1{font-size:clamp(32px,5vw,84px);margin:.2em 0}.compact img{height:\(Int(pageSize.height*0.26))px}.compact header{padding-bottom:.6em}
        @media print{*{print-color-adjust:exact}main{break-inside:avoid}}
        </style></head><body><main class="\(variant=="편집형" ? "editorial":"contrast")\(compact ? " compact" : "")"><header><b>\(e(brand))</b><span>\(e(audience))</span></header>\(main)</main></body></html>
        """
    }
}

// 이미지 필드가 없는 기존 저장본·JSON도 그대로 읽는다.
extension VisualBrief {
    init(from decoder:Decoder) throws {
        self.init()
        let c=try decoder.container(keyedBy:CodingKeys.self)
        func s(_ k:CodingKeys,_ v:String) throws -> String { try c.decodeIfPresent(String.self,forKey:k) ?? v }
        brand=try s(.brand,brand);audience=try s(.audience,audience);headline=try s(.headline,headline);copy=try s(.copy,copy)
        action=try s(.action,action);url=try s(.url,url);rights=try s(.rights,rights);medium=try s(.medium,medium)
        layout=try s(.layout,layout);ink=try s(.ink,ink);font=try s(.font,font);author=try s(.author,author)
        reviewer=try s(.reviewer,reviewer);review=try s(.review,review)
        approved=try c.decodeIfPresent(Bool.self,forKey:.approved) ?? false
        imageID=try s(.imageID,"");imageAlt=try s(.imageAlt,"");imageCrop=try s(.imageCrop,"중앙");imageRights=try s(.imageRights,"")
        imageDecorative=try c.decodeIfPresent(Bool.self,forKey:.imageDecorative) ?? false
    }
}

/// 사용자가 고른 이미지를 프로젝트(scope)별 폴더에 내용 해시 이름으로 보관한다. 같은 이미지는 한 번만 저장된다.
struct VisualAssetStore {
    let root:URL
    static let shared=VisualAssetStore(root:(FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first ?? FileManager.default.temporaryDirectory).appendingPathComponent("MARU WorkBench/VisualAssets",isDirectory:true))
    static func validID(_ id:String)->Bool { id.wholeMatch(of:#/[0-9a-f]{64}/#) != nil }
    private func folder(_ scope:String)->URL? {
        scope.wholeMatch(of:#/[A-Za-z0-9_-][A-Za-z0-9._-]*/#) != nil ? root.appendingPathComponent(scope,isDirectory:true) : nil
    }
    private func file(_ id:String,_ scope:String)->URL? {
        Self.validID(id) ? folder(scope)?.appendingPathComponent(id+".asset") : nil
    }
    private static func hash(_ d:Data)->String { SHA256.hash(data:d).map { String(format:"%02x",$0) }.joined() }
    private enum Kind { case missing, directory, file, link, other }
    /// symlink를 따라가지 않고(lstat) 마지막 경로 요소의 종류를 본다.
    private static func kind(_ url:URL)->Kind {
        var st=stat()
        guard lstat(url.path,&st)==0 else { return .missing }
        switch st.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFDIR): return .directory
        case mode_t(S_IFREG): return .file
        case mode_t(S_IFLNK): return .link
        default: return .other
        }
    }
    func save(_ data:Data,scope:String) throws -> String {
        let id=Self.hash(data)
        let failure=SprintIssue("이미지를 보관하지 못했습니다.")
        guard VisualBrief.mime(data) != nil, data.count<=VisualImageProcessor.maxOutputBytes, let dir=folder(scope), let url=file(id,scope) else { throw SprintIssue("이미지를 보관할 수 없습니다.") }
        let fm=FileManager.default
        do {
            if Self.kind(root) == .missing {
                try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            }
            guard Self.kind(root) == .directory else { throw failure }
            switch Self.kind(dir) {
            case .missing: try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            case .directory: try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:dir.path)
            default: throw failure
            }
        } catch { throw failure }
        switch Self.kind(url) {
        case .missing: break
        case .file: if load(id,scope:scope) != nil { return id }   // 손상된 일반 파일은 아래에서 교체
        default: throw failure
        }
        // 0600 임시 파일에 쓴 뒤 이름을 바꾼다. 대상이 symlink여도 따라가지 않고, 중간 상태도 노출되지 않는다.
        let temp=dir.appendingPathComponent(".tmp-"+UUID().uuidString)
        let fd=open(temp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else { throw failure }
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        do {
            try handle.write(contentsOf:data)
            try handle.close()
            guard rename(temp.path,url.path)==0 else { throw failure }
        } catch { unlink(temp.path); throw failure }
        return id
    }
    /// 파일이 없거나 내용이 바뀌었으면(해시 불일치), symlink이거나 너무 크면 nil. 큰 파일은 읽기 전에 크기로 거른다.
    func load(_ id:String,scope:String)->Data? {
        guard Self.kind(root) == .directory, let dir=folder(scope), Self.kind(dir) == .directory, let url=file(id,scope) else { return nil }
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd>=0 else { return nil }
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var st=stat()
        guard fstat(fd,&st)==0, st.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG), st.st_size>0, st.st_size<=off_t(VisualImageProcessor.maxOutputBytes) else { return nil }
        let size=Int(st.st_size)
        guard let d=try? handle.read(upToCount:size+1), d.count==size, Self.hash(d)==id, VisualBrief.mime(d) != nil else { return nil }
        return d
    }
    /// keep에 없는 자산 "일반 파일"만 지운다(판본 20개 제한으로 밀려난 이미지 포함). 폴더·symlink·다른 파일은 건드리지 않는다.
    func prune(keeping keep:Set<String>,scope:String) {
        guard Self.kind(root) == .directory, let dir=folder(scope), Self.kind(dir) == .directory, let names=try? FileManager.default.contentsOfDirectory(atPath:dir.path) else { return }
        for name in names where name.hasSuffix(".asset") {
            let id=String(name.dropLast(6))
            let url=dir.appendingPathComponent(name)
            if Self.validID(id), !keep.contains(id), Self.kind(url) == .file { unlink(url.path) }
        }
    }
}

/// 미리보기용으로 한 번만 만들어 두는 이미지 표현(base64·NSImage). 입력할 때마다 다시 만들지 않는다.
struct VisualImagePayload {
    let id:String, data:Data, mime:String, base64:String, preview:NSImage
    init?(id:String,data:Data) {
        guard let mime=VisualBrief.mime(data), let preview=NSImage(data:data) else { return nil }
        self.id=id;self.data=data;self.mime=mime;self.base64=data.base64EncodedString();self.preview=preview
    }
}

/// 메타데이터(EXIF·GPS 등)를 버리고 크기를 제한해 PNG/JPEG로 다시 인코딩한다.
enum VisualImageProcessor {
    static let maxFileBytes=12_000_000, maxSide=12_000, maxPixels=40_000_000, outputSide=1600, maxOutputBytes=3_000_000
    static func process(fileAt url:URL) throws -> Data {
        let values=try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard values?.isRegularFile==true, let size=values?.fileSize, size>0, size<=maxFileBytes else { throw SprintIssue("이미지 파일은 12MB 이하의 일반 파일만 사용할 수 있습니다.") }
        guard let data=try? Data(contentsOf:url,options:.mappedIfSafe) else { throw SprintIssue("이미지를 읽을 수 없습니다.") }
        return try process(data:data)
    }
    static func process(data:Data) throws -> Data {
        guard !data.isEmpty, data.count<=maxFileBytes else { throw SprintIssue("이미지 파일은 12MB 이하만 사용할 수 있습니다.") }
        guard let source=CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let typeName=CGImageSourceGetType(source) as String?, UTType(typeName)?.conforms(to:.image)==true, CGImageSourceGetCount(source)>=1,
              let props=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w=props[kCGImagePropertyPixelWidth] as? Int, let h=props[kCGImagePropertyPixelHeight] as? Int, w>0, h>0 else { throw SprintIssue("지원하지 않는 이미지입니다.") }
        guard w<=maxSide, h<=maxSide, w*h<=maxPixels else { throw SprintIssue("이미지 해상도가 너무 큽니다. 한 변 12,000px, 4천만 화소 이하만 사용할 수 있습니다.") }
        let options=[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                     kCGImageSourceShouldCacheImmediately:true,kCGImageSourceThumbnailMaxPixelSize:min(outputSide,max(w,h))] as CFDictionary
        guard let image=CGImageSourceCreateThumbnailAtIndex(source,0,options) else { throw SprintIssue("이미지를 변환하지 못했습니다.") }
        let alpha:[CGImageAlphaInfo]=[.first,.last,.premultipliedFirst,.premultipliedLast]
        let usesAlpha=alpha.contains(image.alphaInfo)
        let out=NSMutableData()
        guard let dest=CGImageDestinationCreateWithData(out,(usesAlpha ? UTType.png : UTType.jpeg).identifier as CFString,1,nil) else { throw SprintIssue("이미지를 변환하지 못했습니다.") }
        // 원본 속성을 넘기지 않으므로 EXIF·GPS·썸네일 등이 남지 않는다.
        CGImageDestinationAddImage(dest,image,usesAlpha ? nil : [kCGImageDestinationLossyCompressionQuality:0.86] as CFDictionary)
        guard CGImageDestinationFinalize(dest), out.length>0, out.length<=maxOutputBytes else { throw SprintIssue("변환된 이미지가 너무 큽니다. 더 작은 이미지를 사용하세요.") }
        return out as Data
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
    @ViewState private var imagePayload:VisualImagePayload?=nil
    private var imageData:Data? { imagePayload?.id == brief.imageID ? imagePayload?.data : nil }
    private var imageMissing:Bool { brief.hasImage && imageData==nil }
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
                Section("이미지") {
                    Button(brief.hasImage ? "이미지 바꾸기…" : "이미지 선택…") { pickImage() }.disabled(outputting)
                    if let imagePayload {
                        Image(nsImage:imagePayload.preview).resizable().scaledToFit().frame(maxHeight:90)
                            .accessibilityLabel(brief.imageDecorative ? "장식용 이미지" : brief.imageAlt)
                    }
                    if imageMissing { Text("이미지 파일을 찾을 수 없습니다. 다시 선택하거나 제거하세요.").foregroundStyle(.red) }
                    if brief.hasImage {
                        Toggle("장식용 이미지(대체 텍스트 없음)",isOn:$brief.imageDecorative)
                        TextField("대체 텍스트",text:$brief.imageAlt,axis:.vertical).disabled(brief.imageDecorative)
                        Picker("자르기",selection:$brief.imageCrop) { ForEach(VisualBrief.crops,id:\.self){ Text($0) } }
                        TextField("이미지 사용 권리·출처",text:$brief.imageRights)
                        Button("이미지 제거",role:.destructive) { brief.imageID="";brief.imageAlt="";brief.imageRights="";brief.imageDecorative=false;imagePayload=nil }
                    }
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
                    Toggle("렌더링과 사용 권리 확인",isOn:$brief.approved).disabled(imageMissing)
                    Button("작업 판본 저장") { save() }
                    Menu("저장한 판본 \(history.count)개") {
                        ForEach(history.indices,id:\.self) { index in
                            let v=history[index]
                            Menu("\(history.count-index) · \(v.brand) · \(v.headline)") {
                                Button("전체 복귀") { brief=v;brief.approved=false }
                                Button("스타일만 채택") { brief.font=v.font;brief.ink=v.ink;brief.layout=v.layout;brief.imageCrop=v.imageCrop }
                                Button("원고만 채택") {
                                    brief.headline=v.headline; brief.copy=v.copy;brief.action=v.action;brief.url=v.url
                                    brief.imageID=v.imageID;brief.imageAlt=v.imageAlt;brief.imageRights=v.imageRights;brief.imageDecorative=v.imageDecorative
                                }
                            }
                        }
                    }.disabled(history.isEmpty)
                    Menu("확정본 내보내기") {
                        ForEach(["html","pdf","png","json"],id:\.self) { ext in Button(ext.uppercased()) { export(ext) } }
                    }.disabled(!brief.canPublish || brief.contrast<4.5 || (brief.medium=="웹" && !brief.validURL) || outputting || imageMissing)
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
                                VisualRenderer(html:brief.html(variant,payload:imagePayload)).frame(width:brief.medium=="웹" ? CGFloat(width):brief.pageSize.width,height:brief.pageSize.height)
                            }
                        }
                    }
                }
            }.padding().frame(minWidth:265,maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        }.task(id:key) {
            history = (UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode([VisualBrief].self,from:$0) }) ?? []
            brief=history.first ?? VisualBrief()
            brief.approved=false
            imagePayload=nil   // 프로젝트가 바뀌면 다른 프로젝트의 이미지를 재사용하지 않는다.
            reloadImage()
        }.onChange(of:brief.imageID) { _,_ in
            reloadImage()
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
            UserDefaults.standard.set(data,forKey:key);history=next
            // 저장된 판본과 현재 작업이 쓰지 않는 이미지만 정리한다.
            VisualAssetStore.shared.prune(keeping:Set(next.map(\.imageID)+[brief.imageID]),scope:key)
            message=imageMissing ? "판본 저장됨 · 이미지 파일이 없습니다" : "판본 저장됨"
        } catch { message=error.localizedDescription }
    }
    private func reloadImage() {
        guard brief.hasImage else { imagePayload=nil;return }
        if imagePayload?.id==brief.imageID { return }   // 이미 읽어 둔 같은 이미지는 다시 읽거나 인코딩하지 않는다.
        imagePayload=VisualAssetStore.shared.load(brief.imageID,scope:key).flatMap { VisualImagePayload(id:brief.imageID,data:$0) }
        if imageMissing { message="이미지 파일을 찾을 수 없습니다. 다시 선택하거나 제거하세요." }
    }
    private func pickImage() {
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[.png,.jpeg,.heic,.tiff,.webP];panel.allowsMultipleSelection=false;panel.canChooseDirectories=false
        guard panel.runModal() == .OK, let url=panel.url else { return }
        let scope=key
        outputting=true
        Task {
            defer { outputting=false }
            do {
                let processed=try await Task.detached(priority:.userInitiated) { try VisualImageProcessor.process(fileAt:url) }.value
                let id=try VisualAssetStore.shared.save(processed,scope:scope)
                guard scope==key else { return }
                if id != brief.imageID { brief.imageAlt="";brief.imageRights="";brief.imageDecorative=false }
                imagePayload=VisualImagePayload(id:id,data:processed)
                brief.imageID=id;message="이미지를 줄이고 메타데이터를 제거해 추가했습니다."
            } catch { message=error.localizedDescription }
        }
    }
    private func export(_ ext:String) {
        let panel=NSSavePanel();panel.nameFieldStringValue="design."+ext
        if let type=UTType(filenameExtension:ext) { panel.allowedContentTypes=[type] }
        guard panel.runModal() == .OK, let url=panel.url else { return }
        let value=brief,image=imageData
        outputting=true
        Task {
            defer { outputting=false }
            do {
                guard !value.hasImage || image != nil else { throw SprintIssue("이미지 파일이 없어 내보낼 수 없습니다.") }
                let data:Data
                switch ext {
                case "json":data=try JSONEncoder().encode(value)
                case "html":data=Data(value.html(value.layout,image:image).utf8)
                default: data=try await VisualOutput.render(value,format:ext,width:width,image:image)
                }
                try data.write(to:url,options:.atomic);message="저장 완료 · "+url.lastPathComponent
            } catch { message=error.localizedDescription }
        }
    }
}

@MainActor enum VisualOutput {
    static func render(_ brief:VisualBrief,format:String,width:Int,image:Data?=nil) async throws -> Data {
        guard !brief.hasImage || image != nil else { throw SprintIssue("이미지 파일이 없어 내보낼 수 없습니다.") }
        let frame=CGRect(origin:.zero,size:brief.medium=="웹" ? CGSize(width:width,height:900) : brief.pageSize)
        let config=WKWebViewConfiguration();config.websiteDataStore = .nonPersistent()
        let web=WKWebView(frame:frame,configuration:config)
        web.loadHTMLString(brief.html(brief.layout,image:image),baseURL:nil)
        for _ in 0..<100 {
            if !web.isLoading && web.url != nil { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        guard !web.isLoading, let rect=try await web.evaluateJavaScript("[document.documentElement.scrollWidth,document.documentElement.scrollHeight,document.querySelector('h1').innerText.length,document.querySelector('img')?document.querySelector('img').naturalWidth:1]") as? [Int],rect.count==4,rect[2]>0,rect[3]>0,rect[0]<=Int(frame.width),rect[1]<=10000 else { throw SprintIssue("렌더링 또는 가로 넘침을 확인하세요.") }
        guard brief.medium=="웹" || rect[1]<=Int(frame.height) else { throw SprintIssue("한 페이지를 넘었습니다. 원고 길이를 줄이세요.") }
        web.setFrameSize(.init(width:frame.width,height:CGFloat(rect[1])))
        if format=="pdf" { return try await web.pdf() }
        let image=try await web.takeSnapshot(configuration:nil)
        guard let raw=image.tiffRepresentation,let png=NSBitmapImageRep(data:raw)?.representation(using:.png,properties:[:]) else { throw SprintIssue("PNG 변환 실패") }
        return png
    }
}
