import SwiftUI
import AppKit

struct InternetAccounts: Decodable {
    struct Service: Decodable, Identifiable {
        let id,label,unit,note:String
        let active:Bool?
        let count:Int?
        var icon:String {
            ["mail":"envelope","contacts":"person.2","calendar":"calendar","reminders":"checklist","notes":"note.text","drive":"icloud"][id] ?? "square.grid.2x2"
        }
        var amount:String {
            if let count {return count.formatted()+(unit.isEmpty ? "건":unit)}
            return active == false ? "—":"미확인"
        }
    }
    struct Account: Decodable, Identifiable {
        let id,label,provider:String
        let services:[Service]
        var summary:String {
            let active=services.lazy.filter{$0.active==true}.count
            let unknown=services.lazy.filter{$0.active==nil}.count
            if services.isEmpty {return "서비스 미확인"}
            return "활성 \(active) / \(services.count)"+(unknown>0 ? " · 미확인 \(unknown)":"")
        }
    }
    let accounts:[Account]
    let notice:String
    let issue:String?
    var requiresFullDiskAccess:Bool? = nil
}

@MainActor final class OfficeModel: ObservableObject {
    @Published var data:InternetAccounts?
    @Published var busy=false
    @Published var error=""
    @Published private(set) var requiresFullDiskAccess=false
    @Published private(set) var stale=false
    @Published private(set) var settingsError=""
    @Published var activeOnly=false
    @Published var search=""
    @Published var updated:Date?
    func load() {
        guard !busy else {return}
        busy=true; settingsError=""
        Task {
            defer {busy=false}
            do {
                let result=try await Task.detached {
                    try JSONDecoder().decode(InternetAccounts.self,from:queryData("office",["accounts"]))
                }.value
                requiresFullDiskAccess=result.requiresFullDiskAccess == true
                error=result.issue ?? ""
                if result.accounts.isEmpty && !error.isEmpty {
                    failedRefresh()
                } else {
                    data=result
                    updated=Date()
                    stale=false
                }
            } catch {
                requiresFullDiskAccess=false
                self.error="계정 정보를 불러오지 못했습니다. 다시 조회하고, 문제가 계속되면 인터넷 계정 설정에서 연결 상태를 확인하세요."
                failedRefresh()
            }
        }
    }
    private func failedRefresh() {
        stale=data?.accounts.isEmpty == false
        if !stale {data=nil; updated=nil}
    }
    func settings(fullDiskAccess:Bool=false) {
        let pane=fullDiskAccess ? "com.apple.preference.security?Privacy_AllFiles":"com.apple.Internet-Accounts-Settings.extension"
        settingsError=""
        if !NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:"+pane)!) {
            settingsError=fullDiskAccess
                ? "시스템 설정 → 개인정보 보호 및 보안 → 전체 디스크 접근 권한을 여세요."
                : "시스템 설정 → 인터넷 계정을 여세요."
        }
    }
}

