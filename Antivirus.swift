import SwiftUI

struct ScanReport: Decodable {
    let path, title: String
}
struct ScanStatus: Decodable {
    let active, configured, installed: Bool
    let database, notice: String
    let reports: [ScanReport]
    let health: [String]
}
@MainActor final class Antivirus: ObservableObject {
    @Published var state: ScanStatus?
    @Published var busy = false
    @Published var message = ""
    @Published var failure = ""
    func run(_ action: String = "status") {
        guard !busy else { return }
        busy = true
        message = ""
        failure = ""
        Task {
            defer { busy = false }
            if action != "status" {
                do {
                    message = try await Task.detached { try query("av", [action]) }.value
                } catch { failure = error.localizedDescription }
            }
            do {
                let text = try await Task.detached { try query("av", ["status"]) }.value
                state = try JSONDecoder().decode(ScanStatus.self, from: Data(text.utf8))
            } catch { failure = error.localizedDescription }
        }
    }
}
struct AntivirusPanel: View {
    @ObservedObject var av: Antivirus
    let manage:()->Void
    var body: some View {
        Section("ClamAV") {
            Label("다운로드 폴더 검사", systemImage: "shield.lefthalf.filled")
                .font(.title3.bold()).foregroundStyle(.teal)
            Text("다운로드 폴더와 하위 폴더를 검사합니다. 심볼릭 링크를 따라가지 않으며 파일을 삭제하거나 격리하지 않습니다.")
                .foregroundStyle(.secondary)
            if av.state?.installed == false {
                Button("ClamAV 설치 상태 확인…",action:manage)
                Text("/opt/homebrew/bin에서 clamscan과 freshclam을 모두 확인할 수 없습니다.").foregroundStyle(.secondary)
            }
            LabeledContent("daily 서명 파일 수정일", value: av.state?.database ?? "확인 중")
            if let notice = av.state?.notice, !notice.isEmpty {
                Label(notice, systemImage: "clock").foregroundStyle(.orange)
            }
            ForEach(av.state?.health ?? [], id:\.self) { line in
                Text(line).foregroundStyle(line.contains("확인 필요") ? Color.orange : Color.secondary)
            }
            HStack {
                Button("지금 검사", systemImage: "play.fill") { av.run("scan") }.buttonStyle(.borderedProminent)
                Button("서명 갱신", systemImage: "arrow.down.circle") { av.run("update") }.disabled(av.state?.notice.isEmpty == false)
                if av.busy { ProgressView().controlSize(.small) }
            }.disabled(av.busy || av.state?.installed != true)
            if !av.failure.isEmpty { Label(av.failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
            if !av.message.isEmpty { Text(av.message).foregroundStyle(.secondary) }
        }
        if let state = av.state {
            Section("정기 검사") {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("매주 월요일 오전 9시").font(.headline)
                        Text(state.active ? "예약됨" : (state.configured ? "등록 상태 확인 필요" : "예약 꺼짐")).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(state.configured ? "예약 해제" : "예약 켜기") {
                        av.run(state.configured ? "disable" : "enable")
                    }.disabled(av.busy)
                }
                Text("로그인한 사용자 세션에서 서명 갱신 후 검사합니다. 갱신에 실패하면 로컬 서명으로 검사를 시도합니다.")
                    .foregroundStyle(.secondary)
            }
            Section("최근 검사 보고서") {
                if state.reports.isEmpty { Text("아직 검사 기록이 없습니다.") }
                ForEach(state.reports, id: \.path) { report in
                    HStack {
                        Text(report.title).textSelection(.enabled)
                        Spacer()
                        Button("보고서 열기") { NSWorkspace.shared.open(URL(fileURLWithPath: report.path)) }
                    }
                }
                Text("최근 30건을 표시합니다. 상세 보고서에는 탐지 경로가 포함될 수 있습니다.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
