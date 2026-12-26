import AppKit
import SwiftUI

private struct CircuitResult: Decodable {
    var version, revision, current, token, draft, folder, opening: String?
    var checklist, spec: [String: String]?
    var boards, features, files, info, issues, warnings, busy: [String]?
}

struct CircuitLabView: View {
    @ViewState private var root = ""
    @ViewState private var board = ""
    @ViewState private var scan = CircuitResult()
    @ViewState private var output = CircuitResult()
    @ViewState private var copy = CircuitResult()
    @ViewState private var draft = CircuitResult()
    @ViewState private var review = CircuitResult()
    @ViewState private var spec: [String: String] = [:]
    @ViewState private var reference = ""
    @ViewState private var x = ""
    @ViewState private var y = ""
    @ViewState private var approved = false
    @AppStorage("circuitLab.recentCopy") private var recentCopy = ""
    @ViewState private var viewer = CircuitResult()
    @ViewState private var checks = Set<String>()
    @ViewState private var evidence = ""
    @ViewState private var working = false
    @ViewState private var message = ""
    @ViewState private var pending = ""
    @ViewState private var finalFolder = ""

    private var editing: Bool { copy.token != nil }
    private var supported: Set<String> { Set(scan.features ?? []) }
    private var canInspect: Bool { supported.isSuperset(of: ["ERC", "DRC", "회로도", "BOM", "넷리스트"]) }
    private var canDraft: Bool {
        approved && review.issues?.isEmpty == true && supported.isSuperset(of: ["정합성", "Gerber", "드릴", "좌표", "조립도"])
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Button("프로젝트 폴더 선택") {
                        if let path = directory() {
                            root = path
                            board = ""
                            scan = CircuitResult()
                            spec = [:]
                            run("scan")
                        }
                    }.disabled(editing)
                    Text(root.isEmpty ? "KiCad 프로젝트가 있는 폴더를 선택하세요." : root)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    if working { ProgressView().controlSize(.small) }
                }
                Text("로컬 처리 전용 · 원본은 읽기만 합니다. 임시 사본과 검사 자료는 시스템 정리 시 사라질 수 있습니다.")
                    .font(.callout).foregroundStyle(.secondary)
                if !message.isEmpty { Text(message).foregroundStyle(.red).textSelection(.enabled) }
                if !root.isEmpty { project }
                if !board.isEmpty {
                    requirements
                    if editing { editor }
                    if output.info != nil { report }
                    if editing { manufacturing }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding().disabled(working)
        }
        .onChange(of: spec) { _, _ in invalidate() }
        .confirmationDialog(confirmation, isPresented: Binding(get: { !pending.isEmpty }, set: { if !$0 { pending = "" } }), titleVisibility: .visible, presenting: pending) { action in
            Button("승인", role: action == "discard" ? .destructive : nil) {
                pending = ""
                if action == "handoff" {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: finalFolder)])
                } else if action == "approve" {
                    if let path = directory() { run(action, destination: path) }
                } else { run(action) }
            }
            Button("취소", role: .cancel) { pending = "" }
        }
    }

    private var confirmation: String {
        switch pending {
        case "discard": return "편집 사본과 임시 산출물을 모두 폐기합니까? 확정본은 유지됩니다."
        case "move": return "사본의 \(reference)을(를) X \(x), Y \(y) mm로 이동합니까?"
        case "approve": return "검토한 후보를 새 폴더에 제조본으로 확정합니까? 전송·발주하지 않습니다."
        case "handoff": return "이 제조본을 외부 전달용으로 공개할 권한이 있습니까? 승인 후 Finder에서 선택만 합니다. 발주와 전송은 직접 수행하세요."
        default: return "설계 검토를 승인하고 제조 후보를 생성합니까?"
        }
    }

    private var project: some View {
        GroupBox("1 · 원본 인식") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("KiCad \(scan.version ?? "탐지 중")").bold()
                    Text((scan.features ?? []).joined(separator: " · ")).font(.caption)
                    Spacer()
                    Button("다시 읽기") { run("scan") }.disabled(editing)
                }
                if let rev = scan.revision {
                    Text("원본 SHA-256  " + rev).font(.caption.monospaced()).textSelection(.enabled)
                    DisclosureGroup("설계 파일·계층·라이브러리") { lines((scan.files ?? []) + (scan.info ?? [])) }
                    if let busy = scan.busy, !busy.isEmpty {
                        Text("열림·미저장 가능성: " + busy.joined(separator: ", ")).foregroundStyle(.orange)
                    }
                    if let issues = scan.issues, !issues.isEmpty { lines(issues).foregroundStyle(.red) }
                    if let boards = scan.boards, !boards.isEmpty {
                        Picker("대상 PCB", selection: $board) {
                            ForEach(boards, id: \.self) { Text($0).tag($0) }
                        }.disabled(editing).onChange(of: board) { _, _ in output = CircuitResult(); spec = [:] }
                        HStack {
                            Button("저장본 ERC·DRC 검사") { run("check") }.disabled(editing || !canInspect)
                            Button("편집 사본 만들기") { run("copy") }.disabled(editing || scan.busy?.isEmpty != true)
                            Button("열린 PCB 배치 대조 (IPC)") { run("ipc") }
                        }
                        if !editing && !recentCopy.isEmpty {
                            Button("최근 사본 이어서 편집") { run("resume") }
                            Text("이전과 같은 폴더와 PCB를 선택하세요. 저장한 조건만 복구하며 검토 승인은 다시 받습니다.").font(.caption)
                        }
                    } else { Text(".kicad_pcb 파일을 찾지 못했습니다.") }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private var requirements: some View {
        DisclosureGroup("설계 요구·제조 조건·검증 근거") {
            Grid(alignment: .leading, verticalSpacing: 8) {
                field("전원·커넥터", "전압·전류·커넥터 방향과 정격")
                field("부품 검토 작업", "참조별 단종·대체 조건, 데이터시트 판본과 근거")
                field("핀맵", "J1.1=GND (한 줄에 한 핀)", key: "pinmap")
                field("펌웨어 설정", "J1.1=GND (한 줄에 한 핀)", key: "firmware")
                field("제조 조건", "한 줄에 하나: layers=2 또는 clearance=0.15 · width, via, drill, diff_pair_gap, diff_pair_width (mm)", key: "limits")
                GridRow {
                    Text("기구 조건").foregroundStyle(.secondary)
                    Text("제조 조건에 max_x, max_y(최대 폭·높이 mm), holes, keepouts(정확한 개수)도 입력할 수 있습니다.").font(.caption)
                }
                field("기구 대조", "외곽·장착홀·금지 영역·간섭 검토 근거")
                field("빌드·보드 시험", "펌웨어 판본과 빌드·보드 시험 기록 경로")
                ForEach(["열", "전원", "신호", "EMC", "실물 시험"], id: \.self) { name in
                    GridRow {
                        Text(name)
                        HStack {
                            TextField("측정 근거 또는 시험 기록 경로", text: Binding(
                                get: { spec[name] ?? "" },
                                set: { spec[name] = $0; spec[name + " 판정"] = "미확인" }
                            )).textFieldStyle(.roundedBorder)
                            Picker(name, selection: binding(name + " 판정", defaultValue: "미확인")) {
                                ForEach(["미확인", "통과", "실패"], id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden().frame(width: 110)
                            .disabled(spec[name, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }.padding(.top, 8)
            Text("ERC·DRC 통과는 열·전원·신호·EMC·실물 시험 통과를 의미하지 않습니다. 입력한 근거는 제조 후보에 포함됩니다.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func binding(_ name: String, defaultValue: String = "") -> Binding<String> {
        Binding(get: { spec[name] ?? defaultValue }, set: { spec[name] = $0 })
    }

    private func field(_ title: String, _ hint: String, key: String? = nil) -> some View {
        GridRow {
            Text(title)
            TextField(hint, text: binding(key ?? title), axis: .vertical)
                .lineLimit(1...6).textFieldStyle(.roundedBorder)
        }
    }

    private var editor: some View {
        GroupBox("2 · 사본 편집과 변경 대조") {
            VStack(alignment: .leading, spacing: 9) {
                if let path = copy.folder {
                    Text(path).font(.caption).textSelection(.enabled)
                    HStack {
                        Button("회로도 사본 열기") { openDesign(path, ext: "kicad_sch") }
                        Button("PCB 배치·배선") { openDesign(path, ext: "kicad_pcb") }
                        Button("사본 폴더") { open(path) }
                        Spacer()
                        Button("사본 폐기", role: .destructive) { pending = "discard" }
                    }
                }
                Button("사본에 설계 조건·근거 저장") { run("save") }
                Text("KiCad에서 저장하고 창을 닫은 후 대조하세요. 부품 위치는 절대 좌표(mm)입니다.").font(.callout)
                HStack {
                    TextField("참조 (R1)", text: $reference)
                    TextField("X", text: $x)
                    TextField("Y", text: $y)
                    Button("이동 승인…") { pending = "move" }.disabled(reference.isEmpty || Double(x) == nil || Double(y) == nil)
                    Button("이 부품 원복") { run("undo") }.disabled(reference.isEmpty)
                }
                HStack {
                    Button("원본 ↔ 사본 대조·재검사") { run("review") }.buttonStyle(.borderedProminent).disabled(!canInspect)
                    Button("STEP·3D 렌더") { run("model") }.disabled(!supported.isSuperset(of: ["STEP", "렌더"]))
                    if let path = review.folder {
                        Button("원본 PDF") { open(path + "/original/schematic.pdf") }
                        Button("사본 PDF") { open(path + "/schematic.pdf") }
                    }
                }
            }.padding(6)
        }
    }

    private var report: some View {
        GroupBox("검사·검토 작업") {
            VStack(alignment: .leading, spacing: 8) {
                if let errors = output.issues {
                    Text(errors.isEmpty ? "필수 오류 없음" : "필수 오류 \(errors.count)건 · 해결 후 재검사")
                        .foregroundStyle(errors.isEmpty ? Color.green : Color.red)
                    if !errors.isEmpty { lines(errors) }
                }
                if let warnings = output.warnings, !warnings.isEmpty {
                    DisclosureGroup("경고 \(warnings.count)건 · 설계자 확인 필요") { lines(warnings) }
                }
                lines(output.info ?? [])
                if let path = output.folder { Button("검사·산출물 폴더 열기") { open(path) } }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private var manufacturing: some View {
        GroupBox("3 · 제조 후보와 확정") {
            VStack(alignment: .leading, spacing: 9) {
                Toggle("회로·기구·부품·핀맵·실크·극성·커넥터 방향과 경고를 검토했습니다", isOn: $approved)
                    .disabled(review.issues?.isEmpty != true)
                Button("제조 후보 생성…") { pending = "draft" }.disabled(!canDraft)
                if draft.draft != nil {
                    if let folder = draft.folder {
                        HStack {
                            Button("후보 폴더") { open(folder) }
                            Button("앞면 조립도") { open(folder + "/assembly-F.pdf") }
                            Button("뒷면 조립도") { open(folder + "/assembly-B.pdf") }
                            Button("GerbView로 다시 열기") { run("reopen") }
                        }
                    }
                    if let checklist = viewer.checklist, viewer.opening != nil {
                        lines(draft.info ?? [])
                        DisclosureGroup("GerbView에 요청한 파일 \(viewer.files?.count ?? 0)개") { lines(viewer.files ?? []) }
                        ForEach(checklist.keys.sorted(), id: \.self) { key in
                            Toggle(checklist[key] ?? key, isOn: Binding(get: { checks.contains(key) }, set: { selected in
                                if selected { checks.insert(key) } else { checks.remove(key) }
                            }))
                        }
                        TextField("실제 검토 근거 · 수량, 제외 사유 등 (제조본에 포함)", text: $evidence, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                        Button("제조본 확정…") { pending = "approve" }
                            .disabled(checks != Set(checklist.keys) || evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !canDraft)
                    }
                }
                if !finalFolder.isEmpty {
                    Text(finalFolder).textSelection(.enabled)
                    Button("외부 전달 별도 승인…") { pending = "handoff" }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private func lines(_ values: [String]) -> some View {
        Text(values.joined(separator: "\n")).font(.callout.monospaced()).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func directory() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    private func openDesign(_ base: String, ext: String) {
        let url = URL(fileURLWithPath: base).appendingPathComponent(board).deletingPathExtension().appendingPathExtension(ext)
        open(url.path)
    }

    private func open(_ path: String) {
        if !NSWorkspace.shared.open(URL(fileURLWithPath: path)) { message = "파일 또는 연결된 앱을 찾을 수 없습니다." }
    }

    private func clearViewer() {
        viewer = CircuitResult()
        checks.removeAll()
        evidence = ""
    }

    private func invalidate() {
        approved = false
        clearViewer()
        draft = CircuitResult()
        review = CircuitResult()
        finalFolder = ""
    }

    private func run(_ action: String, destination: String = "") {
        if action == "reopen" { clearViewer() }
        if action == "review" { invalidate() }
        let request: [String: Any] = ["root": root, "board": board, "revision": scan.revision ?? "",
                                      "token": action == "resume" ? recentCopy : (copy.token ?? ""), "current": copy.current ?? "", "spec": spec,
                                      "opening": viewer.opening ?? "", "checks": checks.sorted(), "evidence": evidence,
                                      "ref": reference, "x": x, "y": y, "confirmed": ["move", "draft", "approve"].contains(action),
                                      "draft": draft.draft ?? "", "destination": destination]
        guard let data = try? JSONSerialization.data(withJSONObject: request) else { return }
        let input = String(decoding: data, as: UTF8.self)
        working = true
        message = ""
        Task { @MainActor in
            defer { working = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try JSONDecoder().decode(CircuitResult.self, from: queryData("circuit-lab", [action], input: input))
                }.value
                if let current = result.current { copy.current = current }
                output = result
                switch action {
                case "scan":
                    scan = result
                    board = result.boards?.first ?? ""
                    output = CircuitResult()
                case "copy", "resume":
                    copy = result
                    recentCopy = result.token ?? ""
                    if let saved = result.spec { spec = saved }
                case "discard": copy = CircuitResult(); recentCopy = ""; invalidate()
                case "save", "move", "undo": invalidate()
                case "review": review = result
                case "draft": draft = result; clearViewer()
                case "reopen": viewer = result
                case "approve": finalFolder = result.folder ?? ""; draft = CircuitResult(); clearViewer()
                default: break
                }
            } catch { message = error.localizedDescription }
        }
    }
}
