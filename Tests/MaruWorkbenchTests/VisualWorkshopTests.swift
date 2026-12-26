import AppKit
import Foundation
import ImageIO
import PDFKit
import Testing
import WebKit
import UniformTypeIdentifiers
@testable import MaruWorkbench

struct VisualWorkshopTests {
    private func image(_ w:Int,_ h:Int,_ type:UTType = .png,metadata:Bool=false) throws -> Data {
        let ctx=try #require(CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red:0.2,green:0.5,blue:0.8,alpha:1);ctx.fill(CGRect(x:0,y:0,width:w,height:h))
        let out=NSMutableData()
        let dest=try #require(CGImageDestinationCreateWithData(out,type.identifier as CFString,1,nil))
        let props:[CFString:Any]=metadata ? [
            kCGImagePropertyGPSDictionary:[kCGImagePropertyGPSLatitude:37.5,kCGImagePropertyGPSLatitudeRef:"N",kCGImagePropertyGPSLongitude:127.0,kCGImagePropertyGPSLongitudeRef:"E"],
            kCGImagePropertyTIFFDictionary:[kCGImagePropertyTIFFMake:"SecretCam"]] : [:]
        CGImageDestinationAddImage(dest,try #require(ctx.makeImage()),props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }
    private func props(_ data:Data) throws -> [CFString:Any] {
        let source=try #require(CGImageSourceCreateWithData(data as CFData,nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any])
    }
    private func tempRoot() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("visual-"+UUID().uuidString) }
    private func readyBrief() -> VisualBrief {
        var b=VisualBrief(brand:"마루",audience:"고객",headline:"새 소식",copy:"본문",action:"신청",url:"https://example.org/",rights:"자체 제작")
        b.author="가";b.reviewer="나";b.review="확인";b.approved=true
        return b
    }

    @Test func legacySavedVersionStillDecodes() throws {
        let legacy=##"{"brand":"마루","audience":"독자","headline":"제목","copy":"본문","action":"신청","url":"","rights":"근거","medium":"포스터","layout":"대비형","ink":"#183E5B","font":"serif","author":"가","reviewer":"나","review":"ok","approved":true}"##
        let brief=try JSONDecoder().decode(VisualBrief.self,from:Data(legacy.utf8))
        #expect(brief.medium=="포스터" && brief.layout=="대비형" && brief.font=="serif" && brief.approved)
        #expect(!brief.hasImage && brief.imageCrop=="중앙" && brief.canPublish)
        let again=try JSONDecoder().decode(VisualBrief.self,from:JSONEncoder().encode(brief))
        #expect(again==brief)
    }

    @Test func downscalesAndStripsMetadata() throws {
        let source=try image(3200,1600,.jpeg,metadata:true)
        let before=try props(source)
        #expect(before[kCGImagePropertyGPSDictionary] != nil)
        let out=try VisualImageProcessor.process(data:source)
        let after=try props(out)
        #expect(after[kCGImagePropertyPixelWidth] as? Int == 1600)
        #expect(after[kCGImagePropertyPixelHeight] as? Int == 800)
        #expect(after[kCGImagePropertyGPSDictionary] == nil)
        #expect((after[kCGImagePropertyTIFFDictionary] as? [CFString:Any])?[kCGImagePropertyTIFFMake] == nil)
        #expect(VisualBrief.mime(out) != nil)
    }

    @Test func smallImageIsNotEnlarged() throws {
        let out=try VisualImageProcessor.process(data:image(40,20))
        let p=try props(out)
        #expect(p[kCGImagePropertyPixelWidth] as? Int == 40 && p[kCGImagePropertyPixelHeight] as? Int == 20)
    }

    @Test func rejectsOversizedAndNonImages() throws {
        #expect(throws:SprintIssue.self) { try VisualImageProcessor.process(data:image(12_001,1)) }
        #expect(throws:SprintIssue.self) { try VisualImageProcessor.process(data:Data(count:VisualImageProcessor.maxFileBytes+1)) }
        #expect(throws:SprintIssue.self) { try VisualImageProcessor.process(data:Data("<svg onload=alert(1)/>".utf8)) }
        #expect(throws:SprintIssue.self) { try VisualImageProcessor.process(data:Data()) }
    }

    @Test func fileErrorsAndOutputsHideLocalPath() throws {
        let dir=tempRoot();try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let url=dir.appendingPathComponent("secret-name-photo.png")
        try image(64,64).write(to:url)
        let processed=try VisualImageProcessor.process(fileAt:url)
        var brief=readyBrief();brief.imageID=try VisualAssetStore(root:dir.appendingPathComponent("a")).save(processed,scope:"design.p")
        brief.imageAlt="사진";brief.imageRights="직접 촬영"
        let json=String(decoding:try JSONEncoder().encode(brief),as:UTF8.self)
        let html=brief.html("편집형",image:processed)
        #expect(!json.contains("secret-name") && !html.contains("secret-name") && !html.contains(dir.path))
        let missing=dir.appendingPathComponent("secret-gone.png")
        do { _=try VisualImageProcessor.process(fileAt:missing);Issue.record("던져야 함") }
        catch { #expect(!error.localizedDescription.contains("secret-gone")) }
        #expect(throws:SprintIssue.self) { try VisualImageProcessor.process(fileAt:dir) }
    }

    @Test func storeDeduplicatesPerProjectAndHandlesMissing() throws {
        let root=tempRoot();defer { try? FileManager.default.removeItem(at:root) }
        let store=VisualAssetStore(root:root)
        let data=try VisualImageProcessor.process(data:image(50,50))
        let id=try store.save(data,scope:"design.a")
        #expect(try store.save(data,scope:"design.a")==id)
        #expect(try FileManager.default.contentsOfDirectory(atPath:root.appendingPathComponent("design.a").path).count==1)
        #expect(store.load(id,scope:"design.a")==data)
        #expect(store.load(id,scope:"design.b")==nil)           // 다른 프로젝트에서는 보이지 않음
        let other=try VisualImageProcessor.process(data:image(60,60))
        let otherID=try store.save(other,scope:"design.a")
        #expect(otherID != id)
        // 내용이 바뀐 파일은 누락으로 처리
        try other.write(to:root.appendingPathComponent("design.a/\(id).asset"))
        #expect(store.load(id,scope:"design.a")==nil)
        try FileManager.default.removeItem(at:root.appendingPathComponent("design.a/\(otherID).asset"))
        #expect(store.load(otherID,scope:"design.a")==nil)
    }

    @Test func storeRejectsTraversalAndPrunesUnreferenced() throws {
        let root=tempRoot();defer { try? FileManager.default.removeItem(at:root) }
        let store=VisualAssetStore(root:root)
        let data=try VisualImageProcessor.process(data:image(30,30))
        #expect(throws:SprintIssue.self) { try store.save(data,scope:"../escape") }
        #expect(throws:SprintIssue.self) { try store.save(Data("not image".utf8),scope:"design.a") }
        #expect(store.load("../../etc/passwd",scope:"design.a")==nil)
        let keep=try store.save(data,scope:"design.a")
        let drop=try store.save(VisualImageProcessor.process(data:image(31,31)),scope:"design.a")
        let note=root.appendingPathComponent("design.a/notes.txt");try Data("x".utf8).write(to:note)
        store.prune(keeping:[keep],scope:"design.a")
        #expect(store.load(keep,scope:"design.a") != nil && store.load(drop,scope:"design.a")==nil)
        #expect(FileManager.default.fileExists(atPath:note.path))   // 자산이 아닌 파일은 건드리지 않음
    }

    @Test func htmlPlacesImageByVariantAndKeepsCSP() throws {
        let data=try VisualImageProcessor.process(data:image(80,40))
        var brief=readyBrief()
        brief.imageID=String(repeating:"a",count:64);brief.imageAlt="\"<b>\" 행사 사진";brief.imageRights="직접 촬영"
        let editorial=brief.html("편집형",image:data),contrast=brief.html("대비형",image:data)
        #expect(try #require(editorial.range(of:"<h1>")).lowerBound < #require(editorial.range(of:"<img")).lowerBound)
        #expect(try #require(contrast.range(of:"<img")).lowerBound < #require(contrast.range(of:"<h1>")).lowerBound)
        #expect(editorial.contains("alt=\"&quot;&lt;b&gt;&quot; 행사 사진\"") && !editorial.contains("<b>\""))
        #expect(editorial.contains("default-src 'none'") && editorial.contains("img-src data:"))
        #expect(!editorial.contains("img-src http") && !editorial.contains("src=\"http") && !editorial.contains("connect-src"))
        brief.imageDecorative=true
        #expect(brief.html("편집형",image:data).contains("alt=\"\""))
    }

    @Test func cropChoiceAndMissingImageAffectOutput() throws {
        let data=try VisualImageProcessor.process(data:image(80,40))
        var brief=readyBrief();brief.imageID=String(repeating:"b",count:64)
        for (crop,css) in [("전체","contain"),("상단","object-position:top"),("하단","object-position:bottom"),("중앙","object-position:center")] {
            brief.imageCrop=crop
            #expect(brief.html("편집형",image:data).contains(css))
        }
        #expect(!brief.html("편집형",image:nil).contains("<img"))                 // 누락 시 이미지 없이 렌더링
        #expect(!brief.html("편집형",image:Data("<script>".utf8)).contains("<img"))  // 이미지 형식이 아니면 삽입 안 함
        #expect(!readyBrief().html("편집형",image:data).contains("<img"))         // 이미지 미지정 판본은 기존과 동일
    }

    @Test func imageRequiresAltAndRightsBeforePublishing() {
        var brief=readyBrief()
        #expect(brief.canPublish)
        brief.imageID=String(repeating:"c",count:64)
        #expect(!brief.canPublish && brief.issues.count>=2)
        brief.imageAlt="설명";#expect(!brief.canPublish)
        brief.imageRights="직접 촬영";#expect(brief.canPublish)
        brief.imageAlt="";#expect(!brief.canPublish)
        brief.imageDecorative=true;#expect(brief.canPublish)
        brief.imageID="../bad";#expect(!brief.canPublish)
    }

    private func permissions(_ url:URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath:url.path)[.posixPermissions] as? Int) & 0o777
    }

