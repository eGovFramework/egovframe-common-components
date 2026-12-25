import SwiftUI

struct InstallComparison {
    var missing = [String]()
    var changed = [String]()
    var added = [String]()
    var unknown = [String]()
}

extension InstallPlan {
    func comparison(with saved: Selection) -> InstallComparison {
        let current = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let missing = Set(saved.missing)
        let skipped = Set(saved.skipped)
        var result = InstallComparison()
        // A legacy list without version evidence can establish absence, not equality.
        for id in saved.packages ?? (saved.missing + saved.skipped) {
            guard let row = current[id], !skipped.contains(id) else {
                result.unknown.append(id)
                continue
            }
            if missing.contains(id), row.install, row.presence == "missing" {
                result.missing.append(id)
            } else if row.presence == "installed", let before = saved.versions?[id], let now = row.version {
                if before != now { result.changed.append(id) }
            } else {
                result.unknown.append(id)
            }
        }
        if let packages = saved.packages {
            let baseline = Set(packages)
            for row in rows where row.remove && !baseline.contains(row.id) {
                if row.presence == "installed" { result.added.append(row.id) }
                else { result.unknown.append(row.id) }
            }
        }
        return result
    }
}

struct OperationReview: Identifiable {
    let id = UUID()
    let title, details: String
    let args: [String]
    let blocked: Bool
    var replacesApp: Bool { ["deploy", "rollback", "retire"].contains(args.first ?? "") }
}

struct OperationApproval: View {
    @ObservedObject var ops: Operations
    let item: OperationReview
    @ViewState private var saved = false
    @ViewState private var blocker: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("이 Mac · \(item.title)").font(.headline)
            Divider()
            ScrollView {
                Text(verbatim: item.details).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if ops.busy {
                ProgressView("변경 중입니다. 앱을 종료하지 마세요.")
            } else if item.blocked {
                SecurityWarning("사전 점검을 통과하지 못했습니다. 문제를 해결한 뒤 다시 확인하세요.")
            } else if item.replacesApp {
                if let blocker {
                    SecurityWarning(blocker)
                    Button("작업 및 저장 상태 다시 확인") { checkBlocker() }
                }
                Toggle("편집 중이던 내용을 모두 저장했으며 앱을 종료해도 됩니다.", isOn: $saved)
                    .disabled(blocker != nil)
            }
            Divider()
            HStack {
                Button(item.blocked ? "닫기" : "취소") { ops.review = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if !item.blocked {
                    Button("승인하고 \(item.title)") {
                        if item.replacesApp { checkBlocker() }
                        if blocker == nil { ops.proceed(item) }
                    }.buttonStyle(.borderedProminent).disabled(item.replacesApp && (!saved || blocker != nil))
                }
            }.disabled(ops.busy)
        }
        .padding(20).frame(minWidth: 480, idealWidth: 580, minHeight: 360, idealHeight: 460)
        .interactiveDismissDisabled(ops.busy)
        .onAppear { if item.replacesApp { checkBlocker() } }
        .onReceive(NotificationCenter.default.publisher(for: PerformanceMonitor.changed).receive(on: RunLoop.main)) { _ in
            if item.replacesApp && !ops.busy { checkBlocker() }
        }
    }

    private func checkBlocker() {
        blocker = ops.replacementBlocker
        if blocker != nil { saved = false }
    }
}
