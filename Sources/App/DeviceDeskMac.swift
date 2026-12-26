import SwiftUI
import AppKit
import CryptoKit
import Security
import UniformTypeIdentifiers

// A paired Mac may propose a name, never authorize or execute it. The recipient
// imports this signed, short-lived request, reviews the local diff and authenticates.
private struct DeskProposal: Codable {
    struct Change: Codable {
        let target, field, value: String
        let expires: Date
    }
    let data, publicKey, signature: Data
    var sender: String { SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined() }
    static func make(_ change: Change, sender: String) throws -> Self {
        let identity = try PeerIdentityStore.load()
        var key: SecKey?
        guard sender == identity.id, let sec = sec_identity_copy_ref(identity.tls)?.takeRetainedValue(),
              SecIdentityCopyPrivateKey(sec, &key) == errSecSuccess, let key,
              let pub = SecKeyCopyPublicKey(key), let bytes = SecKeyCopyExternalRepresentation(pub, nil) as Data? else {
            throw PeerWireError.identity
        }
        let data = try JSONEncoder().encode(change)
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, data as CFData, nil) as Data? else {
            throw PeerWireError.identity
        }
        return DeskProposal(data: data, publicKey: bytes, signature: signature)
    }
    func verified(target: String) throws -> Change {
        let key = try P256.Signing.PublicKey(x963Representation: publicKey)
        let sig = try P256.Signing.ECDSASignature(derRepresentation: signature)
        guard key.isValidSignature(sig, for: data) else { throw PeerWireError.identity }
        let change = try JSONDecoder().decode(Change.self, from: data)
        guard !target.isEmpty, change.target == target, change.expires > Date(),
              ["ComputerName", "LocalHostName", "HostName"].contains(change.field) else { throw PeerWireError.identity }
        return change
    }
}

