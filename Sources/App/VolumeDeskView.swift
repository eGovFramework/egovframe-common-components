import AppKit
import SwiftUI

enum VolumeDeskAccess {
    static func check(_ path: String) async throws { try await check([path]) }

    static func check(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        let registry = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MARU WorkBench/volume-desk/desk.sqlite")
        if access(registry.path, F_OK) != 0 && errno == ENOENT { return }
        try await Task.detached(priority: .utility) {
            let input = try JSONEncoder().encode(["paths": paths])
            _ = try queryData("volume-desk", ["access"], input: String(decoding: input, as: UTF8.self))
        }.value
    }
}

private struct DeskVolume: Decodable, Identifiable {
    let id, name, kind, path, identity, state: String
    let writable: Bool
    let canWrite: Bool?
    let free: Int64
    let detail, alias, lastBackup, lastRestore, share, direction, device, purpose: String?
    let checkpoint: String?
    let verified, paused: Bool?
    var caption: String { name + " · " + String(identity.prefix(10)) }
    var location: String { (alias.map { $0 + ":" } ?? "") + path }
}

private struct DeskJob: Decodable, Identifiable {
    let id, action, state, sprint, started, message: String
    let size, done, speed: Int64
    let due: Double
    let pausable, retryable: Bool?
}

private struct VolumeDeskResponse: Decodable {
    var volumes: [DeskVolume]?
    var jobs: [DeskJob]?
    var tools, changes: [String]?
    var message, token, pin, group: String?
    var size: Int64?
    var blocked: Bool?
    var form: DeskForm?
}

private struct DeskForm: Codable, Equatable {
    var source = "", target = "", action = "copy", purpose = ""
    var include = "", exclude = "", suffix = "", version = "", rate = ""
    var snapshot = "", item = "", keep = "7", keyCopy = false
    var device = "", direction = "sendonly", share = "", recovery = "", propagate = false
    var overwrite = false, approved = false, queued = false, token = "", sprint = "", due = 0
    var transfer: Bool { ["copy", "rsync", "scp", "rclone"].contains(action) }
    var needsTarget: Bool { transfer || ["backup", "restore", "apply"].contains(action) }
}

private struct DeskRegistration: Encodable, Equatable {
    var kind = "local", name = "", path = "", alias = "", host = "", remotePath = "", pin = ""
}

private struct DeskDecision: Identifiable {
    let id = UUID()
    let title, detail: String
    let apply: () -> Void
}

private enum DeskPage: String, CaseIterable {
    case dashboard = "저장소", add = "연결 등록", transfer = "전송", backup = "백업·복원", sync = "동기화", jobs = "작업 이력", tools = "도구 안내"
    var action: String {
        switch self {
        case .backup: return "backup"
        case .sync: return "share"
        default: return "copy"
        }
    }
}

private let deskActions = ["copy":"로컬 복사", "rsync":"rsync", "scp":"SCP", "rclone":"rclone", "backup":"백업", "restore":"복원 시험", "apply":"원위치 복원", "check":"전체 검사", "forget":"보존 정리", "init":"초기화", "share":"폴더 공유", "resolve":"충돌본 복구"]
private let deskKinds = ["local":"로컬", "external":"외장 디스크", "smb":"SMB", "cloud":"클라우드", "sshfs":"SSHFS"]
private func deskBytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

struct VolumeDeskView: View {
    @EnvironmentObject private var sprintStore: SprintStore
    @ViewState private var page = DeskPage.dashboard
    @ViewState private var volumes = [DeskVolume]()
    @ViewState private var jobs = [DeskJob]()
    @ViewState private var tools = [String]()
    @ViewState private var registration = DeskRegistration()
    @ViewState private var form = DeskForm()
    @ViewState private var preview: VolumeDeskResponse?
    @ViewState private var decision: DeskDecision?
    @ViewState private var message = ""
    @ViewState private var busy = false
    @ViewState private var failure = false
    @ViewState private var schedule = false
    @ViewState private var date = Date().addingTimeInterval(3600)
    @ViewState private var choices = [String]()
    @ViewState private var selectingFile = false
    @ViewState private var runner = false

