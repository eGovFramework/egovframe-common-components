import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DeviceDeskMobile: View {
    @ObservedObject var model: DeviceDeskModel
    @ViewState private var selection = ""
    @ViewState private var owner = false
    @ViewState private var network = false
    @ViewState private var input = false
    @ViewState private var clipboard = false
    @ViewState private var autosync = false
    @ViewState private var record = false
    @ViewState private var manufacturer = false
    @ViewState private var transfer = false
    @ViewState private var developer = false
    @ViewState private var install = false
    @ViewState private var bundle = ""
    @ViewState private var result = ""
    @ViewState private var pairAddress = ""
    @ViewState private var connectAddress = ""
    @ViewState private var code = ""
    @ViewState private var pairingOwner = false
    @ViewState private var knownNetwork = false
    @ViewState private var lastPhone: DeskPhone?
    @ViewState private var mirrorOwner = false
    @ViewState private var mirrorInput = false
    private var devices: [DeskPhone] { model.mobile?.rows ?? [] }
    private var selected: DeskPhone? { devices.first { $0.id == selection } }
    private var locked: Bool { model.busy || !model.session.isEmpty }
    private var groups: [String] { Set(devices.map(\.device)).sorted() }
    private var mirrorURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ScreenContinuity") }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let lastPhone, !locked, selection.isEmpty {
                    recovery(lastPhone)
                }
                listing.disabled(locked)
                if let phone = selected {
                    controls(phone).disabled(locked)
                }
                apple.disabled(locked)
                wireless.disabled(locked)
                DeskSection(title: "세션 종료 · 분실 및 신뢰 철회") {
                    Text("Android: 세션 종료 후 무선 디버깅 → 페어링 기기에서 이 Mac 삭제, USB 디버깅 승인 취소 후 케이블 분리. 망·연결·승인이 바뀌면 다시 선택하세요.")
                    Text("iPhone: QuickTime 녹화를 중단하고 미러링을 종료하세요. 설정 → 일반 → AirPlay 및 연속성 → iPhone 미러링에서 Mac 삭제. 유선 신뢰 철회는 위치 및 개인정보 보호 재설정의 다른 영향도 확인하세요.")
                    Text("민감 화면 보호를 우회하지 않습니다. 화면·알림·키 입력·식별자는 봇·모델·ntfy로 전송하지 않습니다. 알림 구독은 제어 권한이 아닙니다.").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.bottom)
        }
        .onChange(of: selection) { _, _ in reset() }
        .onChange(of: model.session) { _, token in
            if token.isEmpty { clearApprovals() }
        }
        .onChange(of: model.inventoryRevision) { _, _ in clearApprovals() }
        .onChange(of: owner) { _, allowed in if !allowed { reset() } }
        .onChange(of: network) { _, allowed in if !allowed { reset() } }
        .onDisappear { clearApprovals(); lastPhone = nil }
    }
    private func recovery(_ previous: DeskPhone) -> some View {
        let matches = devices.filter { $0.device == previous.device && $0.ready }
        return DeskSection(title: "세션 종료 · " + previous.label) {
            Text("입력과 녹화를 다시 시작하지 않습니다. 같은 기기라도 경로와 권한을 다시 선택하세요.")
            if matches.isEmpty {
                Text("케이블과 기기 승인을 확인하거나 무선 디버깅 화면의 새 연결 주소로 연결하세요.")
            }
            HStack {
                ForEach(matches) { phone in
                    Button(phone.route + " 다시 선택") { selection = phone.id; lastPhone = nil }
                }
                Button("연결 다시 확인") { model.refresh() }
                Button("닫기") { lastPhone = nil }
            }
        }
    }
    private var listing: some View {
        DeskSection(title: "연결 기기 · 경로 하나를 선택하세요") {
            if let inventory = model.mobile {
                ForEach(inventory.warnings, id: \.self) { warning in Text(warning).foregroundStyle(.orange) }
                if groups.isEmpty && inventory.warnings.isEmpty { Text("표시할 기기가 없습니다. 케이블·신뢰·무선 디버깅 상태를 확인하세요.") }
                ForEach(groups, id: \.self) { device in
                    let rows = devices.filter { $0.device == device }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(rows.first?.title ?? "") · \(device.prefix(6))").bold()
                        ForEach(rows) { phone in
                            HStack {
                                Button { selection = phone.id; lastPhone = nil } label: {
                                    Label(phone.route + " · " + String(phone.id.prefix(6)), systemImage: selection == phone.id ? "checkmark.circle.fill" : "circle")
                                }.buttonStyle(.plain)
                                Text(phone.status).foregroundStyle(.secondary)
                                Spacer()
                                Text(capability(phone, inventory)).font(.caption)
                            }
                        }
                    }
                }
                Text("ADB \(inventory.adb ? "사용 가능" : "미설치") · scrcpy \(inventory.scrcpy ? "사용 가능" : "미설치")").font(.caption)
            } else {
                Text("‘연결 기기 조회’로 USB·개발 도구 연결과 신뢰 상태를 확인하세요. ADB가 설치되어 있으면 로컬 서버가 시작될 수 있습니다.")
            }
        }
    }
    private func capability(_ phone: DeskPhone, _ list: DeskMobile) -> String {
        if !phone.android {
            if phone.route == "USB" { return "QuickTime 보기 전용 · 입력 불가" }
            return phone.route == "Wi-Fi" ? "입력은 Apple 미러링에서 별도 승인" : "지원 불가"
        }
        if !phone.ready || !list.scrcpy { return "화면 지원 불가" }
        return selection == phone.id && manufacturer && input && owner && (phone.route == "USB" || network) ? "제어 가능" : "보기 전용"
    }
    private func controls(_ phone: DeskPhone) -> some View {
        DeskSection(title: "선택 · " + phone.label) {
            Toggle("내 기기 또는 관리 권한이 있는 기기입니다", isOn: $owner)
            if phone.route != "USB" { Toggle("신뢰하는 네트워크입니다", isOn: $network) }
            if phone.ready {
                Group {
                    if phone.android { android(phone) }
                    development(phone)
                }.disabled(!owner || (phone.route != "USB" && !network))
            } else {
                Text(phone.android ? "기기에서 USB 디버깅과 이 컴퓨터를 승인하세요. 자동 검색된 무선 기기는 아래 연결 주소로 직접 연결하세요." : "Finder에서 신뢰를 승인하세요. 개발 앱은 Xcode 개발자 모드와 별도 연결 승인이 필요합니다.")
            }
            if phone.disconnectable {
                Button("선택한 무선 연결 해제", role: .destructive) {
                    model.perform(request("disconnect", phone)) { _ in selection = ""; model.refresh() }
                }.disabled(!owner || !network)
            }
        }
    }
    @ViewBuilder private func android(_ phone: DeskPhone) -> some View {
        Text("개발자 옵션 → USB 디버깅 및 기기의 이 컴퓨터 신뢰 승인 필요 · 제조사가 입력을 제한하면 보기만 사용하세요.")
        Toggle("기기에서 키보드·마우스 제어를 허용함", isOn: $manufacturer)
            .onChange(of: manufacturer) { _, enabled in if !enabled { input = false } }
        HStack {
            Toggle("마우스 입력 승인", isOn: $input).disabled(!manufacturer)
                .onChange(of: input) { _, enabled in if !enabled { clipboard = false } }
            Toggle("키보드·수동 클립보드 승인", isOn: $clipboard).disabled(!input)
                .onChange(of: clipboard) { _, enabled in if !enabled { autosync = false } }
            Toggle("자동 동기화 승인", isOn: $autosync).disabled(!clipboard)
            Toggle("녹화 승인", isOn: $record)
        }
        Text("scrcpy의 키보드는 수동 복사·붙여넣기 단축키를 포함합니다. 클립보드를 승인하지 않으면 마우스로만 제어합니다. 녹화는 소리 없이 선택한 새 MP4에만 저장합니다.").font(.caption)
        HStack {
            Button(input ? "이 기기 제어 시작" : "보기 전용 시작") { start(phone) }
                .disabled(model.mobile?.scrcpy != true)
        }
        HStack {
            Toggle("선택 파일 1개 전송 승인", isOn: $transfer)
            Button("Download로 보내기…") { pickFile(phone, apk: false) }.disabled(!transfer)
        }
    }
    private func development(_ phone: DeskPhone) -> some View {
        DisclosureGroup("개발 앱 실행·시험 · 일반 제어와 별도") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("내 개발 앱과 이 시험 기기만 승인합니다", isOn: $developer)
                if phone.android {
                    HStack {
                        Toggle("APK 1개 설치 승인", isOn: $install)
                        Button("APK 선택·설치…") { pickFile(phone, apk: true) }.disabled(!developer || !install)
                    }
                }
                HStack {
                    TextField(phone.android ? "테스트 패키지/러너" : "번들 ID", text: $bundle)
                    Button(phone.android ? "시험 실행" : "기기에서 실행") {
                        var payload = request(phone.android ? "test" : "launch", phone)
                        payload["bundle"] = bundle; payload["developer"] = developer
                        result = ""
                        model.perform(payload) { reply in result = reply.message ?? ""; developer = false }
                    }.disabled(!developer || bundle.isEmpty)
                }
                if !result.isEmpty {
                    Text(result)
                    Button("이 결과만 프로젝트에 저장…") {
                        let panel = NSSavePanel(); panel.allowedContentTypes = [.plainText]; panel.nameFieldStringValue = "test-result.txt"
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        do { try result.write(to: url, atomically: true, encoding: .utf8) }
                        catch { model.notice = "시험 결과를 저장하지 못했습니다." }
                    }
                }
            }.padding(.top, 6)
        }
    }
    private var apple: some View {
        DeskSection(title: "iPhone · Apple에서 연결 승인") {
            Text("USB · 잠금 해제 → Finder에서 기기 선택 → 양쪽에서 신뢰 승인. QuickTime의 파일 → 새로운 동영상 녹화에서 카메라로 해당 iPhone을 선택하세요. 보기만 가능하며 녹화는 직접 버튼을 눌러 승인·종료합니다.")
            HStack {
                Button("Finder 열기") { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser) }
                Button("QuickTime Player 열기") { openQuickTime() }
                Link("유선 화면·녹화 안내", destination: URL(string: "https://support.apple.com/guide/quicktime-player/record-a-movie-qtp356b55534/mac")!)
            }
            Divider()
            Text("무선 · macOS 15 이상, Apple Silicon 또는 T2 Mac, iOS 18 이상, 지원 지역·동일 Apple 계정·이중 인증·근거리 Wi-Fi와 Bluetooth·잠긴 iPhone이 필요합니다. Apple에서 한 쌍만 연결하고 직접 입력합니다. 잠금을 해제하면 미러링이 중단됩니다.")
            if mirrorURL == nil { Text("지원 불가 · 이 Mac에 iPhone 미러링 앱이 없습니다.").foregroundStyle(.orange) }
            HStack {
                Toggle("본인 iPhone 확인", isOn: $mirrorOwner)
                Toggle("Apple 미러링 입력 승인", isOn: $mirrorInput)
                Button("iPhone 미러링 열기") {
                    guard let mirrorURL else { return }
                    lastPhone = nil
                    model.startMirror(at: mirrorURL)
                }
                    .disabled(!mirrorOwner || !mirrorInput || mirrorURL == nil || !selection.isEmpty)
                Link("지원 조건", destination: URL(string: "https://support.apple.com/ko-kr/120421")!)
            }
            if !selection.isEmpty { Button("기기 선택 해제 후 Apple에서 대상 확인") { selection = "" } }
        }
    }
    private var wireless: some View {
        DeskSection(title: "Android 11 이상 · 무선 디버깅") {
            Text("개발자 옵션에서 무선 디버깅을 켜세요. 페어링 코드 화면의 주소와 기본 화면의 연결 주소는 다릅니다. 코드는 저장하지 않습니다. 인터넷 공개·상시 5555 포트는 지원하지 않습니다.")
            Toggle("관리 권한이 있는 내 기기입니다", isOn: $pairingOwner)
            Toggle("같은 신뢰 사설망입니다", isOn: $knownNetwork)
            HStack {
                TextField("페어링 IPv4:포트", text: $pairAddress)
                SecureField("6자리 코드", text: $code).frame(width: 120)
                Button("페어링") {
                    let secret = code; code = ""
                    model.perform(["action": "pair", "address": pairAddress, "code": secret, "network": knownNetwork, "owner": pairingOwner])
                }.disabled(code.count != 6 || pairAddress.isEmpty)
            }.disabled(!pairingOwner || !knownNetwork)
            HStack {
                TextField("연결 IPv4:포트", text: $connectAddress)
                Button("연결 후 조회") {
                    model.perform(["action": "connect", "address": connectAddress, "pairAddress": pairAddress, "network": knownNetwork, "owner": pairingOwner]) { _ in
                        knownNetwork = false; pairingOwner = false; model.refresh()
                    }
                }.disabled(connectAddress.isEmpty || pairAddress == connectAddress)
            }.disabled(!pairingOwner || !knownNetwork)
        }
    }
    private func request(_ action: String, _ phone: DeskPhone) -> [String: Any] {
        ["action": action, "id": phone.id, "owner": owner, "network": network]
    }
    private func start(_ phone: DeskPhone) {
        var payload = request("session", phone)
        payload["input"] = input && manufacturer; payload["clipboard"] = clipboard; payload["sync"] = autosync; payload["record"] = record
        if record {
            let panel = NSSavePanel(); panel.allowedContentTypes = [.mpeg4Movie]; panel.nameFieldStringValue = "screen.mp4"
            guard panel.runModal() == .OK, let file = panel.url else { return }
            payload["file"] = file.path
        }
        lastPhone = phone
        model.start(payload, label: phone.label + (input && manufacturer ? " · 입력" : " · 보기 전용") + (record ? " · 녹화" : ""))
    }
    private func pickFile(_ phone: DeskPhone, apk: Bool) {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var payload = request(apk ? "install" : "push", phone)
        payload["file"] = url.path; payload["developer"] = developer
        payload["install"] = install; payload["transfer"] = transfer
        transfer = false; install = false
        model.perform(payload)
    }
    private func reset() {
        owner = false; network = false; input = false; clipboard = false; autosync = false; record = false; manufacturer = false
        transfer = false; developer = false; install = false; bundle = ""; result = ""
    }
    private func openQuickTime() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.QuickTimePlayerX") else {
            model.notice = "QuickTime Player가 없습니다."; return
        }
        NSWorkspace.shared.open(url)
    }
    private func clearApprovals() {
        selection = ""; reset()
        pairingOwner = false; knownNetwork = false; code = ""
        mirrorOwner = false; mirrorInput = false
    }
}
