import SwiftUI

@MainActor struct PeerDeviceConnection: View {
    @ObservedObject var sync: PeerSync
    @ViewState private var host = ""
    @ViewState private var port = ""
    @ViewState private var showAddress = false

    private var address: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var remotePort: UInt16? { UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines)) }

    var body: some View {
        Section {
            ViewThatFits(in: .horizontal) {
                HStack { status.fixedSize(); Spacer(); buttons }
                VStack(alignment: .leading, spacing: 10) { status; buttons }
            }
            let counts = sync.connectionCounts
            Text("현재 연결 \(counts.total)대 · \(counts.breakdown)").monospacedDigit()
            if counts.unclassified > 0 {
                Text("기기 유형을 공유하지 않은 연결은 미분류로 표시합니다.").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("앱 시작 시 등록 기기 자동 연결", isOn: Binding(get: { sync.reconnect }, set: { sync.setReconnect($0) }))
            Text("양쪽에서 켜면 같은 네트워크에서 일시 정지하지 않은 기기와 다시 연결합니다. 새 기기는 직접 승인해야 합니다.")
                .font(.caption).foregroundStyle(.secondary)
            if sync.discovering {
                WBNotice("두 Mac에서 ‘기기 찾기’를 누른 뒤 한쪽에서만 연결을 요청하세요. 2분 동안 새 기기를 등록할 수 있습니다. 기기를 찾지 못하면 로컬 네트워크 권한과 방화벽을 확인하세요.")
                ForEach(sync.services, id: \.self) { service in
                    HStack {
                        Label(service, systemImage: "bonjour").lineLimit(2)
                        Spacer()
                        Button("연결 요청") { sync.connect(service: service) }.fixedSize()
                    }
                }
            } else if !sync.online {
                WBNotice("등록한 Mac과 다시 연결하려면 양쪽에서 연결을 켜세요. 새 Mac을 등록해도 공유를 허용하기 전까지 작업을 보내지 않습니다.")
            }
            if sync.online {
                DisclosureGroup("사설망 주소로 연결", isExpanded: $showAddress) {
                    TextField("상대 Mac 주소", text: $host, prompt: Text("예: 192.168.0.2"))
                    TextField("상대 Mac 수신 포트", text: $port, prompt: Text("1–65535"))
                    Button("주소로 연결 요청") {
                        if let remotePort { sync.connect(host: address, port: remotePort) }
                    }.disabled(address.isEmpty || (remotePort ?? 0) == 0)
                    WBNotice("상대의 WorkBench 화면에 표시된 수신 포트를 입력하세요. 새 기기는 양쪽 모두 ‘기기 찾기’가 켜져 있어야 합니다.")
                }.textFieldStyle(.roundedBorder)
            }
        } header: { WBSectionTitle("기기 연결", symbol: "network") }
        if !sync.pairing.isEmpty {
            Section {
                WBNotice("두 화면의 확인값이 완전히 일치하고 내 Mac이 맞을 때만 양쪽에서 승인하세요. 값이 다르거나 요청한 적이 없으면 거부하세요.", symbol: "lock.shield", tint: .orange)
                ForEach(sync.pairing.keys.sorted(), id: \.self) { id in
                    if let code = sync.pairing[id] {
                        PeerDevicePairRequest(sync: sync, peerID: id, code: code).id(code)
                    }
                }
            } header: { WBSectionTitle("상대 확인 중", symbol: "checkmark.shield") }
        }
    }

    private var status: some View {
        HStack {
            if sync.discovering { WBInlineProgress("기기 찾는 중") }
            else if sync.online { WBBadge("등록 기기만 허용", symbol: "shield", tint: .indigo) }
            else { WBBadge("연결 꺼짐", symbol: "network.slash") }
            if let port = sync.port { Text("수신 포트 \(String(port))").textSelection(.enabled) }
        }
    }

    private var buttons: some View {
        HStack {
            if sync.discovering {
                Button("검색 종료") { sync.start(discover: false) }
            } else {
                Button("기기 찾기", systemImage: "bonjour") { sync.start(discover: true) }
                    .buttonStyle(.borderedProminent)
            }
            if sync.online {
                Button("연결 끄기") { sync.turnOff() }
            } else {
                Button("연결 켜기") { sync.start(discover: false) }
            }
        }.fixedSize()
    }
}

@MainActor private struct PeerDevicePairRequest: View {
    @ObservedObject var sync: PeerSync
    let peerID: String
    let code: String
    private var approved: Bool { sync.awaiting.contains(peerID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("상대 기기 · \(peerID)").font(.caption.monospaced()).textSelection(.enabled)
            Text(verbatim: code).font(.title.monospaced().bold()).textSelection(.enabled)
            HStack {
                if approved {
                    WBInlineProgress("상대 승인 대기 중")
                } else {
                    Button("확인값 일치 · 승인") {
                        guard sync.pairing[peerID] == code else { return }
                        sync.approve(peerID)
                    }
                }
                Button(approved ? "취소" : "거부", role: .destructive) {
                    if sync.pairing[peerID] == code { sync.reject(peerID) }
                }
            }
        }.padding(.vertical, 4)
    }
}