struct OfficePanel: View {
    @ObservedObject var office:OfficeModel
    var body:some View {
        Section {
            ViewThatFits(in:.horizontal) {
                HStack {summary; Spacer(); settingsButton}
                VStack(alignment:.leading,spacing:6) {summary; settingsButton}
            }
            .onAppear {
                if office.data == nil && office.error.isEmpty {office.load()}
            }
            if office.busy {
                if office.data == nil { WBLoading("계정 조회 중…") }
                else { ProgressView("계정 갱신 중…").controlSize(.small) }
            }
            if !office.error.isEmpty {
                WBRecovery(title:recoveryTitle,detail:office.error) { office.load() }.disabled(office.busy)
                if office.requiresFullDiskAccess {
                    Button("전체 디스크 접근 권한 설정…",systemImage:"lock.shield"){office.settings(fullDiskAccess:true)}
                }
            }
            if !office.settingsError.isEmpty {WBNotice(office.settingsError)}
            if let data=office.data {
                if !data.notice.isEmpty { WBNotice(data.notice) }
                if !data.accounts.isEmpty {
                    ViewThatFits(in:.horizontal) {
                        HStack {searchField.frame(minWidth:180); activeFilter}
                        VStack(alignment:.leading,spacing:6) {searchField; activeFilter}
                    }
                } else if !office.busy {
                    HStack(spacing:12) {
                        WBIcon("person.crop.circle.badge.plus",size:38)
                        VStack(alignment:.leading,spacing:4) {
                            Text("표시할 계정이 없습니다").font(.headline)
                            Text("인터넷 계정 설정에서 계정을 추가한 뒤 다시 조회하세요.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                        Spacer()
                        Button("다시 조회",systemImage:"arrow.clockwise"){office.load()}.fixedSize()
                    }.padding(.vertical,6)
                }
            }
        } footer: {
            if office.data?.accounts.isEmpty == false {
                Text("계정별로 구분할 수 없거나 읽기 권한이 없으면 미확인으로 표시합니다.")
            }
        }
        if let data=office.data,!data.accounts.isEmpty {
            let matches=filteredAccounts(data.accounts)
            if matches.isEmpty {
                ContentUnavailableView {
                    Label("일치하는 계정이 없습니다",systemImage:"magnifyingglass")
                } description: {
                    Text(office.activeOnly ? "활성 서비스만 표시 중입니다. 필터를 지우면 꺼짐과 미확인 서비스도 볼 수 있습니다.":"다른 계정 이름이나 서비스로 검색하세요.")
                } actions: {
                    Button("필터 지우기") {office.search=""; office.activeOnly=false}
                }
            }
            ForEach(matches,id:\.account.id) { match in
                let account=match.account
                Section {
                    LabeledContent {
                        Text(account.summary).font(.callout).monospacedDigit()
                    } label: {
                        Text(verbatim:account.label).font(.headline).textSelection(.enabled)
                    }
                    ForEach(match.services) {serviceRow($0)}
                }
            }
        }
    }

    private var summary:some View {
        VStack(alignment:.leading,spacing:3) {
            if let data=office.data {
                Label("이 Mac의 계정 \(data.accounts.count)개",systemImage:"person.2").font(.headline)
                if let updated=office.updated {
                    Text("마지막 조회 \(updated.formatted(date:.omitted,time:.shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Label("이 Mac의 계정",systemImage:"person.2")
            }
        }
    }

    private var recoveryTitle:String {
        if office.stale {return "갱신 실패 · 이전 조회 결과를 표시합니다"}
        return office.data == nil ? "계정을 조회하지 못했습니다":"일부 정보만 확인했습니다"
    }

    private var settingsButton:some View {
        Button("인터넷 계정 설정…",systemImage:"gearshape"){office.settings()}
    }

    private var searchField:some View {
        TextField("계정 또는 서비스 검색",text:$office.search)
            .labelsHidden().textFieldStyle(.roundedBorder)
    }

    private var activeFilter:some View {
        Toggle("활성 서비스만",isOn:$office.activeOnly).toggleStyle(.checkbox).fixedSize()
    }

    private func filteredAccounts(_ accounts:[InternetAccounts.Account]) -> [(account:InternetAccounts.Account,services:[InternetAccounts.Service])] {
        let term=office.search.trimmingCharacters(in:.whitespacesAndNewlines)
        return accounts.compactMap { account in
            let named=term.isEmpty || (account.provider+" "+account.label).localizedCaseInsensitiveContains(term)
            if named && !office.activeOnly {return (account,account.services)}
            let services=account.services.filter { service in
                (!office.activeOnly || service.active==true) && (named || service.label.localizedCaseInsensitiveContains(term))
            }
            return services.isEmpty ? nil : (account,services)
        }
    }

    private func serviceRow(_ service:InternetAccounts.Service) -> some View {
        VStack(alignment:.leading,spacing:3) {
            ViewThatFits(in:.horizontal) {
                HStack(spacing:12) {
                    Label(service.label,systemImage:service.icon)
                    Spacer()
                    serviceStatus(service)
                }
                VStack(alignment:.leading,spacing:3) {
                    Label(service.label,systemImage:service.icon)
                    serviceStatus(service)
                }
            }
            if !service.note.isEmpty && (service.count != nil || service.active != false) {
                Text(service.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }
        .help(service.note)
        .accessibilityElement(children:.combine)
    }

    private func serviceStatus(_ service:InternetAccounts.Service) -> some View {
        HStack(spacing:12) {
            if service.count != nil || service.active == true {
                Text(service.amount).monospacedDigit().fixedSize()
            }
            Label(service.active.map{$0 ? "활성":"꺼짐"} ?? "미확인",systemImage:service.active.map{$0 ? "checkmark.circle.fill":"minus.circle"} ?? "questionmark.circle")
                .foregroundStyle(service.active == true ? Color.teal:.secondary).frame(minWidth:72,alignment:.leading)
        }
    }
}
