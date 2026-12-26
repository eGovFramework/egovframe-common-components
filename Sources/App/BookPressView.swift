import SwiftUI
import UniformTypeIdentifiers

@MainActor struct BookPressView: View {
    @ViewState private var book = BookDraft()
    @ViewState private var history = [BookEvent]()
    @ViewState private var proof: BookProof?
    @ViewState private var reviews = [String:BookReview]()
    @ViewState private var channel = BookReview.channels[0]
    @ViewState private var tab = "집필"
    @ViewState private var message = "원고와 이력은 비공개 파일로 저장하세요. 교정쇄와 제출 묶음에는 메모와 미승인 제안을 넣지 않습니다."
    @ViewState private var busy = false
    @ViewState private var replace = false
    @ViewState private var pending: BookProject?
    @ViewState private var selected: UUID?
    @ViewState private var receipt = ""
    private var review: Binding<BookReview> {
        Binding(get: { reviews[channel] ?? BookReview(channel: channel) }, set: { reviews[channel] = $0 })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("새 책") { switchTo(BookProject()) }
                Button("한글 예제") { switchTo(BookProject(draft: .example)) }
                Button("열기…") { open() }
                Button("원고·이력 저장…") { save() }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("비공개 교정쇄 만들기…") { build() }.buttonStyle(.borderedProminent)
            }
            Text(message).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Picker("작업", selection: $tab) {
                ForEach(["기획·판권", "집필", "각주·자료", "표지·내지", "검증·배포", "판본 이력"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch tab {
                    case "기획·판권": metadata
                    case "집필": chapters
                    case "각주·자료": references
                    case "표지·내지": printOptions
                    case "검증·배포": distribution
                    default: events
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8).textFieldStyle(.roundedBorder)
            }.id(tab)
        }.padding().disabled(busy)
        .onChange(of: book) { _, _ in
            if proof != nil { message = "원고가 변경됐습니다. 교정쇄를 다시 만들고 승인하세요." }
            proof = nil; reviews.removeAll()
        }
        .confirmationDialog("저장하지 않은 원고와 이력이 닫힙니다.", isPresented: $replace) {
            Button("다른 원고로 전환", role: .destructive) {
                guard let pending else { return }
                book = pending.draft; history = pending.history; selected = nil; proof = nil; reviews.removeAll()
                message = "편집을 시작하세요. 이전 검수·승인은 이력으로만 보존합니다."; self.pending = nil
            }
        }
    }
    private func switchTo(_ project: BookProject) { pending = project; replace = true }
    private func open() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { switchTo(try JSONDecoder().decode(BookProject.self, from: Data(contentsOf: url))) }
        catch { message = "책 원고를 읽지 못했습니다. " + error.localizedDescription }
    }
    private func save() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "비공개 원고.json"; panel.allowedContentTypes = [.json]
        panel.message = "비공개 메모와 증빙을 포함합니다. 공유하지 않는 위치를 선택하세요."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try JSONEncoder().encode(BookProject(draft: book, history: history)).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            message = "원고와 채널 이력을 저장했습니다."
        } catch { message = error.localizedDescription }
    }
    private func folder() -> URL? {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = "선택한 위치에 새 폴더를 만듭니다. 공유하지 않는 위치를 선택하세요."
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func build() {
        guard let parent = folder() else { return }
        busy = true; message = "조판과 EPUB 구조 검사 중…"
        Task { [book] in
            defer { busy = false }
            do {
                let output = try await Task.detached { try BookProof.build(book, at: parent) }.value
                proof = output; reviews.removeAll(); tab = "검증·배포"; message = "비공개 교정쇄를 만들었습니다. 아직 제출할 수 없습니다."
                NSWorkspace.shared.activateFileViewerSelecting([output.folder])
            } catch { message = error.localizedDescription }
        }
    }
    private var metadata: some View {
        Group {
            TextField("제목", text: $book.title)
            TextField("대상 독자 · 주제 · 목표 분량 · 문체 (비공개)", text: $book.plan, axis: .vertical)
            HStack { TextField("저자", text: $book.author); TextField("편집자 · 목차와 스타일 병합 담당", text: $book.editor); TextField("검토자", text: $book.reviewer) }
            TextField("소개", text: $book.summary, axis: .vertical)
            HStack { TextField("분류", text: $book.category); TextField("언어", text: $book.language); TextField("판본", text: $book.edition) }
            TextField("판권 표시", text: $book.rights)
            LabeledContent("종이책 식별자 / ISBN") { TextField("종이책", text: $book.printID) }
            LabeledContent("전자책 식별자 / ISBN") { TextField("전자책", text: $book.ebookID) }
            HStack { TextField("가격·통화", text: $book.price); TextField("판매 지역", text: $book.territory); TextField("공개일", text: $book.publication); TextField("미리보기 범위", text: $book.preview) }
            TextField("변경 요약", text: $book.changes, axis: .vertical)
            TextField("정오표", text: $book.errata, axis: .vertical)
        }
    }
    private var chapters: some View {
        Group {
            HStack {
                Button("장 추가") { let new = BookChapter(); book.chapters.append(new); selected = new.id }
                Text("\(book.chapters.count)장 · 목차와 참조 번호는 교정쇄마다 다시 생성합니다.").foregroundStyle(.secondary)
            }
            ForEach($book.chapters) { $chapter in
                HStack {
                    Button(chapter.title.isEmpty ? "제목 없음" : chapter.title) { selected = chapter.id }.lineLimit(1)
                    Spacer(); Text(chapter.stage).foregroundStyle(.secondary)
                    BookOrder(items: $book.chapters, id: chapter.id)
                }
            }
            Divider()
            ForEach($book.chapters) { $chapter in
                if chapter.id == (book.chapters.contains(where: { $0.id == selected }) ? selected : book.chapters.first?.id) {
                    BookChapterPanel(chapter: $chapter, message: $message, author: book.author)
                }
            }
        }
    }
    private var references: some View {
        Group {
            Button("참조 추가") { book.refs.append(BookReference()) }
            Text("각주 [^키] · 출처·용어·절 [@키]. 그림·표·코드는 처음 배치할 때 [@키]를 단독 행에 쓰고 본문에서 같은 키로 참조하세요.").foregroundStyle(.secondary)
            ForEach($book.refs) { $ref in
                VStack(alignment: .leading) {
                    HStack {
                        TextField("참조 키", text: $ref.key)
                        Picker("종류", selection: $ref.kind) { ForEach(["각주", "출처", "용어", "그림", "표", "코드"], id: \.self) { Text($0) } }
                        Button("삭제", role: .destructive) { book.refs.removeAll { $0.id == ref.id } }
                    }
                    TextField("각주 내용 · 설명 · 그림 대체 텍스트", text: $ref.text, axis: .vertical)
                    TextField("공개 출처와 권리 표시", text: $ref.source)
                    if ref.kind == "그림" {
                        HStack {
                            Button("그림 선택…") { picture($ref) }
                            if let image = NSImage(data: ref.image) { Image(nsImage: image).resizable().scaledToFit().frame(height: 96) }
                        }
                    } else if ["표", "코드"].contains(ref.kind) {
                        Text("표는 첫 행이 열 제목이며 | 로 열을 구분합니다.")
                        TextEditor(text: $ref.value).font(.body.monospaced()).frame(height: 100)
                    }
                    Toggle("열람과 별도로 인쇄·전자책 재출판 허가 확인", isOn: $ref.allowed)
                }.padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
    private func picture(_ ref: Binding<BookReference>) {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.jpeg, .png, .tiff]
        guard panel.runModal() == .OK, let url = panel.url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 6000] as CFDictionary) else { return }
        do { ref.wrappedValue.image = try BookPrinter.png(image); ref.wrappedValue.allowed = false }
        catch { message = error.localizedDescription }
    }
    private var printOptions: some View {
        Group {
            HStack {
                ForEach(["여백", "대비"], id: \.self) { style in
                    Button { book.direction = style } label: {
                        HStack {
                            VStack { Text(book.title).font(.headline); Spacer(); Text(book.author) }.padding().frame(width: 108, height: 144).foregroundStyle(style == "대비" ? Color.white : .black).background(style == "대비" ? Color(red: 0.06, green: 0.29, blue: 0.35) : .white)
                            VStack(alignment: .leading) {
                                Text(style + (style == book.direction ? " · 선택됨" : "" )).bold()
                                Text(book.chapters.first?.title ?? "장 제목").foregroundStyle(.teal)
                                Text(book.chapters.first?.sections.first?.body ?? "").font(.system(size: style == "여백" ? 14 : 12)).lineSpacing(style == "여백" ? 7 : 4).lineLimit(4)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(8)
                    }.buttonStyle(.bordered)
                }
            }
            HStack { Stepper("너비 \(book.width) mm", value: $book.width, in: 110...240); Stepper("높이 \(book.height) mm", value: $book.height, in: 170...330) }
            HStack { Stepper("제본 여백 \(book.gutter) mm", value: $book.gutter, in: 12...35); Stepper("도련 \(book.bleed) mm", value: $book.bleed, in: 0...10) }
            HStack {
                Picker("제본", selection: $book.binding) { Text("무선").tag("무선"); Text("중철").tag("중철") }
                if book.binding == "무선" {
                    Stepper("종이 \(book.paper) μm/장", value: $book.paper, in: 40...250, step: 5)
                    Stepper("접착 보정 \(book.glue) mm", value: $book.glue, in: 0...5)
                }
            }
            Toggle("장을 홀수 쪽에서 시작 · 머리말은 책 제목", isOn: $book.recto)
            Picker("인쇄 색상", selection: $book.color) { Text("RGB").tag("RGB"); Text("회색조").tag("회색조") }
            Text("인쇄소가 CMYK나 PDF/X를 요구하면 별도 변환·검사가 필요합니다. 그림은 배치 크기에서 300 dpi 이상이어야 합니다.")
            LabeledContent("서체 PostScript 이름") { TextField("서체", text: $book.font).onChange(of: book.font) { _,_ in book.printLicense = false; book.embedLicense = false } }
            HStack { Toggle("서체 인쇄 허가", isOn: $book.printLicense); Toggle("서체 임베딩 허가", isOn: $book.embedLicense) }
            Toggle("고정형 EPUB · 지원 채널의 그림책만 (절마다 그림 한 장)", isOn: $book.fixed)
        }
    }
    @ViewBuilder private var distribution: some View {
        if let proof {
            Text("\(proof.pages)쪽 · 책등 \(proof.spine.formatted()) mm · 내지와 표지 분리 · EPUB 구조 통과").font(.headline)
            Button("교정쇄 폴더 보기") { NSWorkspace.shared.activateFileViewerSelecting([proof.folder]) }
            Text(proof.checked ? "EPUBCheck 통과" : "EPUBCheck 미통과 · 전자책 제출 차단").bold()
            Text(proof.report).font(.caption.monospaced()).textSelection(.enabled)
            Picker("채널", selection: $channel) { ForEach(BookReview.channels, id: \.self) { Text($0) } }
            BookReviewPanel(review: review, proof: proof, history: $history, message: $message, busy: $busy, folder: folder).id(channel)
        } else { Text("먼저 서체와 권리를 확인한 뒤 비공개 교정쇄를 만드세요.") }
    }
    private var events: some View {
        Group {
            Text("제출과 실제 배포는 다릅니다. 판매 중지는 이미 받은 독자의 파일을 회수하지 않습니다. 재배포는 채널 정책을 확인하고 다시 승인하세요.")
            if history.isEmpty { Text("저장된 이력이 없습니다.").foregroundStyle(.secondary) }
            Picker("채널", selection: $channel) { ForEach(BookReview.channels, id: \.self) { Text($0) } }
            if let last = history.last(where: { $0.channel == channel }), !BookEvent.externalSteps(last.stage).isEmpty {
                Text("최근 판본 · \(last.edition) · \(last.stage)")
                TextField("이 판본의 실제 접수·심사·판매·중지 증빙 또는 반려 사유", text: $receipt)
                HStack {
                    ForEach(BookEvent.externalSteps(last.stage), id: \.self) { target in
                        Button(target + " 기록") {
                            do {
                                history.append(try last.followUp(target, evidence: receipt))
                                reviews[channel]?.stage = target
                                receipt = ""; message = "채널 이력이 변경되었습니다. 원고와 이력을 저장하세요."
                            } catch { message = error.localizedDescription }
                        }
                    }
                }
            }
            ForEach(history.reversed()) { event in
                DisclosureGroup("\(event.date.formatted()) · \(event.channel) · \(event.edition) · \(event.stage)") {
                    Text([event.changes, event.errata, event.rights, event.evidence, event.digest].joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            }
        }
    }
}

private struct BookOrder<Item: Identifiable>: View {
    @Binding var items: [Item]
    let id: Item.ID
    @ViewState private var deleting = false
    var body: some View {
        if let i = items.firstIndex(where: { $0.id == id }) {
            Button("위로") { items.swapAt(i, i-1) }.disabled(i == 0)
            Button("아래로") { items.swapAt(i, i+1) }.disabled(i+1 == items.count)
            Button("삭제", role: .destructive) { deleting = true }.disabled(items.count == 1)
                .confirmationDialog("본문과 메모도 함께 삭제합니다.", isPresented: $deleting) {
                    Button("삭제", role: .destructive) { items.removeAll { $0.id == id } }
                }
        }
    }
}

@MainActor private struct BookChapterPanel: View {
    @Binding var chapter: BookChapter
    @Binding var message: String
    let author: String
    @ViewState private var notes = [SprintNote]()
    var body: some View {
        HStack {
            TextField("장 제목", text: $chapter.title)
            Picker("진행", selection: $chapter.stage) { ForEach(["집필 중", "편집 중", "검토 중", "저자 승인"], id: \.self) { Text($0) } }
            Button("절 추가") { chapter.sections.append(BookSection()) }
        }.onChange(of: chapter.title) { _,_ in chapter.stage = "집필 중" }
        .onChange(of: chapter.sections) { _,_ in chapter.stage = "집필 중" }
        ForEach($chapter.sections) { $part in
            VStack(alignment: .leading, spacing: 8) {
                HStack { TextField("절 제목", text: $part.title); TextField("참조 키", text: $part.key); BookOrder(items: $chapter.sections, id: part.id) }
                HStack {
                    Button("Markdown 가져오기…") { read($part, source: "Markdown") }
                    Button("승인 지식 근거 가져오기…") { read($part, source: "승인 근거") }
                    Button("스프린트 자료 조회") {
                        let store = SprintStore(); notes = store.data.notes.filter { $0.accessible && !$0.localOnly && !$0.revisions.isEmpty }
                        message = store.error.isEmpty ? "열람 가능한 공유 메모 \(notes.count)개 · 로컬 전용 제외" : store.error
                    }
                    if !notes.isEmpty {
                        Menu("메모 추가") {
                            ForEach(notes) { note in Button(note.latest.title) { append(note.latest.body, origin: "스프린트 · "+note.latest.title, to: $part) } }
                        }
                    }
                }
                TextEditor(text: $part.body).font(.body).frame(minHeight: 155).border(.quaternary)
                Text("\(part.body.count)자 · 각주 [^키] · 절·자료 [@키] · 본문은 일반 텍스트로 조판합니다.").font(.caption)
                TextField("비공개 메모 · 출력 제외", text: $part.memo, axis: .vertical)
                HStack { TextField("출처·재출판 권리 근거 (내부)", text: $part.origin); Toggle("재출판 허가 확인", isOn: $part.allowed) }
                DisclosureGroup("OMP 분담 · 저자 선택 승인") {
                    VStack(alignment: .leading) {
                        Text("원고를 자동 전송하지 않습니다. 지시문만 복사한 뒤 허가된 본문과 함께 OMP에 전달하고, 선택한 절의 대체안을 붙여 넣으세요.")
                        HStack {
                            ForEach(["초안 작성", "용어 통일", "중복 검토", "출처 대조"], id: \.self) { task in
                                Button(task + " 지시문") {
                                    let text = "\(chapter.title) / \(part.title) · \(task). 제공한 근거만 사용하고 인용 키와 각주를 보존하세요. 수정 이유와 절 전체 대체안을 분리하세요."
                                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string); message = "지시문만 복사했습니다."
                                }
                            }
                        }
                        TextEditor(text: $part.proposal).frame(height: 100).border(.quaternary)
                        HStack {
                            Button("저자 \(author) · 이 절 대체 승인") { part.body = part.proposal; part.proposal = ""; part.allowed = false }.disabled(!author.bookFilled || !part.proposal.bookFilled)
                            Button("제안 버리기") { part.proposal = "" }
                        }
                    }
                }
            }
            Divider()
        }
    }
    private func append(_ text: String, origin: String, to part: Binding<BookSection>) {
        part.wrappedValue.body += (part.wrappedValue.body.isEmpty ? "" : "\n") + text
        part.wrappedValue.origin += " · " + origin; part.wrappedValue.allowed = false
    }
    private func read(_ part: Binding<BookSection>, source: String) {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .text]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { append(try String(contentsOf: url, encoding: .utf8), origin: source + " · " + url.lastPathComponent, to: part) }
        catch { message = error.localizedDescription }
    }
}

@MainActor private struct BookReviewPanel: View {
    @Binding var review: BookReview
    let proof: BookProof
    @Binding var history: [BookEvent]
    @Binding var message: String
    @Binding var busy: Bool
    let folder: () -> URL?
    @ViewState private var approving = false
    var body: some View {
        Text("현재 단계 · " + review.stage).font(.headline)
        Group {
            if review.channel == "국내 유통사" { TextField("계약 유통사 · 최신 규격과 확인일 (입력 후 활성화)", text: $review.profile) }
            Toggle("형식별 ISBN 필수", isOn: $review.isbnRequired)
            Toggle("계정·계약·세금·정산·콘텐츠 표시 조건 확인", isOn: $review.contract)
            Toggle("편집자 한 명이 목차와 스타일 병합 완료", isOn: $review.merged)
            Toggle("검토자 출처·상호 참조·서체와 저자 변경 승인 대조", isOn: $review.reviewed)
            Toggle("비공개 검수 · 메모·기밀 제외 및 재출판 권리 확인", isOn: $review.privateCheck)
            if !review.printOnly {
                Toggle("Apple Books에서 실제 읽기 확인", isOn: $review.apple)
                Toggle("독립 리더에서도 실제 읽기 확인", isOn: $review.reader)
                Toggle("글자 확대·다크 모드·스크린 리더·목차·각주 왕복·긴 표와 코드 확인", isOn: $review.accessibility)
                if proof.book.fixed { Toggle("채널의 고정형 지원 확인", isOn: $review.fixedAllowed) }
                if proof.warning { TextField("EPUBCheck 경고 검토 근거", text: $review.warningReason) }
            }
            if review.printOnly || review.channel == "직접 배포" {
                Toggle("실물 교정쇄에서 한글·책등·판형·쪽수·제본·도련 확인", isOn: $review.proofRead)
                Toggle("제작처 요구 색상과 실제 출력 조건 일치", isOn: $review.colorChecked)
                Toggle("제작처 PDF/X 필수 · 자동 판정하지 않음", isOn: $review.requiresX)
                if review.requiresX { TextField("실제 PDF/X 검사 결과와 보고서 위치", text: $review.pdfX) }
            }
        }.disabled(!["교정 중", "반려", "판매 중지"].contains(review.stage))
        TextField("접수증 · 심사/서점 확인 근거 · 반려 사유 · 중지 정책", text: $review.evidence)
        HStack {
            ForEach(review.next, id: \.self) { target in
                Button(target + (target == "승인" ? "…" : " 기록")) {
                    if target == "승인" { approving = true } else { advance(target) }
                }
            }
            if review.stage == "승인" { Button("비공개 제출 묶음 저장…") { package() }.buttonStyle(.borderedProminent) }
        }.confirmationDialog("이 판본의 \(review.channel) 제출 파일 제작을 승인할까요? 외부 전송이나 발주가 아닙니다.", isPresented: $approving) {
            Button("제출 파일 제작 승인") { advance("승인") }
        }
        Text("자동 업로드·발주하지 않습니다. 실제 포털에서 별도 승인 후 제출하고, 영수증이나 서점 확인이 있을 때만 다음 단계로 기록하세요.").foregroundStyle(.secondary)
    }
    private func advance(_ stage: String) {
        do {
            history.append(try review.advancing(to: stage, proof: proof)); review.stage = stage; review.evidence = ""
            if stage == "승인" { review.packaged = false }
            message = "\(review.channel) · \(stage) 기록됨. 원고와 이력을 저장하세요."
        } catch { message = error.localizedDescription }
    }
    private func package() {
        guard let parent = folder() else { return }
        busy = true
        let current = review
        Task {
            defer { busy = false }
            do {
                let url = try await Task.detached { try current.package(proof, at: parent) }.value
                review.packaged = true
                history.append(current.event("제출 준비", proof: proof))
                NSWorkspace.shared.activateFileViewerSelecting([url]); message = "비공개 제출 묶음을 저장했습니다. 외부 전송은 하지 않았습니다."
            } catch { message = error.localizedDescription }
        }
    }
}
