import SwiftUI
import AppKit

struct ServiceCenter: View {
    let profile, category: String
    var navigate: ((Int,String) -> Void)? = nil

    var body: some View {
        ServiceSection(profile:profile,category:category,navigate:navigate).id(profile+"/"+category)
    }
}

private struct ServiceSection: View {
    struct Item: Decodable {
        struct Action: Decodable, Identifiable { let id, label: String }
        let title, detail: String
        let buttons: [Action]?
    }
    struct Report: Decodable { let rows: [Item] }
    struct Plan: Decodable { let token, message: String }
    struct ResultMessage: Decodable { let message: String }
    struct Approval: Identifiable {
        let id, label, message: String
        let args: [String]
    }
    enum Settings: String, Identifiable {
        case monitor, notify, logs, cert
        var id: String { rawValue }
    }

    let profile, category: String
    let navigate: ((Int,String) -> Void)?
    @ViewState private var items: [Item] = []
    @ViewState private var home: [Item] = []
    @ViewState private var approval: Approval?
    @ViewState private var settings: Settings?
    @ViewState private var busy = false
    @ViewState private var notice = ""
    @ViewState private var issue = ""
    @ViewState private var checked: Date?
    @ViewState private var needsReload = false
    @ViewState private var waiting = false
    private var check: EnergyBudget.Work { .service(profile: profile, category: category) }

    private var backup: Bool { category == "backup" }
    private var title: String {
        switch category {
        case "database": return "데이터베이스 · 설정과 재시작"
        case "containers": return "컨테이너 엔진 · 버전과 로그"
        case "backup": return "백업 및 복구 · 운영 진단"
        default: return "웹 서버와 WAS"
        }
    }

    private func request<T:Decodable & Sendable>(_ type:T.Type, _ extra:[String]) async throws -> T {
        let args = [profile,category]+extra
        return try await Task.detached {
            try JSONDecoder().decode(type,from:queryData("service-center",args))
        }.value
    }

    private func refresh() {
        EnergyBudget.shared.cancel(check)
        waiting = false
        approval = nil
        if busy { needsReload = true }
        else { run() }
    }

    private func run(_ args: [String] = [], action: Item.Action? = nil, automatic: Bool = false) {
        guard !busy else { return }
        if !automatic { EnergyBudget.shared.cancel(check) }
        waiting = false
        busy = true; issue = ""; notice = ""
        if backup { home = [] }
        Task {
            defer {
                if automatic { EnergyBudget.shared.finish(check) }
                busy = false
                if needsReload {
                    needsReload = false
                    let outcome = (notice,issue)
                    run()
                    if !args.isEmpty { (notice,issue) = outcome }
                }
            }
            do {
                if let action {
                    let plan = try await request(Plan.self,["plan",action.id])
                    guard !needsReload else { return }
                    approval = Approval(id:action.id,label:action.label,message:plan.message,args:["apply",action.id,plan.token])
                    return
                }
                if args == ["home"] {
                    let result = try await request(Report.self,args)
                    if !needsReload { home = result.rows }
                    return
                }
                if !args.isEmpty {
                    do {
                        notice = try await request(ResultMessage.self,args).message
                    } catch {
                        issue = error.localizedDescription
                    }
                }
                needsReload = false
                items = []; checked = nil
                let result = try await request(Report.self,[])
                guard !needsReload else { return }
                items = result.rows
                checked = Date()
            } catch { issue = error.localizedDescription }
        }
    }

    @ViewBuilder private func rows(_ values: [Item]) -> some View {
        ForEach(values.indices,id:\.self) { index in
            let row = values[index]
            VStack(alignment:.leading,spacing:5) {
                Text(row.title).font(.headline)
                Text(row.detail).foregroundStyle(row.detail.contains("로그 확인 필요") ? Color.orange : Color.secondary).textSelection(.enabled)
                if let buttons = row.buttons, !buttons.isEmpty {
                    ViewThatFits(in:.horizontal) {
                        HStack { actions(buttons) }.fixedSize()
                        Menu("서비스 관리") { actions(buttons) }
                            .fixedSize().accessibilityLabel("\(row.title) 관리")
                    }.controlSize(.small)
                }
            }
        }
    }

    private func actions(_ buttons: [Item.Action]) -> some View {
        ForEach(buttons) { action in
            Button(action.label+"…") { run(action:action) }
        }
    }

