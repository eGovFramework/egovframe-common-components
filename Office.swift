import SwiftUI

struct OfficeStatus: Decodable {
    struct Service: Decodable, Identifiable {
        let id, label, domain: String
        let installed, native: Bool
    }
    struct Check: Decodable, Identifiable {
        let id, label, status, date: String
    }
    struct Group: Decodable, Identifiable {
        let id, role, name: String
        let links: [Service]
        let checks: [Check]
        let passed: Int
    }
    let selected, profile, samples: String
    let enabled, valid: Bool
    let days: Int
    let groups: [Group]
}

@MainActor final class OfficeModel: ObservableObject {
    @Published var data: OfficeStatus?
    @Published var busy = false
    @Published var error = ""
    func load(_ args: [String] = ["status"]) {
        guard !busy else { return }
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                let json = try await Task.detached { try query("office",args) }.value
                let status = try JSONDecoder().decode(OfficeStatus.self,from:Data(json.utf8))
                data = status
                if !status.samples.isEmpty {
                    NSWorkspace.shared.open(URL(fileURLWithPath: status.samples))
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct OfficePanel: View {
    @ObservedObject var office: OfficeModel
    var body: some View {
        Section("업무 연속성") {
            if office.busy { ProgressView().controlSize(.small) }
            if !office.error.isEmpty {
                Label(office.error, systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let data = office.data {
                LabeledContent("현재 프로필",value:data.profile)
                Picker("업무 역할",selection:Binding(get:{data.selected},set:{office.load(["select",$0])})) {
                    ForEach(data.groups) { g in
                        Text(g.name + " · " + g.role).tag(g.id)
                    }
                }.pickerStyle(.segmented)
                if !data.valid {
                    Label("dotfiles 연동 설정을 확인하세요. 외부 서비스 열기가 꺼져 있습니다.",systemImage:"exclamationmark.triangle")
                } else if !data.enabled {
                    Label("현재 프로필에서는 서비스 열기가 제한됩니다. 로컬 점검과 연습은 가능합니다.",systemImage:"lock")
                        .foregroundStyle(.secondary)
                }
            }
        }.disabled(office.busy)
        if let data = office.data, let group = data.groups.first(where: { $0.id == data.selected }) {
            Section(group.role + " · " + group.name) {
                ForEach(group.links) { item in
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text(item.label).font(.headline)
                            Text(item.domain).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.installed {
                            Button("앱 열기") { office.load(["open",item.id,"app"]) }
                        } else if item.native {
                            Text("앱 미발견").font(.callout).foregroundStyle(.secondary)
                        }
                        Button("웹 열기",systemImage:"arrow.up.right") { office.load(["open",item.id,"web"]) }
                    }.disabled(!data.enabled || office.busy)
                }
                Text("역할을 선택하면 표시할 도구만 바뀝니다. 메일 전달, 동기화, 계정 전환은 실행하지 않습니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("직접 점검 · \(group.passed)/\(group.checks.count) 확인") {
                ProgressView(value:Double(group.passed),total:Double(group.checks.count))
                    .tint(.teal)
                ForEach(group.checks) { check in
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text(check.label).fixedSize(horizontal:false,vertical:true)
                            if !check.date.isEmpty { Text(check.date).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Menu {
                            Button("확인 완료") { office.load(["check",group.id,check.id,"pass"]) }
                            Button("조치 필요") { office.load(["check",group.id,check.id,"fail"]) }
                            Button("미점검으로 되돌리기") { office.load(["check",group.id,check.id,"reset"]) }
                        } label: { Text(check.status) }.frame(width:115).disabled(office.busy)
                    }
                }
                Text("실제로 확인한 결과만 기록하세요. 확인 후 \(data.days)일이 지나면 재점검으로 표시합니다.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            Section("복구 연습") {
                Button("가상 연락처·일정·문서 만들기",systemImage:"folder.badge.plus") {
                    office.load(["samples"])
                }.disabled(office.busy)
                Text("Finder에서 생성된 파일을 확인하고 허용된 테스트 계정에서만 복원해 보세요. 실제 자료를 읽거나 업로드하지 않습니다.")
                    .foregroundStyle(.secondary).font(.callout)
            }
        }
    }
}
