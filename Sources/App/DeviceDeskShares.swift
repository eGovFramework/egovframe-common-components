import SwiftUI
import AppKit

private struct SharingFeature: Identifiable {
    let id, title, guidance: String
    let protected: Bool
    init(_ id: String, _ title: String, _ guidance: String, protected: Bool = false) {
        self.id = id; self.title = title; self.guidance = guidance; self.protected = protected
    }
    static let all = [
        Self("smb", "파일 공유 · SMB", "공유 서비스와 계정별 SMB 인증, Time Machine 백업 대상·한도는 공유 폴더의 고급 옵션에서 확인하세요."),
        Self("screen", "화면 공유", "허용 사용자·제어 권한을 확인하세요. 원격 관리 해제 시 기존 화면 연결이 끊어질 수 있습니다.", protected: true),
        Self("remote", "원격 관리", "화면 공유와 동시 사용 불가 · 관찰·제어·파일 전송 등 사용자별 권한을 검토하세요.", protected: true),
        Self("ssh", "원격 로그인 · SSH/SFTP", "허용 사용자와 로그인 권한을 점검하세요. 현재 접속을 잃지 않도록 복구 경로를 먼저 확보하세요.", protected: true),
        Self("events", "원격 Apple 이벤트", "승인된 자동화 사용자만 지정하세요. SSH 또는 전체 디스크 접근과 별도입니다.", protected: true),
        Self("internet", "인터넷 공유", "원본 연결과 대상 인터페이스를 구분하세요. 라우팅 변경·접속 단절 위험이 있습니다. Wi-Fi 암호와 보안 설정은 시스템에서 승인하세요.", protected: true),
        Self("printer", "프린터 공유", "프린터 및 스캐너에서 장치와 인쇄 허용 사용자를 선택하세요."),
        Self("media", "미디어 공유", "Apple 계정과 선택한 보관함·홈 공유·게스트 공개 범위를 확인하세요."),
        Self("bluetooth", "Bluetooth 공유", "Bluetooth 사용 가능 여부와 파일 수신 승인 방식·저장 위치를 확인하세요."),
        Self("cache", "콘텐츠 캐싱", "동작 상태·저장 볼륨·용량 한도·네트워크 범위를 확인하세요. 캐시 삭제는 설정 변경과 별도입니다.")
    ]
}