    private var tools: some View {
        Menu("백업 및 복원") {
            Button("Time Machine 설정") { openSettings("com.apple.TimeMachine-Settings.extension") }
            if let navigate {
                Button("설정 백업·복원") { navigate(10,profile) }
                Button(pages[28]) { navigate(28,profile) }
            }
        }.fixedSize()
    }

    private func openApp(_ name: String) {
        let app = URL(fileURLWithPath:"/System/Applications/Utilities/"+name+".app")
        if !NSWorkspace.shared.open(app) { issue = "시스템 앱을 열 수 없습니다." }
    }
    private func openSettings(_ pane: String) {
        if let url = URL(string:"x-apple.systempreferences:"+pane), !NSWorkspace.shared.open(url) {
            issue = "시스템 설정을 열 수 없습니다."
        }
    }

    var body: some View {
        Section {
            HStack {
                Text("이 Mac").bold()
                if let checked { Text(checked,style:.time).foregroundStyle(.secondary) }
                Spacer()
                if busy && checked != nil { ProgressView().controlSize(.small).accessibilityLabel("서비스 처리 중") }
                if backup {
                    tools
                    Menu("운영 도구") {
                        Button("모니터링 구성…") { settings = .monitor }
                        Button("알림 채널 구성…") { settings = .notify }
                        Button("로그 통합 구성…") { settings = .logs }
                        Button("인증서 관리 구성…") { settings = .cert }
                        Divider()
                        Button("활성 상태 보기") { openApp("Activity Monitor") }
                    }.fixedSize()
                } else if category == "containers" {
                    Button("로그인 항목 설정") { openSettings("com.apple.LoginItems-Settings.extension") }
                }
                Button("콘솔 로그") { openApp("Console") }
            }.controlSize(.small)
            if !busy && checked == nil && issue.isEmpty {
                VStack(alignment: .leading) {
                    if waiting { Text("작업 예산에 따라 자동 점검 대기 중") }
                    Button("서비스 상태 지금 확인") { refresh() }
                }
            }
            if busy && checked == nil {
                WBLoading("\(title) 상태 확인 중…")
            } else if !busy && issue.isEmpty && checked != nil && items.isEmpty {
                WBNotice("조회된 항목이 없습니다. 선택한 환경과 설치 상태를 확인하세요.",symbol:"tray")
            }
            if !issue.isEmpty {
                WBRecovery(title:"서비스 확인 필요",detail:issue){refresh()}
            }
            if !notice.isEmpty { WBNotice(notice) }
            rows(items)
        } header: { WBSectionTitle(title,symbol:backup ? "externaldrive":"server.rack") } footer: {
            if backup {
                Text("예약은 local.*, MARU·백업 관련 launchd 작업 기준입니다. 종료 코드 0은 백업 무결성이나 서비스 정상 동작을 보증하지 않습니다.")
            } else if category != "containers" {
                Text("이 Mac의 Homebrew 기준입니다. 기본 포트 사용 여부는 해당 서비스의 실행 증거가 아닙니다. MARU 소유와 실행 기록을 확인한 서비스만 제어합니다.")
            }
        }
        .disabled(busy)
        .task {
            guard checked == nil, !busy else { return }
            waiting = true
            guard await EnergyBudget.shared.admit(check) else {
                if !Task.isCancelled { waiting = false }
                return
            }
            guard !Task.isCancelled, checked == nil, !busy else {
                EnergyBudget.shared.finish(check)
                return
            }
            run(automatic: true)
        }
        .onWorkbenchRefresh { refresh() }
        .onDisappear { needsReload = false }
        .alert(item:$approval) { plan in
            Alert(title:Text(plan.label+" 확인"),message:Text(plan.message),primaryButton:.default(Text(plan.label)) { run(plan.args) },secondaryButton:.cancel(Text("취소")))
        }
        .sheet(item:$settings) { item in
            OperationsSheet(category:item.rawValue) { refresh() }
        }
        if backup {
            Section("원격 서비스 · 읽기 전용") {
                HStack {
                    Text("전용 SSH 설정으로 예약 작업과 최근 Time Machine 완료 시각만 조회합니다.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("원격 서비스 조회…") {
                        approval = Approval(id:"home",label:"조회",message:"원격 서비스 · agents\n기존 호스트 지문과 전용 SSH 키로 연결합니다. 작업 실행·설정 변경 없이 launchd 상태와 백업 시각을 조회합니다.",args:["home"])
                    }.fixedSize()
                }
                rows(home)
            }.disabled(busy)
        }
    }
}
