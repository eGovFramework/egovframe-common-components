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
}

@MainActor final class OfficeModel: ObservableObject {
    @Published var data:InternetAccounts?
    @Published var busy=false
    @Published var error=""
    @Published var activeOnly=false
    @Published var search=""
    @Published var updated:Date?
    func load() {
        guard !busy else {return}
        busy=true; error=""
        Task {
            defer {busy=false}
            do {
                data=try await Task.detached {
                    try JSONDecoder().decode(InternetAccounts.self,from:queryData("office",["accounts"]))
                }.value
                updated=Date()
            } catch {
                data=nil; updated=nil
                self.error="이 Mac의 인터넷 계정 정보를 읽을 수 없습니다. 시스템 설정에서 계정과 접근 권한을 확인하세요."
            }
        }
    }
    func settings() {
        let url=URL(string:"x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")!
        if !NSWorkspace.shared.open(url) {error="시스템 설정 → 인터넷 계정에서 확인하세요."}
    }
}

struct OfficePanel: View {
    @ObservedObject var office:OfficeModel
    var body:some View {
        Section {
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    if let data=office.data,let updated=office.updated {
                        Label("이 Mac의 계정 \(data.accounts.count)개",systemImage:"person.2").font(.headline)
                        Text("마지막 조회 \(updated.formatted(date:.omitted,time:.shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Label("이 Mac의 계정",systemImage:"person.2")
                    }
                }
                Spacer()
                if office.busy {ProgressView().controlSize(.small).accessibilityLabel("계정 조회 중")}
                Button("인터넷 계정 설정…",systemImage:"gearshape"){office.settings()}
            }
            if !office.error.isEmpty {
                WBRecovery(title:"계정 확인 필요",detail:office.error) { office.load() }.disabled(office.busy)
            }
            if let data=office.data {
                if !data.notice.isEmpty { WBNotice(data.notice) }
                if !data.accounts.isEmpty {
                    HStack {
                        TextField("계정 또는 서비스 검색",text:$office.search)
                            .labelsHidden().textFieldStyle(.roundedBorder)
                        Toggle("활성 서비스만",isOn:$office.activeOnly).toggleStyle(.checkbox).fixedSize()
                    }
                } else if !office.busy {
                    HStack(spacing:12) {
                        WBIcon("person.crop.circle.badge.plus",size:38)
                        VStack(alignment:.leading,spacing:4) {
                            Text("표시할 계정이 없습니다").font(.headline)
                            Text("인터넷 계정 설정에서 계정을 추가하거나 접근을 허용한 뒤 다시 조회하세요.")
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
                    Text("검색어나 활성 서비스 필터를 변경하세요.")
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
                        VStack(alignment:.leading,spacing:3) {
                            Text(account.provider).font(.headline)
                            if account.label != account.provider {Text(verbatim:account.label).foregroundStyle(.secondary).textSelection(.enabled)}
                        }
                    }
                    ForEach(match.services) {serviceRow($0)}
                }
            }
        }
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
        HStack(spacing:12) {
            VStack(alignment:.leading,spacing:3) {
                Label(service.label,systemImage:service.icon)
                if !service.note.isEmpty && (service.count != nil || service.active == nil) {
                    Text(service.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            }
            Spacer()
            if service.count != nil || service.active == true {
                Text(service.amount).monospacedDigit().fixedSize()
            }
            Label(service.active.map{$0 ? "활성":"꺼짐"} ?? "미확인",systemImage:service.active.map{$0 ? "checkmark.circle.fill":"minus.circle"} ?? "questionmark.circle")
                .foregroundStyle(service.active == true ? Color.teal:.secondary).frame(minWidth:72,alignment:.leading)
        }
        .help(service.note)
        .accessibilityElement(children:.combine)
    }
}