struct DeskShares: View {
    @ObservedObject var model: DeviceDeskModel
    let mac: DeskMac
    @Binding var recovery: Bool
    @Binding var expand: Bool
    @ViewState private var selected = ""
    @ViewState private var path = ""
    @ViewState private var info: DeskFolderAccess?
    @ViewState private var name = ""
    @ViewState private var shared = true
    @ViewState private var sealed = true
    @ViewState private var readOnly = true
    @ViewState private var guest = false
    @ViewState private var group = false
    @ViewState private var account = ""
    @ViewState private var accountWrite = false
    @ViewState private var allow = ""
    @ViewState private var deny = ""
    @ViewState private var operation = ""
    @ViewState private var proposal: [String: Any] = [:]
    @ViewState private var preview = ""
    @ViewState private var confirming = false
    @ViewState private var feature = "smb"
    @ViewState private var returningFromSettings = false
    private var folder: DeskFolder? { mac.folders[selected] }
    private var allowed: Bool { mac.services["smb"] != "조직 정책으로 관리" }
    private var source: String { folder?.path ?? path }
    private var access: DeskFolderAccess? { folder == nil ? info : folder?.acl }
    private var blocked: Bool { !recovery || access == nil || !allowed }
    private var changed: Bool {
        guard let folder else { return true }
        return folder.name != name || folder.shared != shared || folder.guest != guest ||
            folder.readOnly != readOnly || folder.sealed != sealed
    }
    private var needsApproval: Bool {
        let exposing = shared && folder?.shared != true
        let existingRights = access.map { $0.mode & 0o077 != 0 || $0.rules.contains { $0.contains(" allow ") } } ?? false
        return (exposing && existingRights) || (guest && (exposing || folder?.guest != true)) ||
            (!readOnly && (exposing || folder?.readOnly != false)) || (!sealed && (exposing || folder?.sealed != false))
    }
    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("SMB 공유 이름", text: $name)
            if folder != nil { Toggle("SMB 공유 활성화 · 꺼도 설정과 파일은 유지", isOn: $shared) }
            Toggle("읽기 전용", isOn: $readOnly)
            Toggle("게스트 접근 허용", isOn: $guest)
            Toggle("SMB 암호화 필수", isOn: $sealed)
            if needsApproval && !expand {
                Text("접근 범위 확대 또는 암호화 해제는 위에서 별도 승인하세요.").foregroundStyle(.orange)
            }
            Text("새 공유는 본인 전용 폴더와 SMB 암호화가 기본입니다. 공유를 해제해도 파일과 파일시스템 권한은 유지합니다.").font(.caption)
            HStack {
                Button(folder == nil ? "추가 검토…" : "공유 변경 검토…") { review(folder == nil ? "add" : "edit") }
                    .disabled(blocked || name.isEmpty || !changed || (needsApproval && !expand))
                if folder != nil {
                    Button("공유 해제…", role: .destructive) { review("remove") }.disabled(blocked)
                }
            }
        }
    }
    var body: some View {
        DeskSection(title: "공유 서비스 · 시스템 설정에서 승인") {
            Text("서비스 등록은 현재 사용 또는 외부 접속 성공을 의미하지 않습니다. 돌아오면 상태를 다시 읽습니다.").font(.caption)
            ForEach(SharingFeature.all) { item in
                if mac.services[item.id] != "미지원" {
                    HStack {
                        Button { feature = item.id; model.serviceDetail = "" } label: {
                            Label(item.title, systemImage: feature == item.id ? "checkmark.circle.fill" : "circle")
                        }.buttonStyle(.plain)
                        Spacer()
                        Text(mac.services[item.id] ?? "확인 제한").foregroundStyle(.secondary)
                    }
                }
            }
            if let item = SharingFeature.all.first(where: { $0.id == feature }) {
                Divider()
                Text(item.guidance).font(.callout)
                if item.protected && !recovery { Text("현장 복구 확인 후 설정을 열 수 있습니다.").foregroundStyle(.orange) }
                HStack {
                    Button("세부 상태 확인") { model.perform(["action": "service", "key": item.id]) }
                    Button("\(item.title) 설정 열기…") {
                        let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")!
                        if NSWorkspace.shared.open(url) {
                            returningFromSettings = true
                            model.serviceDetail = ""
                            recovery = false; expand = false
                        } else { model.notice = "시스템 설정 → 일반 → 공유에서 확인하세요." }
                    }.disabled((item.protected && !recovery) || mac.services[item.id] == "조직 정책으로 관리")
                }
                if !model.serviceDetail.isEmpty { Text(model.serviceDetail).font(.caption).textSelection(.enabled) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard returningFromSettings else { return }
            returningFromSettings = false
            model.inspectAfterRefresh(feature)
        }
        DeskSection(title: allowed ? "SMB 폴더 · 앱에서 변경 가능" : "SMB 폴더 · 조직 정책으로 관리") {
            Picker("공유", selection: $selected) {
                Text("새 폴더 추가").tag("")
                ForEach(mac.folders.keys.sorted(), id: \.self) { id in
                    Text(mac.folders[id]?.name == id ? id : "\(mac.folders[id]?.name ?? id) · 등록명 \(id)").tag(id)
                }
            }
            .onChange(of: selected) { _, _ in reset() }
            .onChange(of: mac.folders) { _, _ in
                if folder == nil { selected = "" }
                reset()
            }
            if let folder {
                Text(folder.summary).bold()
                if folder.shared {
                    let component = folder.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? folder.name
                    Text("smb://\(mac.names["LocalHostName"] ?? "").local/\(component)").textSelection(.enabled)
                }
                Text("공유 이름 변경은 SMB 주소에만 적용됩니다. 폴더 경로와 등록명은 유지합니다.").font(.caption)
            } else {
                Button("폴더 선택…") { choose() }
            }
            if !source.isEmpty {
                Text(source).textSelection(.enabled)
                if let access {
                    Text(access.summary).font(.caption.monospaced()).textSelection(.enabled)
                    if access.mode & 0o077 != 0 || !access.rules.isEmpty {
                        Text("기존 권한에 따라 다른 사용자도 접근할 수 있습니다. 지정 계정 정책과 일치하는지 확인하세요.").foregroundStyle(.orange)
                    }
                } else { Text("외장 볼륨·Vault 연결 또는 ACL 확인 불가 · 변경 차단").foregroundStyle(.orange) }
            }
            controls.disabled(!allowed)
            if folder != nil { permissions }
        }
        .confirmationDialog(operation, isPresented: $confirming) {
            Button("관리자 승인 후 적용") {
                model.perform(proposal) { _ in
                    recovery = false; expand = false; reset()
                }
            }
        } message: { Text(preview) }
    }
    private var permissions: some View {
        Group {
            Divider()
            Text("폴더 ACL · 기존 하위 파일은 재귀 변경하지 않음").bold()
            HStack {
                Picker("구분", selection: $group) { Text("사용자").tag(false); Text("그룹").tag(true) }.frame(width: 145)
                TextField("로컬 계정 짧은 이름", text: $account)
                Toggle("쓰기 포함", isOn: $accountWrite)
            }
            HStack {
                Button("권한 추가…") { review("grant") }
                Button("같은 권한 회수…") { review("revoke") }
            }.disabled(blocked || !expand || account.isEmpty)
            Text("로컬 권한 시험 · 승인받은 일반 계정 두 개를 입력하세요. 별도 Mac에서도 위 SMB 주소로 각각 로그인하여 접근 여부를 확인하세요.").font(.caption)
            HStack {
                TextField("허용 기대 계정", text: $allow)
                TextField("거부 기대 계정", text: $deny)
                Button("계정별 읽기 확인…") {
                    guard let folder else { return }
                    model.perform(["action": "probe", "key": selected, "prior": folder, "allow": allow, "deny": deny])
                }.disabled(allow.isEmpty || deny.isEmpty || allow == deny || access == nil)
            }
        }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.perform(["action": "inspect", "path": url.path]) { response in
            path = response.path ?? ""; info = response.info; name = url.lastPathComponent
        }
    }
    private func reset() {
        name = folder?.name ?? ""; shared = folder?.shared ?? true; sealed = folder?.sealed ?? true
        path = ""; info = nil; readOnly = folder?.readOnly ?? true; guest = folder?.guest ?? false
        account = ""; accountWrite = false; allow = ""; deny = ""
    }
    private func review(_ mode: String) {
        guard let access else { return }
        let acl = mode == "grant" || mode == "revoke"
        let label = folder == nil ? name : selected
        var req: [String: Any] = ["action": "folder", "mode": mode, "key": label, "path": source, "info": access,
                                  "name": name, "shared": shared, "readOnly": acl ? !accountWrite : readOnly, "guest": guest, "sealed": sealed,
                                  "localRecovery": recovery, "expand": expand, "account": account, "group": group]
        if let folder { req["prior"] = folder }
        proposal = req
        operation = ["remove": "공유 해제", "grant": "폴더 권한 추가", "revoke": "폴더 권한 회수", "add": "SMB 공유 추가"][mode] ?? "SMB 설정 변경"
        let policy = name + " · " + DeskFolder(name: name, path: source, guest: guest, readOnly: readOnly, shared: shared, sealed: sealed, acl: access).summary
        let rights = (group ? "그룹 " : "사용자 ") + account + (accountWrite ? " 읽기·쓰기" : " 읽기")
        let next = acl ? rights : (mode == "remove" ? "공유 해제 · 파일 유지" : policy)
        let current = folder.map { $0.name + " · " + $0.summary } ?? "공유 안 함"
        preview = "이 Mac · \(label)\n\(source)\n\(current) → \(next)\n기존 연결에 영향을 줄 수 있습니다."
        confirming = true
    }
}
