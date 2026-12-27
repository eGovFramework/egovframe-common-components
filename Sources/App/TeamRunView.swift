import SwiftUI

private struct TeamRunSnapshot: Decodable {
    struct Schedule: Decodable {
        let id, owner, revision: String
        let last: Int
        let conflict, active: Bool
    }
    struct Handback: Decodable {
        struct Item: Decodable {
            let runID, taskID, status: String
            let generation: Int
        }
        let id, revision: String
        let last, until: Int
        let reviewed: Bool
        let pending: [Item]
    }
    struct Report: Decodable {
        let sprint, runID: String
        let remaining, done, failed, decisions, next: Int
    }
    struct Probe: Decodable { let slots, survivors: Int; let seconds: Double }
    struct Entry: Decodable { let seq, at: Int; let title, taskID: String }
    struct Job: Decodable {
        let taskID, path, kind, owner, reason, status, tree, check, session, artifactDigest: String
        let last, attempt, generation, cost, leaseUntil: Int
    }
    struct Run: Decodable {
        let project, model, baseSHA, runID, revision, mode, sprint, device: String
        let slots, concurrent, start, expires, budget, daily, dailySpent, reserve, spent, rate, retry: Int
        let approved, alerts: Bool
        let tasks: [Job]
    }
    let stopped, installed, persistent, runnerActive: Bool
    let hermesLive, unverified, readOnly: Bool?
    let briefingAt, checked: Int?
    let briefing: [Report]?
    let currentBriefing: [Report]
    let returns: [String:Handback]?
    let heartbeat, conflicts: Int
    let device, notice: String
    let capacity: Int?
    let probes: [String:Probe]?
    let schedules: [String:Schedule]
    let runs: [Run]
    let events: [Entry]
    let comparison: [String:String]?
    let samples: String
}

private func teamDate(_ seconds: Int) -> String {
    seconds > 0 ? Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date:.abbreviated, time:.standard) : "없음"
}

private let teamKinds = ["diagnose":"진단", "docs":"문서 정정", "test":"테스트 추가"]
private let teamModes = ["observe":"관찰", "propose":"제안", "auto":"승인 범위 자동 실행"]
private let teamStates = ["waiting":"대기", "claimed":"선점", "running":"실행", "review":"검토 대기", "done":"완료", "hold":"승인 대기", "limit":"한도 정지", "daily":"일일 정지", "cancelled":"취소", "failed":"검증 실패"]

