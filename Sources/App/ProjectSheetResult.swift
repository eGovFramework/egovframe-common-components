import SwiftUI

func sheetTime(_ stamp: String) -> String {
    let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    guard let date = try? format.parse(stamp) else { return stamp }
    return date.formatted(date: .abbreviated, time: .standard)
}

extension SheetRun {
    var sheetTitle: String {
        switch phase {
        case "reserved": return "실행 예약됨"
        case "starting": return "시작 확인 중"
        case "running": return "실행 중"
        case "stopping": return "중단 확인 중"
        case "finished":
            switch outcome {
            case "passed": return "통과"
            case "failed": return "실패"
            case "unverified": return "검증 안 됨"
            case "stopped": return "중단됨"
            case "timedOut": return "시간 초과"
            case nil: return "실행하지 않음"
            default: return "결과 미확인"
            }
        default: return "종료 미확인"
        }
    }

    var sheetReason: String {
        switch reasonCode {
        case "NO_TESTS": return "실행된 테스트가 없습니다. 시험 위치와 파일 이름 규칙을 확인하세요."
        case "ALL_SKIPPED": return "모든 시험을 건너뛰었습니다. 건너뜀 조건을 확인하세요."
        case "USER_STOPPED", "DEADLINE_STOPPED": return "종료를 확인했습니다. 명령이 변경한 파일은 남아 있을 수 있습니다."
        case "TARGET_CHANGED": return "검토한 파일이나 도구가 변경되었습니다. 다시 확인하세요."
        case "APPROVAL_EXPIRED": return "검토 기한이 지났습니다. 준비부터 다시 확인하세요."
        case "CANCELLED_BEFORE_START": return "시작 전에 취소했습니다."
        case "SPAWN_FAILED", "RESERVATION_REVOKED", "ACCESS_DENIED": return "명령을 시작할 수 없었습니다. 대상과 권한을 다시 확인하세요."
        case "CANCEL_REQUESTED", "DEADLINE_REACHED": return "종료를 요청했습니다. 남은 작업을 확인하고 있습니다."
        case "TERMINATION_UNCERTAIN", "START_UNCERTAIN": return "아직 실행 중일 수 있습니다. 종료를 확인하기 전에는 새 명령을 시작하지 않습니다."
        case "TEST_FAILED": return "선택한 범위에서 실패가 확인됐습니다. 실패 건수와 전체 집계 여부를 따로 확인하세요."
        case "NONZERO_EXIT": return "명령이 비정상 종료했습니다. 시험의 최종 집계는 없을 수 있습니다."
        case "SCOPE_INCOMPLETE": return "선택한 범위를 끝까지 확인하지 못했습니다."
        case "EVIDENCE_CONFLICT": return "실행 기록과 최종 집계가 일치하지 않습니다."
        case "FINAL_MISSING", "EXIT_UNKNOWN": return "종료는 확인했지만 판정 근거가 부족합니다. 종료 코드만으로는 통과를 판단할 수 없습니다."
        default:
            if outcome == "passed" { return "이번에 실행한 범위의 결과입니다. 다른 모듈과 건너뛴 시험은 포함하지 않습니다." }
            return terminationConfirmed ? "기록의 근거를 확인하세요." : "창을 닫아도 실행은 계속됩니다. 중단은 별도로 요청하세요."
        }
    }
}

struct ProjectSheetResult: View {
    @ObservedObject var model: ProjectSheetModel
    let run: SheetRun
    var historical = false

    private var tone: Color {
        if historical { return .secondary }
        if run.outcome == "passed" { return .teal }
        if run.outcome == "failed" { return .red }
        return run.outcome == nil ? .secondary : .orange
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if !run.terminationConfirmed && run.phase != "unresolved" { ProgressView().controlSize(.small) }
                Text(run.sheetTitle).font(.title.bold()).foregroundStyle(tone).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(historical ? "이전 결과" : model.currentRun == nil ? "별도 실행 · 현재 선택과 무관" : run.terminationConfirmed ? "실행 기록" : "진행 중인 작업")
                    .foregroundStyle(.secondary)
            }
            if !historical, let target = model.runTarget, target.matches(run) {
                Text(verbatim: target.folder).font(.body.monospaced()).textSelection(.enabled)
            } else if !historical {
                Text("복구한 실행 · 현재 선택과 별개입니다. 모듈 ID: \(run.moduleId)")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text(run.sheetReason).fixedSize(horizontal: false, vertical: true)
            if run.terminationConfirmed && run.outcome != nil {
                Divider()
                HStack {
                    count("통과", run.counts?.passed)
                    count("실패", run.counts?.failed)
                    count("건너뜀", run.counts?.skipped)
                }
                Divider()
            }
            if let started = run.startedAt { Text("시작  " + sheetTime(started)).font(.callout).foregroundStyle(.secondary) }
            if let ended = run.finishedAt { Text("종료  " + sheetTime(ended)).font(.callout).foregroundStyle(.secondary) }
            DisclosureGroup("실행 근거 보기") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("시험 범위: 선택한 모듈의 test*.py, *_test.py · unittest")
                    Text("전체 범위 완료: " + (run.scopeComplete ? "확인" : "미확인"))
                    Text("명령 종료 코드: " + (run.exitCode.map(String.init) ?? "미확인"))
                    Text("실행 ID: " + run.runId)
                    Text("실행 판본: " + run.targetRevision)
                }.font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            if !run.terminationConfirmed {
                HStack {
                    if run.phase != "stopping" && run.phase != "unresolved" {
                        Button("중단 요청", systemImage: "stop.fill", role: .destructive) { model.refreshStatus(cancel: true) }
                            .disabled(model.cancelling)
                    }
                    Button("상태 다시 확인") { model.refreshStatus() }.disabled(model.cancelling || model.reconciling)
                }.controlSize(.large)
            } else if !historical && model.currentRun != nil {
                Button("다시 확인", systemImage: "arrow.clockwise") { model.prepare() }.controlSize(.large)
            }
        }
    }

    private func count(_ label: String, _ value: Int?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).foregroundStyle(.secondary)
            Text(value.map { "\($0)건" } ?? "미확인").font(.title2.bold()).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}