struct DeviceDeskMac: View {
    @ObservedObject var model: DeviceDeskModel
    let mac: DeskMac
    @ObservedObject private var peers = PeerSync.shared
    @ViewState private var target = ""
    @ViewState private var field = "ComputerName"
    @ViewState private var value = ""
    @ViewState private var automatic = false
    @ViewState private var showRename = false
    @ViewState private var sender = ""
    @ViewState private var expires: Date?
    @ViewState private var recovery = false
    @ViewState private var expand = false
    @ViewState private var showUndo = false
    @ViewState private var before: [String: String] = [:]
    @ViewState private var undoID = ""
    @AppStorage(DeviceDeskModel.monitoringKey) private var monitor = false
    @AppStorage(DeviceDeskModel.lastCheckKey) private var lastCheck = 0.0
    @AppStorage(DeviceDeskModel.checkFailedKey) private var checkFailed = false
    private var local: Bool { target.isEmpty }
    private var profile: PeerProfile? { local ? peers.local : peers.peers.first { $0.id == target }?.profile }
    private var name: String { local ? "이 Mac" : peers.name(target) }
    private var approved: Bool {
        sender.isEmpty || ((expires ?? .distantPast) > .now && peers.peers.contains { $0.id == sender && !$0.paused })
    }
    private var current: String { local ? display(mac.names[field] ?? "") : "대상 Mac에서 확인" }
    private var proposed: String { automatic ? "자동 결정" : display(value) }
    private func display(_ text: String) -> String {
        if text.isEmpty { return field == "HostName" ? "자동 결정" : "미입력" }
        return field == "LocalHostName" ? (text.hasSuffix(".local") ? text : text + ".local") : text
    }
    private func reset() { sender = ""; expires = nil; automatic = false; value = "" }
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("대상", selection: $target) {
                    Text("이 Mac").tag("")
                    ForEach(peers.peers) { peer in
                        Text(peer.name + (peer.paused ? " · 일시 정지" : " · 페어링됨")).tag(peer.id).disabled(peer.paused)
                    }
                }.frame(maxWidth: 290)
                Spacer()
                Text(field + "  ·  " + current + "  →  " + proposed).bold().lineLimit(2).textSelection(.enabled)
            }
            if let profile {
                Text("WorkBench 별칭: \(profile.name)   역할: \(profile.roles.map(\.rawValue).sorted().joined(separator: ", "))   태그: \(profile.tags.sorted().joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    names
                    if local {
                        DeskSection(title: "공유 및 복구 보호") {
                            Toggle("앱 실행 중 다른 화면에서도 공유 활성화·허용 범위 확대 감시", isOn: $monitor)
                            if monitor {
                                Text("서비스와 SMB 공개 설정만 조회합니다. 폴더 권한은 이 화면에서 확인합니다. 사건함과 선택한 알림 채널에는 주소·계정 없이 보냅니다.").font(.caption)
                                if checkFailed { Text("최근 자동 조회 실패 · 상태를 다시 읽어 주세요.").foregroundStyle(.orange) }
                                if lastCheck > 0 {
                                    Text("마지막 공유 조회 · " + Date(timeIntervalSince1970: lastCheck).formatted()).font(.caption)
                                }
                            }
                            Toggle("현장에서 확인했고 기존 연결 외에 복구 수단이 있습니다", isOn: $recovery)
                            Toggle("게스트·쓰기·기존 ACL 공개·암호화 해제를 별도로 승인합니다", isOn: $expand)
                            Text("서비스 활성과 원격 접근 성공은 다릅니다. 화면 공유와 원격 관리는 동시에 사용할 수 없습니다. SSH·SFTP 변경은 원격 연결을 끊을 수 있으며 전체 디스크 접근은 별도입니다.").font(.caption)
                        }
                        DeskShares(model: model, mac: mac, recovery: $recovery, expand: $expand)
                        history
                    }
                }.padding(.bottom)
            }
        }
        .disabled(model.busy)
        .onChange(of: target) { _, _ in reset(); recovery = false; expand = false }
        .onChange(of: field) { _, _ in if sender.isEmpty { reset() } }
        .confirmationDialog("이 Mac의 \(field) 변경", isPresented: $showRename) {
            Button("관리자 승인 후 변경") {
                guard approved, before == mac.names, local else { model.notice = "대상·승인·이름이 변경되었습니다."; return }
                model.perform(["action": "rename", "before": before, "field": field, "value": automatic ? "" : value, "automatic": automatic]) { _ in reset() }
            }
        } message: { Text("\(current) → \(proposed)\n기존 주소와 자동화를 다시 확인하세요.") }
        .confirmationDialog("표시된 항목을 복구할까요?", isPresented: $showUndo) {
            Button("원래 값으로 복구") {
                model.perform(["action": "restore", "id": undoID, "localRecovery": recovery, "expand": expand]) { _ in
                    recovery = false; expand = false
                }
            }
        } message: { Text(mac.undoLabel) }
    }
    private var names: some View {
        DeskSection(title: "이름 · 한 항목씩 변경") {
            if local {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
                    ForEach(["ComputerName", "LocalHostName", "HostName"], id: \.self) { key in
                        GridRow {
                            Text(key).foregroundStyle(.secondary)
                            Text((mac.names[key] ?? "").isEmpty ? "미설정 · 자동 결정" : (mac.names[key] ?? "") + (key == "LocalHostName" ? ".local" : ""))
                        }
                    }
                    GridRow { Text("현재 유효 이름").foregroundStyle(.secondary); Text(mac.effective) }
                }.textSelection(.enabled)
                if mac.restricted { Text("조직 정책으로 관리되거나 정책을 확인할 수 없습니다.").foregroundStyle(.orange) }
                Button("페어링된 Mac의 서명 요청 열기…") { openRequest() }.disabled(peers.localID.isEmpty)
                if !sender.isEmpty {
                    HStack {
                        Text("요청: \(peers.name(sender)) · 이 Mac의 별도 승인 필요")
                        Button("거절") { reset() }
                    }
                }
            } else {
                Text("\(name)에는 서명한 제안만 전달합니다. 대상 Mac에서 요청 파일을 열어 실제 값과 비교한 후 직접 승인해야 합니다.")
            }
            Picker("항목", selection: $field) {
                Text("기기 이름").tag("ComputerName")
                Text("로컬 호스트 이름").tag("LocalHostName")
                Text("시스템 호스트 이름").tag("HostName")
            }.pickerStyle(.segmented).disabled(!sender.isEmpty)
            HStack {
                TextField(field == "LocalHostName" ? "단일 레이블 · .local 제외" : "새 이름", text: $value).disabled(automatic || !sender.isEmpty)
                if field != "ComputerName" && local {
                    Button("기기 이름으로 제안") {
                        let latin = (mac.names["ComputerName"] ?? "").applyingTransform(.toLatin, reverse: false) ?? ""
                        let label = latin.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
                            .replacingOccurrences(of: "[^a-zA-Z0-9]+", with: "-", options: .regularExpression)
                        value = String(label.prefix(63)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                        automatic = false
                    }.disabled(!sender.isEmpty)
                }
            }
            if field == "HostName" { Toggle("명시값 해제 · 자동 결정으로 복귀", isOn: $automatic).disabled(!sender.isEmpty) }
            Text("SSH 별칭·공유 주소·인증서·네트워크 드라이브·자동화에 영향을 줄 수 있습니다. DNS·VPN·신뢰 키·프로젝트는 수정하지 않습니다.").font(.caption)
            HStack {
                if local {
                    Button("변경 검토…") { before = mac.names; showRename = true }
                        .disabled(mac.restricted || (!automatic && value.isEmpty) || !approved || mac.names[field] == (automatic ? "" : value))
                    if field == "LocalHostName" {
                        Button("Bonjour 주소 확인") { model.perform(["action": "resolve", "value": value.isEmpty ? mac.names[field] ?? "" : value]) }
                    }
                } else {
                    Button("서명한 변경 요청 저장…") { saveRequest() }
                        .disabled(peers.localID.isEmpty || (!automatic && value.isEmpty) || !peers.peers.contains { $0.id == target && !$0.paused })
                }
            }
        }
    }
    private var history: some View {
        DeskSection(title: "이 Mac의 변경 기록") {
            if mac.history.isEmpty { Text("기록 없음").foregroundStyle(.secondary) }
            if !mac.undo.isEmpty {
                Text(mac.undoLabel).textSelection(.enabled)
                Button("복구 검토…") { undoID = mac.undo; showUndo = true }
            }
            ForEach(Array(mac.history.enumerated()), id: \.offset) { _, item in Text(item).font(.caption) }
        }
    }
    private func saveRequest() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "mac-name.json"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do {
            let proposal = try DeskProposal.make(.init(target: target, field: field, value: automatic ? "" : value, expires: .now.addingTimeInterval(900)), sender: peers.localID)
            try JSONEncoder().encode(proposal).write(to: file, options: .atomic)
            model.notice = "15분 이내에 대상 Mac으로 파일을 전달하세요. 이름은 아직 변경되지 않았습니다."
        } catch { model.notice = "서명 또는 파일 저장 실패 · 페어링과 키체인 접근을 확인하세요." }
    }
    private func openRequest() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do {
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 16384 else { throw PeerWireError.identity }
            let proposal = try JSONDecoder().decode(DeskProposal.self, from: Data(contentsOf: file))
            let change = try proposal.verified(target: peers.localID)
            guard peers.peers.contains(where: { $0.id == proposal.sender && !$0.paused }) else { throw PeerWireError.identity }
            sender = proposal.sender; expires = change.expires
            field = change.field; value = change.value; automatic = field == "HostName" && value.isEmpty
        } catch { model.notice = "서명·페어링·대상 또는 요청 기한을 확인하세요." }
    }
}
