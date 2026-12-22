import SwiftUI

struct ScanReport: Decodable {
    let path, title: String

    // The report header includes the scan summary and signature refresh result.
    var needsReview: Bool {
        !title.contains("개 검사 · 탐지 없음") || title.contains("실패")
    }
}

struct ScanSchedule: Decodable, Equatable {
    static let days = ["일요일", "월요일", "화요일", "수요일", "목요일", "금요일", "토요일"]
    var weekday = 1, hour = 9, minute = 0
    var quarantine = false, notify = false

    var summary: String {
        let day = weekday == -1 ? "매일" : "매주 \(Self.days[weekday])"
        let time = String(format: "%02d:%02d", hour, minute)
        return "\(day) \(time) · 자동 격리 \(quarantine ? "켬" : "끔") · 알림 \(notify ? "켬" : "끔")"
    }

    var arguments: [String] {
        ["enable", String(weekday), String(hour), String(minute), quarantine ? "1" : "0", notify ? "1" : "0"]
    }
}

struct QuarantinedFile: Decodable, Identifiable {
    let id, path, signature, date: String
}

struct ScanStatus: Decodable {
    let active, configured, installed: Bool
    let database, notice: String
    let reports: [ScanReport]
    let health: [String]
    let schedule: ScanSchedule
    let quarantined: [QuarantinedFile]
}

private enum ScanConfirmation: Equatable {
    case save, disable, restore(String)
}

@MainActor final class Antivirus: ObservableObject {
    @Published private(set) var state: ScanStatus?
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var failure = ""
    @Published var draft = ScanSchedule()
    private var lastSchedule = ScanSchedule()
    @Published fileprivate var confirmation: ScanConfirmation?

    func run(_ arguments: [String] = []) {
        guard !busy else { return }
        busy = true
        message = ""
        failure = ""
        Task {
            defer { busy = false }
            if !arguments.isEmpty {
                do {
                    message = try await Task.detached { try query("av", arguments) }.value
                } catch {
                    failure = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                    if failure.isEmpty { failure = "백신 작업 실패" }
                }
            }
            do {
                let text = try await Task.detached { try query("av", ["status"]) }.value
                let current = try JSONDecoder().decode(ScanStatus.self, from: Data(text.utf8))
                let changedSchedule = arguments.first == "enable" || arguments.first == "disable"
                if draft == lastSchedule || (changedSchedule && failure.isEmpty) {
                    draft = current.schedule
                }
                lastSchedule = current.schedule
                state = current
            } catch {
                state = nil
                if !failure.isEmpty { failure += "\n" }
                failure += "백신 상태 조회 실패 · \(error.localizedDescription)"
            }
        }
    }
}