    @Test func storeUsesPrivatePermissions() throws {
        let root=tempRoot();defer { try? FileManager.default.removeItem(at:root) }
        let store=VisualAssetStore(root:root)
        let id=try store.save(VisualImageProcessor.process(data:image(30,30)),scope:"design.a")
        #expect(try permissions(root)==0o700)
        #expect(try permissions(root.appendingPathComponent("design.a"))==0o700)
        #expect(try permissions(root.appendingPathComponent("design.a/\(id).asset"))==0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath:root.appendingPathComponent("design.a").path)==["\(id).asset"])  // 임시 파일이 남지 않음
    }

    @Test func symlinkedProjectFolderIsNeverReadWrittenOrPruned() throws {
        let root=tempRoot(),outside=tempRoot()
        let fm=FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true);try fm.createDirectory(at:outside,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root);try? fm.removeItem(at:outside) }
        let store=VisualAssetStore(root:root)
        let data=try VisualImageProcessor.process(data:image(30,30))
        // 바깥 폴더에 같은 이름의 자산과 무관한 파일을 둔다.
        let id=try VisualAssetStore(root:outside).save(data,scope:"design.a")
        let stray=outside.appendingPathComponent("design.a/keep.txt");try Data("x".utf8).write(to:stray)
        try fm.createSymbolicLink(at:root.appendingPathComponent("design.a"),withDestinationURL:outside.appendingPathComponent("design.a"))
        #expect(store.load(id,scope:"design.a")==nil)
        #expect(throws:SprintIssue.self) { try store.save(try VisualImageProcessor.process(data:image(31,31)),scope:"design.a") }
        store.prune(keeping:[],scope:"design.a")
        let target=outside.appendingPathComponent("design.a")
        #expect(fm.fileExists(atPath:target.appendingPathComponent("\(id).asset").path) && fm.fileExists(atPath:stray.path))
        #expect(try fm.contentsOfDirectory(atPath:target.path).count==2)   // 새 파일도 만들어지지 않음
        #expect((try? fm.destinationOfSymbolicLink(atPath:root.appendingPathComponent("design.a").path)) != nil)
    }

    @Test func symlinkedAssetIsNeverReadOverwrittenOrDeleted() throws {
        let root=tempRoot(),outside=tempRoot()
        let fm=FileManager.default
        try fm.createDirectory(at:outside,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root);try? fm.removeItem(at:outside) }
        let store=VisualAssetStore(root:root)
        let data=try VisualImageProcessor.process(data:image(30,30))
        let keep=try store.save(try VisualImageProcessor.process(data:image(32,32)),scope:"design.a")
        // 올바른 내용의 파일이라도 symlink면 읽지 않는다.
        let real=outside.appendingPathComponent("real.bin");try data.write(to:real)
        let id=try VisualAssetStore(root:outside).save(data,scope:"design.z")
        let link=root.appendingPathComponent("design.a/\(id).asset")
        try fm.createSymbolicLink(at:link,withDestinationURL:real)
        #expect(store.load(id,scope:"design.a")==nil)
        #expect(throws:SprintIssue.self) { try store.save(data,scope:"design.a") }
        #expect(try Data(contentsOf:real)==data)
        store.prune(keeping:[keep],scope:"design.a")
        #expect((try? fm.destinationOfSymbolicLink(atPath:link.path)) != nil && fm.fileExists(atPath:real.path))
        #expect(store.load(keep,scope:"design.a") != nil)
    }

    @Test func pruneNeverRemovesDirectoriesOrForeignFiles() throws {
        let root=tempRoot();defer { try? FileManager.default.removeItem(at:root) }
        let store=VisualAssetStore(root:root)
        let keep=try store.save(VisualImageProcessor.process(data:image(30,30)),scope:"design.a")
        let dir=root.appendingPathComponent("design.a"),fm=FileManager.default
        let fakeID=String(repeating:"e",count:64)
        let folder=dir.appendingPathComponent("\(fakeID).asset")   // 자산 이름을 한 폴더
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let inner=folder.appendingPathComponent("important.txt");try Data("x".utf8).write(to:inner)
        let upper=dir.appendingPathComponent("NOT-AN-ID.asset");try Data("y".utf8).write(to:upper)
        store.prune(keeping:[keep],scope:"design.a")
        #expect(fm.fileExists(atPath:inner.path) && fm.fileExists(atPath:upper.path))
    }

    @Test func oversizedStoredFileIsRejectedWithoutBeingRead() throws {
        let root=tempRoot();defer { try? FileManager.default.removeItem(at:root) }
        let store=VisualAssetStore(root:root)
        let id=try store.save(VisualImageProcessor.process(data:image(30,30)),scope:"design.a")
        // 희소 파일: 모두 읽으면 1GB가 메모리에 올라가므로 크기 검사가 먼저여야 한다.
        let url=root.appendingPathComponent("design.a/\(id).asset")
        let handle=try FileHandle(forWritingTo:url);try handle.truncate(atOffset:1_000_000_000);try handle.close()
        #expect(store.load(id,scope:"design.a")==nil)
        store.prune(keeping:[],scope:"design.a")   // 변조된 일반 파일은 prune 대상이 될 수 있다
        #expect(!FileManager.default.fileExists(atPath:url.path))
    }

    @Test func previewPayloadMatchesDirectRenderAndRejectsNonImages() throws {
        let data=try VisualImageProcessor.process(data:image(80,40))
        var brief=readyBrief();brief.imageID=String(repeating:"f",count:64);brief.imageAlt="사진";brief.imageRights="직접 촬영"
        let payload=try #require(VisualImagePayload(id:brief.imageID,data:data))
        for variant in ["편집형","대비형"] { #expect(brief.html(variant,payload:payload)==brief.html(variant,image:data)) }
        #expect(payload.preview.size.width>0)
        #expect(VisualImagePayload(id:"x",data:Data("<script>".utf8))==nil)
        #expect(!brief.html("편집형",payload:nil).contains("<img"))
        brief.imageID=String(repeating:"b",count:64)
        #expect(!brief.html("편집형",payload:payload).contains("<img"))
        brief.imageID=""   // 이미지를 제거한 판본은 payload가 남아 있어도 그림을 넣지 않는다
        #expect(!brief.html("편집형",payload:payload).contains("<img"))
    }

    /// 실제 WKWebView 렌더링 검토. 명시적으로 MARU_UI_REVIEW=1일 때만 실행한다.
    @Test(.enabled(if:ProcessInfo.processInfo.environment["MARU_UI_REVIEW"]=="1")) @MainActor
    func realWebViewRendersImageToPNGAndOnePagePDF() async throws {
        _ = NSApplication.shared
        let data=try VisualImageProcessor.process(data:image(1600,900))
        for medium in ["웹","발표자료","포스터"] {
            for layout in ["편집형","대비형"] {
                var brief=readyBrief();brief.medium=medium;brief.layout=layout
                brief.headline="새 소식";brief.copy="짧은 한글 문구입니다.";brief.action="지금 신청"
                brief.imageID=String(repeating:"a",count:64);brief.imageAlt="행사 사진";brief.imageRights="직접 촬영"
                let png=try await VisualOutput.render(brief,format:"png",width:medium=="웹" ? 1440 : 768,image:data)
                let bitmap=try #require(NSBitmapImageRep(data:png))
                #expect(png.starts(with:[0x89,0x50,0x4E,0x47]) && bitmap.pixelsWide>0 && bitmap.pixelsHigh>0,"\(medium)/\(layout) PNG")
                if medium != "웹" {
                    let pdf=try await VisualOutput.render(brief,format:"pdf",width:768,image:data)
                    let doc=try #require(PDFDocument(data:pdf))
                    #expect(doc.pageCount==1,"\(medium)/\(layout) PDF는 한 페이지")
                }
                // 이미지가 빠진 출력은 만들지 않는다.
                await #expect(throws:SprintIssue.self) { try await VisualOutput.render(brief,format:"png",width:768,image:nil) }
            }
        }
    }

    @Test @MainActor func outputRejectsMissingImage() async {
        var brief=readyBrief();brief.imageID=String(repeating:"d",count:64);brief.imageAlt="x";brief.imageRights="y"
        await #expect(throws:SprintIssue.self) { try await VisualOutput.render(brief,format:"png",width:768,image:nil) }
    }
}
