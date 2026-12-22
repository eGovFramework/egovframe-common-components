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
            let active=services.filter{$0.active==true}.count
            let unknown=services.filter{$0.active==nil}.count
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
                    let value=try query("office",["accounts"])
                    return try JSONDecoder().decode(InternetAccounts.self,from:Data(value.utf8))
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
            HStack(spacing:12) {
                Image(systemName:"person.crop.circle.badge.checkmark").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment:.leading,spacing:4) {
                    Text("인터넷 계정").font(.headline)
                    if let data=office.data,let updated=office.updated {
                        Text("이 Mac · \(data.accounts.count)개 계정 · \(updated.formatted(date:.omitted,time:.shortened)) 조회").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if office.busy {ProgressView().controlSize(.small)}
                Button("인터넷 계정 설정…",systemImage:"gearshape"){office.settings()}
            }
            if !office.error.isEmpty {Label(office.error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)}
            if let data=office.data {
                if !data.notice.isEmpty {Label(data.notice,systemImage:"info.circle").foregroundStyle(.secondary)}
                if data.accounts.isEmpty && data.notice.isEmpty {Text("등록된 인터넷 계정이 없습니다.")}
                if !data.accounts.isEmpty {
                    HStack {
                        TextField("계정 또는 서비스 검색",text:$office.search).textFieldStyle(.roundedBorder)
                        Toggle("활성만",isOn:$office.activeOnly).toggleStyle(.checkbox)
                        Button("새로고침",systemImage:"arrow.clockwise"){office.load()}.disabled(office.busy)
                    }
                }
            }
            Text("계정별로 구분할 수 없거나 읽기 권한이 없으면 미확인으로 표시합니다.").font(.callout).foregroundStyle(.secondary)
        }
        if let data=office.data {
            let term=office.search.trimmingCharacters(in:.whitespacesAndNewlines)
            let matches=data.accounts.filter { account in
                let named=term.isEmpty || (account.provider+" "+account.label).localizedCaseInsensitiveContains(term)
                return (named && !office.activeOnly) || account.services.contains { service in
                    (!office.activeOnly || service.active==true) && (named || service.label.localizedCaseInsensitiveContains(term))
                }
            }
            if !data.accounts.isEmpty && matches.isEmpty {Text("필터에 맞는 계정이 없습니다.").foregroundStyle(.secondary)}
            ForEach(matches) { account in
                Section {
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text(account.provider).font(.headline)
                            if account.label != account.provider {Text(verbatim:account.label).foregroundStyle(.secondary)}
                        }
                        Spacer()
                        Text(account.summary).font(.callout).monospacedDigit()
                    }
                    ForEach(account.services.filter { !office.activeOnly || $0.active==true }) { service in
                        HStack(spacing:12) {
                            Label(service.label,systemImage:service.icon)
                            Spacer()
                            if !service.note.isEmpty && (service.count != nil || service.active == nil) {
                                Text(service.note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing).fixedSize(horizontal:false,vertical:true)
                            }
                            Text(service.amount).monospacedDigit().frame(minWidth:68,alignment:.trailing).help(service.note)
                            Label(service.active.map{$0 ? "활성":"꺼짐"} ?? "미확인",systemImage:service.active.map{$0 ? "checkmark.circle.fill":"minus.circle"} ?? "questionmark.circle")
                                .foregroundStyle(service.active == true ? Color.teal:.secondary).frame(width:72,alignment:.leading)
                        }
                    }
                }
            }
        }
    }
}
