import SwiftUI
import UniformTypeIdentifiers

// Build the report from counts and finite labels, not by trying to redact arbitrary command output.
struct ManagementDiagnostics: Identifiable {
    var id: Date { generated }
    let assessment: ManagementAssessment
    let events: [ManagementEvent]
    let inspected: Date?
    let launch: Int?
    let generated: Date

    func preview(days: Int, checks: Bool, history: Bool, performance: Bool) -> String {
        let cutoff = generated.addingTimeInterval(-86400 * Double(days))
        let date = ISO8601DateFormatter()
        var lines = ["MARU WorkBench · 진단 v1", "조회 기간: \(date.string(from: cutoff)) – \(date.string(from: generated))"]
        if checks {
            lines.append("환경 점검 · 최근 로컬 결과")
            if let inspected, cutoff...generated ~= inspected {
                lines.append(date.string(from: inspected))
                for level in [ManagementFinding.Priority.blocked, .interrupted, .optional] {
                    let label = level == .blocked ? "막힘" : level == .interrupted ? "중단·재검토" : "선택 사항"
                    lines.append("\(label) \(assessment.findings.filter { $0.priority == level }.count)건")
                }
                lines.append("미확인 범위 \(assessment.unchecked.count)개")
            } else { lines.append("기간 내 확인 결과 없음") }
        }
        if history {
            lines.append("변경 이력 · 현재 보관된 기록 범위")
            let start = lines.count
            for item in events where cutoff...generated ~= item.date {
                lines.append("\(date.string(from: item.date)) · \(item.source.rawValue) · \(item.result)")
            }
            if start == lines.count { lines.append("기간 내 기록 없음") }
        }
        if performance {
            lines.append("현재 실행 · 첫 화면 " + (launch.map { "\($0) ms" } ?? "미확인"))
        }
        return lines.joined(separator: "\n")
    }
}

struct ManagementDiagnosticsSheet: View {
    let report: ManagementDiagnostics
    @Environment(\.dismiss) private var dismiss
    @ViewState private var checks = true
    @ViewState private var history = false
    @ViewState private var performance = false
    @ViewState private var days = 7
    @ViewState private var error = ""

    var body: some View {
        let text = report.preview(days: days, checks: checks, history: history, performance: performance)
        VStack(alignment: .leading, spacing: 14) {
            Text("진단 자료 검토").font(.title2.bold())
            Picker("최근 기간", selection: $days) {
                ForEach([1, 7, 30], id: \.self) { Text("\($0)일").tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                Toggle("점검 건수", isOn: $checks)
                Toggle("변경 기록", isOn: $history)
                Toggle("현재 실행 성능", isOn: $performance)
            }
            Text("계정·별칭·경로·명령 출력·설정값·작업 본문을 제외했습니다. 아래 내용만 파일로 저장하며 외부로 전송하지 않습니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(verbatim: text).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.wbSurface()
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("로컬 파일로 저장…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "WorkBench-diagnostics.txt"
                    panel.allowedContentTypes = [.plainText]
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { try text.write(to: url, atomically: true, encoding: .utf8); dismiss() }
                    catch { self.error = "저장 위치와 쓰기 권한을 확인하세요." }
                }.disabled(!checks && !history && !performance)
            }
        }.padding(22).frame(width: 510, height: 480)
    }
}