struct TeamRunView: View {
    @EnvironmentObject private var sprintStore: SprintStore
    private typealias Run = TeamRunSnapshot.Run
    private typealias Job = TeamRunSnapshot.Job
    @ViewState private var board: TeamRunSnapshot?
    @ViewState private var loading = false
    @ViewState private var error = ""
    @ViewState private var page = 0
    @ViewState private var host = ""
    @ViewState private var target = ""
    @ViewState private var project = ""
    @ViewState private var sprint = ""
    @ViewState private var observed = ""
    @ViewState private var model = ""
    @ViewState private var mode = "observe"
    @ViewState private var paths = ""
    @ViewState private var kind = "diagnose"
    @ViewState private var slots = 4
    @ViewState private var concurrent = 4
    @ViewState private var budget = 0
    @ViewState private var daily = 0
    @ViewState private var requestNumber = 0
    @ViewState private var rate = 1
    @ViewState private var reserve = 1
    @ViewState private var retry = false
    @ViewState private var alerts = false
    @ViewState private var start = Date()
    @ViewState private var expires = Date().addingTimeInterval(3600)
    @ViewState private var schedules = ""
    @ViewState private var samples = ""
    @ViewState private var confirmation = ""
    @ViewState private var pending: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("SSH 별칭 · 비우면 이 Mac", text: $host).frame(maxWidth: 220)
                Button("실행기 연결") {
                    if target != host {
                        schedules = ""; observed = ""; samples = ""
                        project = ""; paths = ""; sprint = ""; model = ""
                    }
                    target = host; board = nil; send("status")
                }.disabled(loading)
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button("새로 고침") { send("status") }.disabled(loading)
                if board?.readOnly == true {
                    Text("기록 읽기 전용").foregroundStyle(.orange)
                } else if board?.stopped == true {
                    Button("정지 해제") { confirm("미완료 작업을 확인했습니까? 기존 승인은 복구되지 않습니다.") { send("resume") } }
                } else {
                    Button("전체 긴급 정지", role: .destructive) { send("stop", emergency:true) }.disabled(board == nil)
                }
            }
            if let board {
                if board.readOnly == true {
                    Text("\(board.device) · 저장된 내역입니다. 현재 실행 상태와 잔여 비용은 확인할 수 없습니다.").font(.caption)
                } else {
                    Text("\(board.device)  ·  OMP \(board.installed ? "설치됨" : "없음")  ·  \(board.stopped ? "전체 정지" : "마지막 실행기 신호 " + teamDate(board.heartbeat))  ·  자원 상한 \(board.capacity.map(String.init) ?? "측정 전")  ·  파일 충돌 \(board.conflicts)").font(.caption)
                }
                if board.unverified == true {
                    Text("Hermes 조회 실패 · 배정 중단. 봇 · 예약에서 다시 대조하세요.").foregroundStyle(.orange)
                }
                if board.returns?.values.contains(where: { !$0.reviewed }) == true {
                    Button("반납 내역 · 미완료 작업 대조") { page = 2 }
                }
                if !board.notice.isEmpty { Text(board.notice).foregroundStyle(.orange) }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            Picker("보기", selection: $page) {
                Text("가동 현황").tag(0); Text("작업 계약").tag(1); Text("봇 · 예약").tag(2)
                Text("아침 보고").tag(3); Text("호환성 시험").tag(4)
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                if let board {
                    VStack(alignment: .leading, spacing: 14) {
                        switch page {
                        case 1: contract.disabled(board.readOnly == true)
                        case 2: roles(board).disabled(board.readOnly == true)
                        case 3: briefing(board)
                        case 4: compatibility(board).disabled(board.readOnly == true)
                        default: dashboard(board)
                        }
                    }.frame(maxWidth:.infinity, alignment:.leading).textSelection(.enabled).padding(4)
                }
            }
        }.padding()
        .alert("범위 확인", isPresented: Binding(get:{ pending != nil }, set:{ if !$0 { pending = nil } })) {
            Button("취소", role:.cancel) { pending = nil }
            Button("확인") { let work = pending; pending = nil; work?() }
        } message: { Text(confirmation) }
        .task {
            send("status")
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(4)) } catch { return }
                if !loading && board?.readOnly != true && board?.runs.contains(where: { $0.approved && $0.tasks.contains { ["waiting","claimed","running","daily"].contains($0.status) } }) == true { send("status") }
            }
        }
    }

    private var contract: some View {
        GroupBox("마루 · 실행 계약 / 하루 · 읽기 전용 검토") {
            VStack(alignment:.leading, spacing:12) {
                Picker("권한", selection:$mode) { ForEach(["observe", "propose", "auto"], id:\.self) { Text(teamModes[$0]!).tag($0) } }
                TextField("지정 기기의 Git 저장소 절대 경로", text:$project)
                HStack {
                    TextField("스프린트 · 사건 ID", text:$sprint)
                    Menu("작업에서 연결") {
                        ForEach(sprintStore.data.tasks.filter { $0.status != "완료" }) { task in
                            Button(task.title) {
                                sprint=task.id.uuidString
                                if !task.project.isEmpty { project=task.project }
                                if let block=sprintStore.data.blocks.filter({ $0.taskID==task.id && $0.status=="예약" && $0.start>Date() }).min(by:{ $0.start<$1.start }) {
                                    start=block.start
                                    expires=block.end
                                }
                            }
                        }
                    }.disabled(sprintStore.data.tasks.allSatisfy { $0.status=="완료" })
                }
                if let linked=sprintStore.data.tasks.first(where: { $0.id.uuidString==sprint }) {
                    Text(linked.title+" · 작업과 시각만 참조합니다. 자료·본문은 전송하지 않으며 이후 예약 변경은 별도로 검토하세요.").font(.caption)
                }
                TextField("기기에 저장된 Ollama 모델 (127.0.0.1:11434)", text:$model)
                Picker("등록 유형", selection:$kind) { ForEach(["diagnose", "docs", "test"], id:\.self) { Text(teamKinds[$0]!).tag($0) } }
                Text("HEAD 기준 공개 텍스트 · 한 줄에 파일 하나 (24 KB 이하). 경로 앞에 docs: 또는 test: 를 붙여 유형을 섞을 수 있습니다.").font(.caption)
                TextEditor(text:$paths).font(.body.monospaced()).frame(minHeight:72).border(.secondary.opacity(0.3))
                HStack {
                    Picker("OMP", selection:$slots) { ForEach([4,6,8], id:\.self) { Text("\($0)개").tag($0) } }.frame(width:150)
                    Stepper("모델 동시 요청 \(concurrent)", value:$concurrent, in:1...8)
                    Toggle("유실 시 한 번 재배정", isOn:$retry)
                }
                HStack {
                    Text("호출당 배정액"); TextField("원", value:$rate, format:.number)
                    Text("총 한도"); TextField("원", value:$budget, format:.number)
                    Text("일일"); TextField("원", value:$daily, format:.number)
                    Text("예비량"); TextField("원", value:$reserve, format:.number)
                }
                Text("원 단위 내부 비용 상한입니다. 실패와 재시도도 차감합니다. 외부 유료 모델·명령·하위 에이전트·원격 게시 금지.").font(.caption)
                DatePicker("근무 시작", selection:$start)
                DatePicker("승인 만료 (최대 7일)", selection:$expires)
                Toggle("승인 대기·유실·긴급 정지를 운영 알림으로 전달", isOn:$alerts)
                Button("계약 작성 · 실행 전 검토") {
                    let jobs = paths.split(separator:"\n").map { line -> [String:String] in
                        let pair = line.split(separator:":", maxSplits:1)
                        return pair.count == 2 ? ["kind":String(pair[0]), "path":String(pair[1])] : ["kind":kind, "path":String(line)]
                    }
                    send("register", ["project":project, "sprint":sprint, "mode":mode, "model":model, "tasks":jobs, "slots":slots, "concurrent":concurrent, "budget":budget, "daily":daily, "rate":rate, "reserve":reserve, "retry":retry ? 1 : 0, "alerts":alerts, "start":Int(start.timeIntervalSince1970), "expires":Int(expires.timeIntervalSince1970)])
                }.buttonStyle(.borderedProminent).disabled(loading || paths.isEmpty || project.isEmpty || model.isEmpty)
            }.padding(6)
        }
    }

    @ViewBuilder private func dashboard(_ data:TeamRunSnapshot) -> some View {
        if data.runs.isEmpty && data.readOnly != true {
            ContentUnavailableView("배정된 작업 없음", systemImage:"person.3", description:Text("봇 · 예약에서 기존 실행자를 대조한 뒤 작업 계약을 작성하세요."))
        }
        ForEach(data.runs, id:\.runID) { run in
            GroupBox {
                VStack(alignment:.leading, spacing:9) {
                    Text("\(run.project)  ·  \(run.sprint)").font(.headline)
                    Text("\(run.baseSHA)\n\(run.device) · \(teamModes[run.mode] ?? run.mode) · \(run.model) · OMP \(run.slots)개 / 동시 \(run.concurrent)개 · 재시도 \(run.retry)회")
                    Text("\(teamDate(run.start)) ~ \(teamDate(run.expires)) · 호출당 \(run.rate)원 · \(run.spent)/\(run.budget)원 · 예비 \(run.reserve)원")
                    Text("\(data.readOnly == true ? "기록된 일일 사용량" : "오늘") \(run.dailySpent)/\(run.daily)원 · \(run.alerts ? "운영 알림 켜짐" : "운영 알림 꺼짐")")
                    Button("조건 복사 · 새 계약") {
                        project = run.project; sprint = run.sprint; model = run.model
                        slots = run.slots; concurrent = run.concurrent; daily = run.daily
                        budget = run.budget; rate = run.rate; reserve = run.reserve
                        retry = run.retry > 0; alerts = run.alerts; mode = run.mode
                        start = Date(); expires = start.addingTimeInterval(3600)
                        paths = run.tasks.filter { $0.status != "done" }.map { "\($0.kind):\($0.path)" }.joined(separator:"\n")
                        page = 1
                    }.disabled(data.readOnly == true)
                    if run.mode == "auto" && data.readOnly != true {
                        if run.approved {
                            HStack {
                                Button("이번만 중지") { act("pause", run) }
                                if run.tasks.contains(where: { ["waiting","claimed","running","daily"].contains($0.status) }) {
                                    if data.runnerActive {
                                        Text("독립 실행기 동작 중").font(.caption)
                                    } else {
                                        Button("실행기 다시 시작") { act("wake", run) }.disabled(loading || data.stopped)
                                        Text("실행기 미확인 · 기존 임대가 끝날 때까지 중복 배정하지 않습니다.").font(.caption)
                                    }
                                }
                            }
                        } else if run.tasks.contains(where: { ["waiting","hold"].contains($0.status) && $0.attempt <= run.retry }) {
                            Button("범위 승인 후 계속") {
                                confirm("\(run.device)에서 승인한 공개 사본을 로컬 모델 \(run.model)에 보냅니다. \(run.budget)원 한도 · \(teamDate(run.expires)) 만료. 독립 실행기 동작 중에는 앱 종료 후에도 계속됩니다. 비밀이나 고객 자료가 없습니까?") { act("approve", run) }
                            }.disabled(data.stopped || loading || data.schedules["queue"]?.owner != "team")
                            if data.schedules["queue"]?.owner != "team" {
                                Button("봇 · 예약에서 대기열 인계") { page = 2 }
                            }
                        }
                    } else if run.mode == "propose" && data.readOnly != true {
                        Text("마루 제안 · 독립 작업 \(min(run.slots, run.concurrent, run.tasks.count, (run.budget-run.reserve)/run.rate))개부터 시작하고 하루 검토 뒤 직접 승인하세요.")
                    }
                    ForEach(run.tasks, id:\.taskID) { task in job(task, run) }
                }.frame(maxWidth:.infinity, alignment:.leading).padding(5)
            }
        }
        DisclosureGroup("실행 기록 · 읽기 전용") {
            ForEach(data.events.reversed(), id:\.seq) { event in
                Text("#\(event.seq) · \(teamDate(event.at)) · \(event.taskID.prefix(8)) \(event.title)").frame(maxWidth:.infinity, alignment:.leading)
            }
        }
    }

    @ViewBuilder private func job(_ task:Job, _ run:Run) -> some View {
        Divider()
        HStack {
            Text(teamStates[task.status] ?? task.status).bold()
            Text("\(teamKinds[task.kind] ?? task.kind) · \(task.path)")
            Spacer()
            if ["claimed","running","waiting","hold","limit","daily"].contains(task.status) { Button("중지") { act("cancel",run,task) } }
            if ["failed","hold","cancelled"].contains(task.status) {
                if task.attempt > run.retry { Text("재시도 소진 · 새 계약 필요").font(.caption) }
                else if run.approved { Button("재배정") { act("retry",run,task) } }
            }
            if task.status == "review" {
                Button("수정 요청") { act("reject",run,task) }
                Button("검토 완료") { confirm("보고서와 변경을 직접 확인했습니까? 원본 반영·게시·병합은 하지 않습니다.") { act("accept",run,task) } }
            }
        }.disabled(board?.readOnly == true)
        Text("\(task.reason) · \(task.cost)원 · \(teamDate(task.last)) · 세대 \(task.generation) · 담당 \(task.owner.isEmpty ? "없음" : String(task.owner.prefix(8)))").font(.caption)
        if !task.tree.isEmpty {
            DisclosureGroup("작업 트리 · 검증 근거") {
                Text("\(task.tree)\n작업 \(task.taskID) · 세션 \(task.session)\n임대 만료 \(teamDate(task.leaseUntil))\n\(task.check) \(task.artifactDigest)").font(.caption.monospaced())
                if target.isEmpty { Button("격리 폴더 열기") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:task.tree)]) } }
            }
        }
        if target.isEmpty && board?.readOnly != true {
            ExecutionHandoff(project: run.project, taskID: task.taskID, runID: run.runID) { send("status") }
                .id(task.taskID)
        }
    }

    @ViewBuilder private func roles(_ data:TeamRunSnapshot) -> some View {
        Text("마루 · 운영 / 하루 · 독립 검사").font(.headline)
        Text("실행 기기·허용 프로젝트·근무 시간·모델·예산은 계약별로 고정합니다. 마루는 등록 작업만 배정하고 하루는 해시와 구문만 검사합니다. 두 역할 모두 자체 승인이나 임의 명령은 불가능합니다.")
        Button(data.persistent ? "로그인 후 자동 복구 끄기" : "로그인 후 자동 복구 등록") {
            confirm("\(data.device)의 LaunchAgent 설정을 변경합니다. 유효한 계약만 복구하며 다른 기기로 넘기지 않습니다.") { send("persist", ["enable":!data.persistent]) }
        }
        Divider()
        Text("Hermes 읽기 전용 예약 대조").font(.headline)
        if target.isEmpty {
            Button("등록한 원격 서비스의 Hermes 예약 수 확인") {
                observed = ""
                send("observe")
            }.disabled(loading)
            if !observed.isEmpty { Text(observed).font(.callout) }
        }
        HStack {
            Button("설치 판본 확인 · 예약 읽기") { send("hermes") }.disabled(loading)
            Text(data.hermesLive == true ? "CLI 연동 · 실행 중 주기적 대조" : "수동 사본 · 변경 시 직접 재대조 필요").font(.caption)
            Text("마지막 대조 \(teamDate(data.checked ?? 0))").font(.caption)
        }
        Text("브리핑과 무과금 RPC 2개 시험은 인계한 항목만 실행기 현지 시각 오전 7시부터 하루 한 번 처리합니다.").font(.caption)
        Text("설치본에서 확인한 예약을 JSON 배열로 입력하세요. 예: [{\"kind\":\"queue\",\"id\":\"job-1\",\"last\":0,\"active\":true}] · kind는 queue / benchmark / briefing, last는 Unix 초입니다. 기존 예약이 전혀 없을 때만 []를 사용하세요.").font(.caption)
        TextEditor(text:$schedules).font(.body.monospaced()).frame(height:75)
        Button("대조 · 기존 실행자 우선") {
            confirm("전체 예약을 확인했습니까? 수동 사본 대조 후에는 Hermes 자동 조회를 중단합니다.") {
                importRows(schedules, key:"rows", action:"reconcile")
            }
        }.disabled(loading || schedules.isEmpty)
        ForEach(["queue","benchmark","briefing"], id:\.self) { key in
            if let row = data.schedules[key] { schedule(key, row, data) }
        }
    }

    @ViewBuilder private func schedule(_ key:String, _ row:TeamRunSnapshot.Schedule, _ data:TeamRunSnapshot) -> some View {
        let receipt = data.returns?[key]
        let owned = row.owner == "team"
        let owner = data.unverified == true ? "미확인" : row.active ? "기존 시스템 담당" : owned ? "WorkBench 담당" : "관찰만"
        Divider()
        HStack {
            Text(["queue":"OMP 대기열", "benchmark":"일일 벤치마크", "briefing":"브리핑"][key]!).bold()
            Text("\(row.id) · \(teamDate(row.last)) · \(owner)")
            if row.conflict { Text("중복 · 인계 불가").foregroundStyle(.red) }
            Spacer()
            if !row.active && !row.conflict {
                Button(owned ? "반납" : "인계") {
                    let prompt = owned ? "새 배정을 멈추고 실행권을 회수합니다. 반납 내역을 대조한 뒤 기존 예약을 직접 복구하세요." : "기존 배정 중단과 마지막 처리 시각을 확인했습니까? 중복 실행하지 마세요."
                    confirm(prompt) {
                        send("handover", ["kind":key, "id":row.id, "last":row.last, "revision":row.revision,
                                          "owner":owned ? "observe" : "team", "stopped":true])
                    }
                }.disabled(loading || (!owned && (data.stopped || data.unverified == true || receipt?.reviewed == false)))
            }
        }
        if let receipt {
            Text("반납 \(receipt.id) · 마지막 처리 \(teamDate(receipt.last)) (Unix \(receipt.last)) · 미완료 \(receipt.pending.count)건")
            if receipt.reviewed { Text("반납 내역 대조 완료 · Hermes 설정은 변경하지 않았습니다.").font(.caption) }
            else {
                ForEach(receipt.pending, id:\.taskID) { item in
                    Text("\(item.runID) / \(item.taskID) · 세대 \(item.generation) · \(teamStates[item.status] ?? item.status)").font(.caption.monospaced())
                }
                Text("\(teamDate(receipt.until)) 이후 실행 중단과 미완료 건을 확인하세요. 기존 예약을 복구할 때 마지막 처리 이후부터 직접 재개하세요.").font(.caption)
                Button("반납 내역 대조 완료") {
                    confirm("중복 처리되지 않도록 대조했습니까? Hermes 예약은 직접 제어하지 않습니다.") {
                        send("reviewreturn", ["kind":key, "revision":receipt.revision])
                    }
                }.disabled(loading)
            }
        }
    }

    @ViewBuilder private func briefing(_ data:TeamRunSnapshot) -> some View {
        Text("하루 · 스프린트별 보고").font(.headline)
        if let reports = data.briefing {
            Text("저장한 아침 보고 · \(teamDate(data.briefingAt ?? 0))").bold()
            if reports.isEmpty { Text("보고 당시 등록된 계약이 없습니다.") }
            ForEach(reports, id:\.runID) { item in
                let title = sprintStore.data.tasks.first { $0.id.uuidString == item.sprint }?.title
                Text(title ?? (item.sprint.isEmpty ? item.runID : item.sprint)).bold()
                Text("완료 \(item.done) · 검증 실패 \(item.failed) · 결정 필요 \(item.decisions) · 남은 비용 \(item.remaining)원 · 다음 일정 \(teamDate(item.next))")
            }
        } else {
            Text("저장된 아침 보고가 없습니다. 봇 · 예약에서 브리핑 인계 후 실행기 시각 오전 7시부터 생성합니다.")
        }
        Divider()
        if data.readOnly == true {
            Text("일부 기록을 확인할 수 없어 현재 보고는 계산하지 않습니다.")
        } else {
            currentBriefing(data)
        }
    }

    @ViewBuilder private func currentBriefing(_ data:TeamRunSnapshot) -> some View {
        Text("현재 상태").font(.headline)
        ForEach(data.runs, id:\.runID) { run in
            let done = run.tasks.filter { $0.status == "done" }.count
            let failed = run.tasks.filter { $0.status == "failed" }.map(\.path)
            let pending = run.tasks.filter { ["hold","review","limit"].contains($0.status) || (!run.approved && $0.status == "waiting") }.map(\.path)
            Text(run.sprint.isEmpty ? run.project : run.sprint).bold()
            let next = data.currentBriefing.first { $0.runID == run.runID }?.next ?? 0
            Text("완료 \(done)/\(run.tasks.count) · 검증 실패 \(failed.isEmpty ? "없음" : failed.joined(separator:", "))\n결정 필요 \(pending.isEmpty ? "없음" : pending.joined(separator:", "))\n남은 비용 \(run.budget-run.spent)원 (예비 \(run.reserve)원) · 다음 일정 \(teamDate(next))")
            Divider()
        }
    }

    @ViewBuilder private func compatibility(_ data:TeamRunSnapshot) -> some View {
        Text("직접 실행 · 무과금 RPC 수명 시험").font(.headline)
        Text("독립 프로세스를 열고 하나만 취소한 뒤 나머지 세션 ID와 대화가 그대로인지 확인합니다. 모델 작업 비교와 별개입니다.")
        ForEach([2,4,6,8], id:\.self) { n in
            HStack {
                Button("\(n)개 시험") { send("probe", ["slots":n]) }.disabled(loading)
                if let result = data.probes?[String(n)] { Text("\(result.seconds, specifier:"%.2f")초 · 1개 취소 · \(result.survivors)개 유지 · 0원") }
            }
        }
        Divider()
        Text("Agensh + OMP · 별도 Linux 시험 환경 전용").font(.headline)
        Text("ACP 권한 거부·취소·교체 확인 전에는 사용하지 않습니다. 같은 기준과 백로그의 직접/Agensh 4·6·8개 결과를 각각 3회씩 JSON 배열로 가져오세요.")
        Text("실험 연결이 끊기면 Linux 드라이버의 status로 같은 승인 입력을 대조하세요. 완료 결과는 재사용하고, 처리 여부가 불명확한 작업은 새 실행 ID로 재승인해야 합니다.").font(.caption)
        DisclosureGroup("직접 실행 측정값 · 완료한 8건 이상 묶음") {
            Text("감사 후 unauthorized(무단 전송)·duplicates(중복 반영)·merges(미승인 병합)의 null을 실제 건수로 채우세요. Agensh 기록에는 acp 검사 결과가 필요합니다.")
            Text(data.samples).font(.caption.monospaced()).textSelection(.enabled)
        }
        TextEditor(text:$samples).font(.body.monospaced()).frame(height:90)
        Button("비용·수락률·중앙값 비교") { importRows(samples, key:"samples", action:"compare") }
        if let comparison = data.comparison {
            ForEach(comparison.keys.sorted(), id:\.self) { key in Text("\(key)개 · \(comparison[key] ?? "")") }
        } else { Text("호환성 검증 대기 · 직접 실행만 허용").foregroundStyle(.secondary) }
    }

    private func importRows(_ text:String, key:String, action:String) {
        guard let rows = try? JSONSerialization.jsonObject(with:Data(text.utf8)) as? [[String:Any]] else { error = "JSON 배열을 확인하세요."; return }
        send(action, [key:rows])
    }

    private func confirm(_ message:String, _ work:@escaping () -> Void) { confirmation = message; pending = work }

    private func act(_ name:String, _ run:Run, _ task:Job? = nil) {
        var request:[String:Any] = ["runID":run.runID, "revision":run.revision, "baseSHA":run.baseSHA]
        if let task { request["taskID"] = task.taskID; request["generation"] = task.generation }
        send(name, request)
    }

    @MainActor private func send(_ action:String, _ body:[String:Any] = [:], emergency:Bool = false) {
        guard !loading || emergency, action == "status" || board?.readOnly != true else { return }
        var request = body
        request["actor"] = "user"; request["remote"] = target
        guard let data = try? JSONSerialization.data(withJSONObject:request) else { error = "입력 형식 확인 필요"; return }
        let input = String(decoding:data, as:UTF8.self)
        requestNumber += 1
        let number = requestNumber
        loading = true
        error = ""
        Task {
            defer { if number == requestNumber { loading = false } }
            do {
                let reply = try await Task.detached(priority:.utility) { try queryData("team-run", [action], input:input) }.value
                guard number == requestNumber else { return }
                if let fault = try? JSONDecoder().decode([String:String].self, from:reply), let message = fault["error"] {
                    if ["hermes","handover","wake","approve","retry"].contains(action) {
                        // A failed live check can revoke the previous assignment.
                        loading = false
                        send("status")
                    }
                    error = message
                    return
                }
                if action == "observe" {
                    struct Observation: Decodable { let total, active: Int }
                    let status = try JSONDecoder().decode(Observation.self, from:reply)
                    observed = "원격 기본 프로필 · 전체 \(status.total)건 · 활성 \(status.active)건 · \(Date().formatted()) · 현재 실행기에는 인계하지 않음"
                    return
                }
                board = try JSONDecoder().decode(TeamRunSnapshot.self, from:reply)
                if action == "register" { page = 0 }
            } catch { if number == requestNumber { self.error = "실행기 응답 오류 · \(error.localizedDescription)" } }
        }
    }
}