struct AntivirusPanel: View {
    @ObservedObject var av: Antivirus
    let manage: () -> Void

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "shield.lefthalf.filled").font(.title).foregroundStyle(.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("ClamAV · 다운로드 폴더").font(.title3.bold())
                    Text("하위 폴더 포함 · 심볼릭 링크 제외").foregroundStyle(.secondary)
                }
                Spacer()
                if av.busy { ProgressView("백신 작업 중").labelsHidden().controlSize(.small) }
            }
            if let state = av.state {
                if !state.installed {
                    SecurityWarning("/opt/homebrew/bin에서 clamscan과 freshclam을 모두 확인할 수 없습니다.")
                    Button("ClamAV 설치 상태 확인…", action: manage)
                }
                HStack {
                    Button("지금 검사", systemImage: "play.fill") { av.run(["scan"]) }.buttonStyle(.borderedProminent)
                    Button("서명 갱신", systemImage: "arrow.down.circle") { av.run(["update"]) }.disabled(!state.notice.isEmpty)
                }.disabled(av.busy || !state.installed)
                LabeledContent("바이러스 서명 수정일", value: state.database)
                if !state.notice.isEmpty { SecurityWarning(state.notice) }
                if let latest = state.reports.first, latest.needsReview {
                    reportRow(latest, latest: true)
                }
            }
            if !av.message.isEmpty {
                if av.message.contains("검사한 파일 없음") {
                    Label(av.message, systemImage: "info.circle").foregroundStyle(.secondary)
                } else {
                    Label { Text(verbatim: av.message) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        .textSelection(.enabled)
                }
            }
            if !av.failure.isEmpty {
                SecurityWarning(av.failure)
            }
        } header: {
            Text("다운로드 검사")
        } footer: {
            Text("수동 검사는 파일을 삭제하거나 격리하지 않습니다.")
        }
        if let state = av.state {
            schedule(state)
            quarantine(state.quarantined)
            history(state)
        }
        SecurityUtilities()
    }

    private func confirming(_ choice: ScanConfirmation) -> Binding<Bool> {
        Binding(get: { av.confirmation == choice }, set: { shown in
            av.confirmation = shown ? choice : nil
        })
    }

    private func schedule(_ state: ScanStatus) -> some View {
        Section {
            if state.active != state.configured {
                SecurityWarning("예약 등록 상태 확인 필요")
            }
            LabeledContent("현재 예약", value: state.configured ? state.schedule.summary : "꺼짐")
            LabeledContent("검사 시각") {
                HStack(spacing: 6) {
                    Picker("반복", selection: $av.draft.weekday) {
                        Text("매일").tag(-1)
                        ForEach(ScanSchedule.days.indices, id: \.self) { index in
                            Text("매주 \(ScanSchedule.days[index])").tag(index)
                        }
                    }.fixedSize()
                    Picker("시", selection: $av.draft.hour) {
                        ForEach(0..<24, id: \.self) { Text(String(format: "%02d시", $0)) }
                    }.fixedSize()
                    Picker("분", selection: $av.draft.minute) {
                        ForEach(0..<60, id: \.self) { Text(String(format: "%02d분", $0)) }
                    }.fixedSize()
                }.labelsHidden()
            }
            Toggle(isOn: $av.draft.quarantine) {
                Text("탐지 파일 자동 격리")
                Text("서명으로 확인한 파일만 격리합니다. 추정 탐지, 한도 초과, 검사 오류는 보고서에서 직접 확인하세요.")
            }
            Toggle(isOn: $av.draft.notify) {
                Text("검사 완료·탐지·오류 알림")
                Text("macOS에서 알림을 허용해야 합니다.")
            }
            HStack {
                let save = state.configured ? "예약 변경" : "예약 저장"
                Button(save + "…") { av.confirmation = .save }
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.installed || (state.configured && state.active && state.schedule == av.draft))
                    .confirmationDialog(save + "을 진행할까요?", isPresented: confirming(.save), titleVisibility: .visible) {
                        Button(save, role: av.draft.quarantine ? .destructive : nil) { av.run(av.draft.arguments) }
                        Button("취소", role: .cancel) {}
                    } message: {
                        let note = av.draft.quarantine ? "탐지 파일을 원래 위치에서 격리함으로 옮깁니다. 오탐 파일도 이동할 수 있습니다." : "탐지 파일은 원래 위치에 둡니다."
                        Text("\(av.draft.summary)\n\(note)")
                    }
                if state.configured {
                    Button("예약 해제…") { av.confirmation = .disable }
                        .confirmationDialog("정기 검사를 해제할까요?", isPresented: confirming(.disable), titleVisibility: .visible) {
                            Button("예약 해제", role: .destructive) { av.run(["disable"]) }
                            Button("취소", role: .cancel) {}
                        } message: {
                            Text("\(state.schedule.summary)\n검사 기록과 격리 파일은 유지됩니다.")
                        }
                }
                if av.draft != state.schedule {
                    Spacer()
                    Button("변경 취소") { av.draft = state.schedule }
                }
            }
        } header: {
            Text("정기 검사")
        } footer: {
            Text("로그인한 사용자 세션에서 서명을 갱신한 뒤 검사합니다. 갱신에 실패하면 로컬 서명을 사용합니다.")
        }
        .disabled(av.busy).toggleStyle(.switch)
    }

    private func quarantine(_ files: [QuarantinedFile]) -> some View {
        Section("격리함 · \(files.count)개") {
            if files.isEmpty {
                Text("격리된 파일이 없습니다.").foregroundStyle(.secondary)
            } else {
                SecurityWarning("오탐으로 확인한 파일만 복원하세요. 복원하면 다시 실행할 수 있습니다.")
                ForEach(files) { file in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: file.path).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            Text("\(file.date) · \(file.signature)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("복원…") { av.confirmation = .restore(file.id) }
                            .fixedSize()
                            .accessibilityLabel("복원: \(file.path)")
                            .disabled(av.busy)
                            .confirmationDialog("탐지 파일을 원래 위치로 복원할까요?", isPresented: confirming(.restore(file.id)), titleVisibility: .visible) {
                                Button("원래 위치로 복원", role: .destructive) { av.run(["restore", file.id]) }
                                Button("취소", role: .cancel) {}
                            } message: {
                                Text("\(file.path)\n\(file.signature)\n\n악성 파일일 수 있습니다. 오탐을 확인한 경우에만 복원하세요. 기존 파일은 덮어쓰지 않습니다.")
                            }
                    }
                }
            }
        }
    }

    private func reportRow(_ report: ScanReport, latest: Bool = false) -> some View {
        HStack {
            if report.needsReview {
                SecurityWarning(latest ? "최근 검사 확인 필요\n\(report.title)" : report.title)
            } else {
                Label { Text(verbatim: report.title) } icon: {
                    Image(systemName: "checkmark.circle").foregroundStyle(.green)
                }.textSelection(.enabled)
            }
            Spacer()
            Button("보고서 열기") { NSWorkspace.shared.open(URL(fileURLWithPath: report.path)) }
                .fixedSize()
                .accessibilityLabel("보고서 열기: \(report.title)")
        }
    }

    private func history(_ state: ScanStatus) -> some View {
        let previous = state.reports.dropFirst(state.reports.first?.needsReview == true ? 1 : 0)
        return Section {
            ForEach(state.health, id: \.self) { line in
                if ReportDocument.warning(line) {
                    SecurityWarning(line)
                } else {
                    Text(line).foregroundStyle(.secondary)
                }
            }
            if state.reports.isEmpty {
                Text("아직 검사 기록이 없습니다.").foregroundStyle(.secondary)
            } else if previous.isEmpty {
                Text("이전 검사 기록이 없습니다.").foregroundStyle(.secondary)
            } else {
                ForEach(previous, id: \.path) { report in reportRow(report) }
            }
        } header: {
            Text(previous.count == state.reports.count ? "최근 검사 이력" : "이전 검사 이력")
        } footer: {
            if !state.reports.isEmpty {
                Text("최근 30건을 표시합니다. 상세 보고서에는 탐지 경로가 포함될 수 있습니다.")
            }
        }
    }
}
