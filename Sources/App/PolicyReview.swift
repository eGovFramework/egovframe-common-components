import SwiftUI
import UniformTypeIdentifiers

struct InventoryComponent: Identifiable, Equatable {
    let name, version, id: String
    static func read(_ data: Data) throws -> [Self] {
        guard data.count <= 16 * 1024 * 1024,
              let object = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let rows = (object["artifacts"] ?? object["components"] ?? object["packages"]) as? [[String:Any]] else {
            throw SprintIssue("Syft·CycloneDX·SPDX JSON 형식을 확인하세요.")
        }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let name = row["name"] as? String, !name.isEmpty else { return nil }
            let version = (row["version"] ?? row["versionInfo"]) as? String ?? "판본 미확인"
            let id = (row["purl"] as? String) ?? name+"@"+version
            guard seen.insert(id).inserted else { return nil }
            return Self(name:name,version:version,id:id)
        }.sorted { $0.name < $1.name }
    }
}

struct SBOMPanel: View {
    @ViewState private var items:[InventoryComponent] = []
    @ViewState private var term=""
    @ViewState private var status=""
    var body: some View {
        Section {
            DisclosureGroup("소프트웨어 구성 명세 · SBOM") {
                Button("로컬 구성 명세 열기…") {
                    let panel=NSOpenPanel(); panel.allowedContentTypes=[.json]
                    guard panel.runModal() == .OK, let url=panel.url else { return }
                    Task {
                        do {
                            let next=try await Task.detached {
                                try InventoryComponent.read(Data(contentsOf:url,options:.mappedIfSafe))
                            }.value
                            let before=Set(items.map(\.id)), after=Set(next.map(\.id))
                            status="\(next.count)개 구성 요소 · 추가 \(after.subtracting(before).count) · 제외 \(before.subtracting(after).count)"
                            items=next
                        } catch { status=error.localizedDescription }
                    }
                }
                Text(status)
                TextField("패키지명·판본",text:$term)
                ForEach(items.filter { term.isEmpty || $0.id.localizedCaseInsensitiveContains(term) || $0.name.localizedCaseInsensitiveContains(term) }.prefix(50)) { item in
                    LabeledContent(item.name,value:item.version)
                }
                Text("상위 50건 · 명세는 이 화면에서만 사용하며 공개 출처로 전송하지 않습니다.").font(.caption)
            }
        }
    }
}

private struct PolicyDraft: Codable, Equatable {
    var device="", service="", path="", deny="", permit="", countries="", blocked="", reason="", owner=""
    var until=Date().addingTimeInterval(3600)
    var defaultDeny=true
    var ready: Bool {
        [device,service,path,owner,reason].allSatisfy { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty } &&
            (permit.isEmpty || until > Date())
    }
    func input(ip:String, country:String) -> [String:Any] {
        ["address":ip,"country":country,"deny":deny,"permit":permit,"countries":countries,"blocked":blocked,
         "until":Int(until.timeIntervalSince1970),"defaultDeny":defaultDeny]
    }
}

struct AccessPreview: View {
    @AppStorage("observedAccessPolicies") private var archive = Data()
    @ViewState private var draft=PolicyDraft()
    @ViewState private var ip=""
    @ViewState private var country=""
    @ViewState private var preview=""
    @ViewState private var checked:PolicyDraft?
    @ViewState private var error=""
    private var versions:[PolicyDraft] { (try? JSONDecoder().decode([PolicyDraft].self,from:archive)) ?? [] }
    var body: some View {
        Section("관찰 전용 · 대상") {
            Text("현재 연결된 정책 적용 게이트웨이가 없습니다. 이 화면은 규칙을 검토·내보내며 실제 방화벽을 변경하지 않습니다.").foregroundStyle(.secondary)
            TextField("기기 별칭",text:$draft.device)
            TextField("서비스",text:$draft.service)
            TextField("접속 경로",text:$draft.path)
            TextField("담당자",text:$draft.owner)
            TextField("사유",text:$draft.reason)
        }
        Section("접근 규칙 · IPv4 및 IPv6") {
            TextField("차단 IP·CIDR (쉼표 구분)",text:$draft.deny)
            TextField("한시 허용 IP·CIDR",text:$draft.permit)
            if !draft.permit.isEmpty { DatePicker("예외 만료",selection:$draft.until) }
            TextField("허용 국가 · KR, JP",text:$draft.countries)
            TextField("차단 국가 · 두 글자 코드",text:$draft.blocked)
            Toggle("일치하지 않으면 거부",isOn:$draft.defaultDeny).disabled(!draft.countries.isEmpty)
        }
        Section("예상 결과") {
            TextField("테스트 IP",text:$ip)
            TextField("확인된 국가 코드 · 모르면 비워 두세요",text:$country)
            Button("규칙 비교") { evaluate() }.disabled(ip.isEmpty)
            Text(preview).font(.headline)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Button("검토본 보관") {
                    do { archive=try JSONEncoder().encode(Array(([draft]+versions.filter{$0 != draft}).prefix(50))) }
                    catch { self.error=error.localizedDescription }
                }
                Button("정책 JSON 내보내기…") {
                    let save=NSSavePanel(); save.allowedContentTypes=[.json]; save.nameFieldStringValue="access-review.json"
                    if save.runModal() == .OK, let url=save.url {
                        do { try JSONEncoder().encode(draft).write(to:url,options:.atomic) }
                        catch { self.error=error.localizedDescription }
                    }
                }
            }.disabled(checked != draft || !draft.ready)
        }.onChange(of:draft) { _,_ in invalidate() }.onChange(of:ip) { _,_ in invalidate() }.onChange(of:country) { _,_ in invalidate() }
        PolicyTrial(input:draft.input(ip:ip,country:country).merging([
            "device":draft.device,"service":draft.service,"path":draft.path,"reason":draft.reason,"owner":draft.owner
        ]) { old,_ in old }, ready:checked == draft && draft.ready)
        if !versions.isEmpty {
            Section("이전 검토본 · 최근 50개") {
                ForEach(versions.indices,id:\.self) { i in
                    let v=versions[i]
                    Button("\(v.device) · \(v.service) · \(v.reason)") { draft=v }
                }
            }
        }
    }
    private func invalidate() { checked=nil; preview=""; error="" }
    private func evaluate() {
        let copy=draft, address=ip, code=country
        let prior=versions.first { $0.device==copy.device && $0.service==copy.service && $0.path==copy.path }
        invalidate()
        Task {
            do {
                let next=try await OperationsEvent.request("policy",copy.input(ip:address,country:code)).message
                var output=next
                if let prior { output="기존: " + (try await OperationsEvent.request("policy",prior.input(ip:address,country:code)).message) + " → " + next }
                guard copy==draft && address==ip && code==country else { return }
                preview=output; checked=copy
            } catch { self.error=error.localizedDescription }
        }
    }
}