    private var source: DeskVolume? { volumes.first { $0.id == form.source } }
    private var target: DeskVolume? { volumes.first { $0.id == form.target } }
    private var active: [DeskJob] { jobs.filter { ["대기", "진행"].contains($0.state) } }

    private func select(_ section: DeskPage, restoring fields: DeskForm? = nil) {
        page = section
        form = fields ?? DeskForm(action: section.action)
        preview = nil; choices = []; schedule = false
    }

    private var actionSelection: Binding<String> {
        Binding(get: { form.action }, set: { action in
            var fields = DeskForm(source: form.source, action: action)
            if fields.needsTarget { fields.target = form.target }
            select(page, restoring: fields)
        })
    }

    private var sourceSelection: Binding<String> {
        Binding(get: { form.source }, set: { id in
            if page == .sync {
                let shared = volumes.first { $0.id == id }?.share != nil
                form = DeskForm(source: id, action: shared ? "resolve" : "share")
            } else {
                form.source = id; form.snapshot = ""; form.item = ""
            }
            choices = []
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("영역", selection: Binding(get: { page }, set: { select($0) })) {
                    ForEach(DeskPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
                if busy { ProgressView().controlSize(.small) }
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }.help("연결·작업 새로고침")
            }
            if !message.isEmpty {
                Label(message, systemImage: failure ? "exclamationmark.triangle" : "info.circle")
                    .foregroundStyle(failure ? Color.orange : Color.secondary).textSelection(.enabled)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch page {
                    case .dashboard: dashboard
                    case .add: registrationPanel
                    case .transfer, .backup, .sync: planPanel
                    case .jobs: history(jobs)
                    case .tools: toolPanel
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 16)
            }.disabled(busy)
        }
        .padding(16)
        .onChange(of: form) { _, _ in preview = nil }
        .alert(item: $decision) { d in
            Alert(title: Text(d.title), message: Text(d.detail), primaryButton: .default(Text("승인"), action: d.apply), secondaryButton: .cancel(Text("취소")))
        }
        .task(id: runner) {
            while !Task.isCancelled {
                await load()
                do { try await Task.sleep(for: .seconds(runner || !active.isEmpty ? 2 : 20)) } catch { break }
            }
        }
    }

    @ViewBuilder private var dashboard: some View {
        HStack {
            Text("등록 \(volumes.count) · 진행 및 대기 \(active.count)").font(.headline)
            Spacer()
            Button("저장소 추가") { select(.add) }.buttonStyle(.borderedProminent)
        }
        if volumes.isEmpty {
            ContentUnavailableView("등록된 저장소가 없습니다", systemImage: "externaldrive", description: Text("기존 폴더와 Finder 공유를 읽기 전용으로 연결하세요."))
        }
        ForEach(volumes) { v in
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(v.name, systemImage: v.kind == "cloud" ? "cloud" : "externaldrive").font(.headline)
                        Text(deskKinds[v.kind] ?? v.kind)
                        Spacer()
                        Text(v.state)
                        Text(v.writable ? (v.canWrite == false ? "쓰기 불가" : "쓰기 승인") : "읽기 전용")
                        Text(v.free < 0 ? "여유 공간 미확인" : "여유 \(deskBytes(v.free))")
                    }
                    Text(v.location).textSelection(.enabled)
                    Text("원본 ID \(v.identity)").font(.caption.monospaced()).textSelection(.enabled)
                    if let detail = v.detail, !detail.isEmpty { Text(detail).font(.caption) }
                    if let share = v.share { Text("\(share) · \(v.direction ?? "") · \(v.device ?? "")").textSelection(.enabled) }
                    Text("마지막 백업 \(v.lastBackup ?? "없음")    복원 검증 \(v.lastRestore ?? "없음")").foregroundStyle(.secondary)
                    HStack {
                        Button("연결 확인") { volumeAction(v, "recheck") }
                        if v.kind != "cloud" { Button("Finder 열기") { volumeAction(v, "open") } }
                        if v.kind == "sshfs" {
                            Button("안전하게 해제") { confirmVolume(v, "unmount", "읽기 전용 마운트 해제") }
                            Button("해제된 연결 철회") { confirmVolume(v, "revoke", "분리된 연결과 인용 권한 철회") }
                        } else if v.share != nil {
                            syncControls(v)
                            Button("충돌 양본 비교") { select(.sync, restoring: DeskForm(source: v.id, action: "resolve")) }
                        } else {
                            Button(v.writable ? "쓰기 철회" : "쓰기 허용") { confirmVolume(v, "write", v.writable ? "쓰기 권한 철회" : "이 위치에 승인한 작업만 쓰기 허용") }
                            Button("등록 철회") { confirmVolume(v, "revoke", "연결과 인용 권한 철회 · 원본 유지") }
                        }
                    }.controlSize(.small)
                }.padding(6)
            }
        }
        if !active.isEmpty { history(active) }
        if let recent = jobs.first(where: { $0.state == "일시 중지" }) { history([recent]) }
    }

    private var registrationPanel: some View {
        GroupBox("새 저장소 · 읽기 전용") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("유형", selection: $registration.kind) {
                    ForEach(["local", "external", "smb", "cloud", "sshfs"], id: \.self) { Text(deskKinds[$0] ?? $0).tag($0) }
                }.pickerStyle(.segmented)
                TextField("표시 이름", text: $registration.name)
                if registration.kind == "cloud" {
                    Text("Google Drive · OneDrive · Dropbox · Proton Drive · S3 · SFTP · SMB · WebDAV")
                    Text("보호된 ~/.config/rclone/rclone.conf(권한 600)의 기존 연결만 사용합니다. 인증·목록·할당량을 확인합니다. 비밀 값은 입력하지 마세요.").foregroundStyle(.secondary)
                    TextField("rclone 연결 이름 (콜론 제외)", text: $registration.alias)
                    TextField("하위 루트 경로 · 비우면 전체", text: $registration.path)
                } else {
                    if registration.kind == "smb" { Text("Finder에서 서버에 연결한 뒤 승인된 공유 폴더를 고르세요.") }
                    if registration.kind == "sshfs" {
                        Text("미리 검증한 known_hosts만 사용합니다. 보안 설정은 변경하지 않습니다. 미지원 시 SMB나 rclone SFTP를 이용하세요.")
                        TextField("계정@서버", text: $registration.host)
                        TextField("원격 절대 경로", text: $registration.remotePath)
                    }
                    HStack {
                        Text(registration.path.isEmpty ? "폴더를 선택하세요." : registration.path).textSelection(.enabled)
                        Spacer()
                        Button(registration.kind == "sshfs" ? "빈 마운트 폴더 선택" : "폴더 선택") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                            if panel.runModal() == .OK, let url = panel.url { registration.path = url.resolvingSymlinksInPath().path }
                        }
                    }
                }
                Button("신뢰 정보 확인 및 등록") { register(registration) }.buttonStyle(.borderedProminent).disabled(registration.name.isEmpty)
                Text("등록만으로 모델 접근, 동기화 또는 백그라운드 설치를 허용하지 않습니다.").foregroundStyle(.secondary)
            }.padding(8)
        }.onChange(of: registration.kind) { _, kind in registration = DeskRegistration(kind: kind, name: registration.name) }
    }

    @ViewBuilder private var planPanel: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if page != .sync {
                    Picker("작업", selection: actionSelection) {
                        ForEach(page == .backup ? ["backup", "init", "restore", "apply", "check", "forget"] : ["copy", "scp", "rsync", "rclone"], id: \.self) {
                            Text(deskActions[$0] ?? $0).tag($0)
                        }
                    }.pickerStyle(.segmented)
                }
                HStack {
                    picker(["restore", "check", "init", "forget"].contains(form.action) ? "Restic 저장소" : "원본", selection: sourceSelection)
                    if form.needsTarget {
                        Image(systemName: "arrow.right")
                        picker(form.action == "backup" ? "Restic 저장소" : "대상", selection: $form.target)
                    }
                }
                if let source { Text(source.location).textSelection(.enabled) }
                if form.needsTarget, let target { Text("→ " + target.location).textSelection(.enabled) }
                switch page {
                case .sync: syncPanel
                case .backup: backupPanel
                default: transferPanel
                }
                if (form.transfer || form.action == "backup") && form.purpose != "model" {
                    HStack {
                        Toggle("스프린트 예약", isOn: $schedule)
                        if schedule {
                            TextField("예약 ID (영문·숫자·_-)", text: $form.sprint)
                            DatePicker("실행", selection: $date, in: Date()...)
                        } else { Toggle("대기열에 추가", isOn: $form.queued) }
                    }
                    if schedule {
                        let blocks = sprintStore.data.blocks.filter { $0.status == "예약" && $0.start > Date() }
                        if !blocks.isEmpty {
                            Menu("스프린트 시간표에서 선택") {
                                ForEach(blocks.sorted { $0.start < $1.start }) { block in
                                    if let task=sprintStore.data.tasks.first(where: { $0.id == block.taskID }) {
                                        Button(task.title+" · "+block.start.formatted()) {
                                            form.sprint="block_"+block.id.uuidString
                                            date=block.start
                                        }
                                    }
                                }
                            }
                        }
                        Text("앱 실행 중 한 번만 실행합니다. 시간표와 연결한 예약은 변경·취소·시간 초과 시 중지합니다.").font(.caption)
                    }
                }
                Button("양쪽 판본 확인 및 미리보기") {
                    let requested = form
                    request("preview", requested) { if form == requested { preview = $0 } }
                }
                .disabled(source == nil || (form.needsTarget && target == nil) || runner ||
                          (form.action == "resolve" && (source?.paused != true || form.item.isEmpty)))
            }.padding(8)
        }
        if let preview { review(preview) }
    }

    private func picker(_ label: String, selection: Binding<String>) -> some View {
        Picker(label, selection: selection) {
            Text("선택").tag("")
            ForEach(volumes) { Text($0.caption).tag($0.id) }
        }
    }

    @ViewBuilder private var transferPanel: some View {
        Picker("용도", selection: $form.purpose) {
            Text("일반").tag(""); Text("Vault").tag("vault"); Text("OMP 입력").tag("omp")
            Text("모델 캐시").tag("model"); Text("편집 원본").tag("source"); Text("승인 산출물").tag("release")
        }
        if form.purpose == "model" {
            TextField("모델 판본 · 검증 후 로컬 모델 보관함에 추가 및 선택", text: $form.version)
                .onAppear { schedule = false; form.queued = false }
        }
        if form.action == "scp" { Text("단건 파일만 지원 · SSHFS 원본은 고정 호스트 키로 직접 내려받습니다.") }
        HStack {
            Button("원본 파일 조회") {
                let id = form.source
                request("browse", ["id": id]) { result in
                    guard page == .transfer, form.source == id else { return }
                    choices = result.changes ?? []
                    if !choices.contains(form.item) { form.item = "" }
                }
            }.disabled(source == nil)
            if !choices.isEmpty {
                Picker("단일 파일", selection: $form.item) {
                    Text("전체 또는 패턴").tag("")
                    ForEach(choices, id: \.self) { Text($0).tag($0) }
                }.onChange(of: form.item) { _, item in
                    if !item.isEmpty { form.include = ""; form.exclude = "" }
                }
            }
        }
        if source?.kind == "cloud" || target?.kind == "cloud" {
            Text("원격 목록 조회와 내용 재읽기에 제공자의 API·전송 요금이 발생할 수 있습니다.").foregroundStyle(.secondary)
        }
        HStack {
            TextField("포함 패턴 · 예: *.md", text: $form.include).disabled(!form.item.isEmpty)
            TextField("제외 패턴 · 예: tmp/*", text: $form.exclude).disabled(!form.item.isEmpty)
            if form.action != "copy" { TextField("제한 KiB/s · 기본 무제한", text: $form.rate) }
        }
        conflictOptions
        Text("대상에만 있는 파일은 삭제하지 않습니다. 클라우드는 덮어쓰지 않습니다. 보관은 외부 공개·발주 승인이 아닙니다.").foregroundStyle(.secondary)
    }

    private var conflictOptions: some View {
        HStack {
            TextField("충돌 시 보존 이름 접미사", text: $form.suffix)
                .onChange(of: form.suffix) { _, suffix in if !suffix.isEmpty { form.overwrite = false } }
            Toggle("기존 파일 별도 보존 후 덮어쓰기", isOn: $form.overwrite)
                .disabled(!form.suffix.isEmpty || target?.kind == "cloud")
        }
    }

    @ViewBuilder private var backupPanel: some View {
        Text("키체인 접근에서 일반 암호 서비스 ‘MARU Restic’, 계정 ‘volume-desk’를 준비하세요. 복구 키는 별도 기기에도 보관하세요.")
        if form.action == "restore" {
            HStack {
                Button("시점 조회") { listSnapshots(false) }
                TextField("스냅샷 ID", text: $form.snapshot)
                Button("파일 조회") { listSnapshots(true) }.disabled(form.snapshot.isEmpty)
                TextField("상대 경로 · 비우면 전체", text: $form.item)
            }
            if !choices.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(choices, id: \.self) { value in
                            Button(value) {
                                if selectingFile { form.item = value } else { form.snapshot = String(value.suffix(64)); form.item = "" }
                                choices = []
                            }.buttonStyle(.link)
                        }
                    }
                }.frame(maxHeight: 125)
            }
            Text("새 하위 폴더로 시험 복원합니다. 검증 후 원위치 복원에서 별도로 승인하세요.")
        } else if form.action == "apply" {
            Text("원본에는 시험 복원 위치, 대상에는 실제 원위치를 선택하세요. 마지막으로 검증한 복원본만 반영합니다.")
            Toggle("원위치의 기존 파일을 별도 보존 후 덮어쓰기", isOn: $form.overwrite)
        } else if form.action == "forget" {
            HStack {
                TextField("최근 보존 수", text: $form.keep).frame(width: 100)
                Toggle("별도 기기의 복구 키로 접근 가능함을 확인했습니다", isOn: $form.keyCopy)
            }
            Text("최신 전체 복원 시험과 저장소 읽기 검사에 성공한 경우만 정리합니다.")
        } else if form.action == "backup" {
            Text("등록한 루트 전체를 분리된 기존 저장소에 암호화 백업합니다. 새 저장소는 먼저 빈 폴더에 초기화하세요.")
        }
    }

    @ViewBuilder private func syncControls(_ v: DeskVolume) -> some View {
        if v.paused == true {
            Button("동기화 재개") { confirmVolume(v, "resume-sync", "승인한 기기와 동기화 및 삭제 전파 재개") }
        } else {
            Button("동기화 일시 중지") { volumeAction(v, "pause-sync") }
        }
        Button("공유 중지") { confirmVolume(v, "unshare", "Syncthing 공유 해제 · 파일 유지") }
    }

    @ViewBuilder private var syncPanel: some View {
        if let source, let share = source.share {
            Text("\(share) · \(source.direction ?? "") · \(source.device ?? "")").textSelection(.enabled)
            HStack {
                syncControls(source)
                Button("충돌 파일 조회") {
                    request("conflicts", ["id": source.id]) { result in
                        choices = result.changes ?? []
                        form.item = ""
                    }
                }
            }
            Text("동기화를 일시 중지한 뒤 충돌본을 고르세요. 현재 파일과 비교하고 사본 이름 또는 교체를 선택합니다. 두 파일은 모두 보존합니다.")
            Picker("충돌본", selection: $form.item) {
                Text("선택").tag("")
                ForEach(choices, id: \.self) { Text($0).tag($0) }
            }
            conflictOptions
        } else {
            Text("실행 중인 Syncthing의 로컬 기본 GUI와 대기·등록된 상대 기기만 사용합니다. Git·DB·기존 동기화 경로는 허용하지 않습니다.")
            TextField("상대 기기 전체 ID", text: $form.device)
            HStack {
                TextField("공유 폴더 ID", text: $form.share)
                Picker("방향", selection: $form.direction) {
                    Text("송신 전용").tag("sendonly"); Text("수신 전용").tag("receiveonly"); Text("양방향").tag("sendreceive")
                }
            }
            if let source, let checkpoint = source.checkpoint, source.verified == true {
                Button("전체 복원 검증한 백업 사용 · \(checkpoint.prefix(12))") { form.recovery = checkpoint }
            } else {
                Text("백업·복원에서 현재 폴더를 백업한 뒤 해당 시점을 다른 위치에 전체 복원해 검증하세요.")
            }
            TextField("현재 원본의 Restic 백업 ID", text: $form.recovery)
            Toggle("선택한 기기와 전체 폴더의 삭제 전파 승인 · 충돌 양본 및 이전 버전 보존", isOn: $form.propagate)
        }
    }

    private func review(_ plan: VolumeDeskResponse) -> some View {
        GroupBox("변경 미리보기 · \(deskBytes(plan.size ?? 0))") {
            VStack(alignment: .leading, spacing: 8) {
                Text(plan.message ?? "").textSelection(.enabled)
                LazyVStack(alignment: .leading) {
                    ForEach(Array((plan.changes ?? []).enumerated()), id: \.offset) { _, change in Text(change).textSelection(.enabled) }
                }
                Button(schedule ? "계획 승인 및 예약" : "계획 승인 및 실행") { approve(plan) }
                    .buttonStyle(.borderedProminent).disabled(plan.blocked == true || runner)
            }.padding(8)
        }
    }

    private func history(_ list: [DeskJob]) -> some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            if list.isEmpty { Text("기록된 작업이 없습니다.").foregroundStyle(.secondary) }
            ForEach(list) { job in
                GroupBox {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(deskActions[job.action] ?? job.action).bold()
                            Text(job.state)
                            Spacer()
                            Text(job.started)
                            if job.state == "대기" { Button("취소") { request("cancel", ["id":job.id]) { _ in } } }
                            if job.state == "진행" && job.pausable == true {
                                Button("일시 중지") { request("pause", ["id":job.id]) { _ in } }
                            }
                            if job.state == "일시 중지" && job.retryable == true {
                                Button("재개 계획 검토") { retry(job) }.disabled(runner)
                            }
                        }
                        if job.due > 0 { Text("예약 \(job.sprint) · \(Date(timeIntervalSince1970: job.due).formatted())") }
                        if job.state == "진행" { ProgressView(value: Double(job.done), total: Double(max(job.size, 1))) }
                        HStack {
                            Text("\(deskBytes(job.done)) / \(deskBytes(job.size))")
                            if job.speed > 0 { Text("\(deskBytes(job.speed))/s · 남은 시간 \(max(0, job.size-job.done)/job.speed)초") }
                            Spacer()
                            Text("실행 \(job.id)").font(.caption.monospaced()).textSelection(.enabled)
                        }
                        if !job.message.isEmpty { Text(job.message).textSelection(.enabled) }
                    }.padding(6)
                }
            }
        }
    }

    private var toolPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("링크에서 출처와 지원 환경을 검토한 뒤 필요한 도구만 별도로 설치하세요. 서비스와 보안 정책은 자동 변경하지 않습니다.")
            toolRow("scp", "https://man.openbsd.org/scp", "macOS 기본 · 파일 읽기·쓰기 및 SSH 키 · 무료")
            toolRow("rsync", "https://rsync.samba.org/", "파일 읽기·쓰기 · 무료 · 양쪽 판본에서 지원되는 옵션만 사용")
            toolRow("rclone", "https://rclone.org/overview/", "계정·원격 API 접근 · 무료 도구, 제공자별 저장·전송 요금 및 할당량 적용")
            toolRow("sshfs", "https://github.com/libfuse/sshfs", "SSH 키와 마운트 권한 · 무료 · macFUSE 필요")
            Link("macFUSE · 시스템 확장 승인 필요 · 배포·사용 조건 확인", destination: URL(string: "https://www.macfuse.io/")!)
            toolRow("restic", "https://restic.readthedocs.io/", "키체인·백업 폴더 접근 · 무료")
            toolRow("syncthing", "https://docs.syncthing.net/", "기기 간 통신·폴더 읽기/쓰기·로컬 관리 API · 무료")
        }
    }

    private func toolRow(_ name: String, _ url: String, _ note: String) -> some View {
        HStack {
            Link(name, destination: URL(string: url)!).frame(width: 90, alignment: .leading)
            Text(tools.contains(name) ? "실행 파일 확인" : "경로 미확인").foregroundStyle(.secondary)
            Text(note)
        }
    }

    private func retry(_ job: DeskJob) {
        request("retry", ["id": job.id]) { result in
            guard let fields = result.form else { return }
            let section: DeskPage = fields.transfer ? .transfer : (["share", "resolve"].contains(fields.action) ? .sync : .backup)
            select(section, restoring: fields)
            if (fields.action == "resolve" || fields.transfer) && !fields.item.isEmpty { choices = [fields.item] }
        }
    }

    private func confirmVolume(_ v: DeskVolume, _ action: String, _ title: String) {
        var detail = [v.caption, v.location, v.share, v.direction, v.device].compactMap { $0 }.joined(separator: "\n")
        if action == "resume-sync" { detail += "\n복구 시점 " + (v.checkpoint ?? "미확인") }
        decision = DeskDecision(title: title, detail: detail) { volumeAction(v, action) }
    }

    private func volumeAction(_ v: DeskVolume, _ action: String) {
        struct Change: Encodable { let id: String; let allow: Bool; let recovery: String?; let approved: Bool }
        request(action, Change(id: v.id, allow: !v.writable, recovery: v.checkpoint, approved: action == "resume-sync")) { _ in
            preview = nil
            if action == "unshare", page == .sync { select(.sync) }
        }
    }

    private func register(_ fields: DeskRegistration) {
        request("register", fields) { result in
            if let pin = result.pin {
                decision = DeskDecision(title: "SSHFS 연결", detail: result.message ?? "") {
                    var approved = fields; approved.pin = pin; register(approved)
                }
            } else { registration = DeskRegistration(); select(.dashboard) }
        }
    }

    private func listSnapshots(_ files: Bool) {
        request(files ? "files" : "snapshots", ["id": form.source, "snapshot": form.snapshot]) { result in
            selectingFile = files; choices = result.changes ?? []
        }
    }

    private func approve(_ plan: VolumeDeskResponse) {
        var fields = form
        fields.token = plan.token ?? ""; fields.approved = true
        fields.due = schedule ? Int(date.timeIntervalSince1970) : 0
        let paths = (source?.caption ?? "") + (form.needsTarget ? " → " + (target?.caption ?? "") : "")
        let detail = paths + "\n" + (plan.message ?? "") + (schedule ? "\n" + date.formatted() : "")
        decision = DeskDecision(title: (deskActions[form.action] ?? "작업") + " 승인", detail: detail) {
            select(.jobs)
            request("approve", fields, executing: true) { result in
                if let group = result.group { UserDefaults.standard.set(group, forKey: "modelLibrary.lastGroup") }
            }
        }
    }

    private nonisolated static func call(_ action: String, input: Data) async throws -> VolumeDeskResponse {
        try await Task.detached(priority: .utility) {
            let result = try queryData("volume-desk", [action], input: String(decoding: input, as: UTF8.self))
            return try JSONDecoder().decode(VolumeDeskResponse.self, from: result)
        }.value
    }

    @MainActor private func load() async {
        do {
            let result = try await Self.call("status", input: Data("{}".utf8))
            volumes = result.volumes ?? []; jobs = result.jobs ?? []; tools = result.tools ?? []
        } catch { message = error.localizedDescription; failure = true }
    }

    private func refresh() { Task { await load() } }

    private func request<T: Encodable>(_ action: String, _ value: T, executing: Bool = false, then: @escaping (VolumeDeskResponse) -> Void) {
        if executing { runner = true } else { busy = true }
        failure = false; message = executing ? "승인한 계획을 다시 확인하는 중입니다." : ""
        Task { @MainActor in
            defer { if executing { runner = false } else { busy = false } }
            do {
                let result = try await Self.call(action, input: JSONEncoder().encode(value))
                message = result.message ?? ""; then(result)
            } catch { message = error.localizedDescription; failure = true }
            await load()
        }
    }
}
