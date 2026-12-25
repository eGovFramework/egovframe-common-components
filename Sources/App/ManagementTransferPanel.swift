import SwiftUI
import UniformTypeIdentifiers

private typealias TransferPreference = ManagementTransfer.Preference

private struct TransferReview: Identifiable {
    let id = UUID()
    let plan: InstallPlan
    let local: [TransferPreference]
    let imported: ManagementTransfer?

    @MainActor init(plan: InstallPlan, imported: ManagementTransfer? = nil) {
        self.plan = plan
        self.imported = imported
        local = TransferPreference.Key.allCases.compactMap { key in
            TransferPreference(id: key, current: try? MacPreferencesSystem.shared.read(key.setting).get())
        }
    }
}

struct ManagementTransferPanel: View {
    @ObservedObject var ops: Operations
    let navigate: (Int) -> Void
    @ViewState private var review: TransferReview?
    @ViewState private var notice = ""
    @ViewState private var reading = false

    var body: some View {
        Section("새 Mac으로 구성 이전") {
            Text("현재 설치 프로필의 도구 이름·버전과 직접 선택한 Finder·Dock 설정만 저장합니다. 가져오기에서는 차이만 확인하며 자동으로 변경하지 않습니다.")
                .font(.callout).foregroundStyle(.secondary)
            if let plan = ops.plan, plan.profile == ops.profile, ops.error.isEmpty {
                HStack {
                    Button("내보낼 구성 검토…") {
                        notice = ""
                        review = TransferReview(plan: plan)
                    }
                    Button("가져와서 비교…") { open(plan) }
                    if reading { ProgressView().controlSize(.small) }
                }.disabled(ops.busy || plan.changing == true || reading)
            } else {
                Text("개발 환경에서 설치 목록을 먼저 확인하세요.")
                Button("개발 환경 열기") { navigate(10) }
            }
            if !notice.isEmpty { Text(notice) }
        }
        .sheet(item: $review) { item in
            TransferSheet(ops: ops, review: item, notice: $notice, navigate: navigate)
        }
    }

    private func open(_ plan: InstallPlan) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reading = true
        notice = ""
        Task {
            defer { reading = false }
            do {
                let document = try await Task.detached(priority: .utility) { try ManagementTransfer.read(url) }.value
                review = TransferReview(plan: plan, imported: document)
            } catch {
                notice = "이전 목록을 읽을 수 없습니다. WorkBench에서 내보낸 원본 JSON 파일(버전 1, 최대 64KB)을 선택하세요."
            }
        }
    }
}

private struct TransferSheet: View {
    @ObservedObject var ops: Operations
    let review: TransferReview
    @Binding var notice: String
    let navigate: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selected = Set<TransferPreference.Key>()
    @ViewState private var error = ""
    @ViewState private var saving = false

    private var current: Bool {
        !ops.busy && ops.error.isEmpty && ops.plan?.changing != true && ops.profile == review.plan.profile && ops.plan?.token == review.plan.token
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text(review.imported == nil ? "내보낼 구성 검토" : "이전 목록과 이 Mac 비교").font(.title2.bold())
            Form {
                if let document = review.imported { comparison(document) }
                else { exportReview }
            }.formStyle(.grouped)
            if !current { Text("설치 목록이 변경되었거나 확인 중입니다. 닫고 다시 검토하세요.") }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding().frame(minWidth: 460, idealWidth: 580, minHeight: 380, idealHeight: 540)
            .disabled(saving).interactiveDismissDisabled(saving)
    }

    @ViewBuilder private var exportReview: some View {
        let document = ManagementTransfer(rows: review.plan.rows, settings: review.local.filter { selected.contains($0.id) })
        Section("설치 확인된 도구 · \(document.tools.count)개") {
            ForEach(document.tools) { tool in LabeledContent(tool.id, value: tool.version ?? "버전 확인 불가") }
            Text("버전을 확인하지 못하면 이름만 저장합니다. 경로·계정·인증 정보·작업 내용은 포함하지 않습니다.").font(.callout)
        }
        Section("함께 저장할 설정") {
            ForEach(TransferPreference.Key.allCases, id: \.self) { key in
                if let item = review.local.first(where: { $0.id == key }) {
                    Toggle(key.setting.descriptor.title + " · " + item.value.label, isOn: Binding(get: {
                        selected.contains(key)
                    }, set: { include in
                        if include { selected.insert(key) } else { selected.remove(key) }
                    }))
                } else { LabeledContent(key.setting.descriptor.title, value: "확인 불가 · 제외") }
            }
        }
        Button("JSON 파일 저장…") { save(document) }
            .disabled(!current || (document.tools.isEmpty && document.settings.isEmpty))
    }

    @ViewBuilder private func comparison(_ document: ManagementTransfer) -> some View {
        let differences = document.compare(with: review.plan.rows)
        let missing = differences.filter { $0.state == .missing }.map(\.id)
        Section("도구 · 이전 목록 → 이 Mac") {
            ForEach(differences) { row in
                LabeledContent(row.id, value: "\(row.source ?? "—") → \(row.current ?? "—") · \(row.state.rawValue)")
            }
            Text("현재 프로필에서 설치할 수 있는 누락 도구만 선택합니다. 버전을 맞추거나 도구를 제거하지 않습니다. 실제 설치는 개발 환경에서 별도로 승인하세요.").font(.callout)
            if !missing.isEmpty {
                Button("누락 \(missing.count)개 선택하고 개발 환경 열기") {
                    guard current else { return }
                    ops.prepare(review.plan.profile, missing)
                    dismiss()
                    navigate(10)
                }.disabled(!current)
            }
        }
        if !document.settings.isEmpty {
            Section("설정 · 이전 목록 → 이 Mac") {
                ForEach(document.settings) { item in
                    let value = review.local.first { $0.id == item.id }?.value
                    let status = value == nil ? "확인 불가" : value == item.value ? "같음" : "다름"
                    LabeledContent(item.id.setting.descriptor.title, value: "\(item.value.label) → \(value?.label ?? "—") · \(status)")
                    Button(item.id.setting.descriptor.title + " 설정 열기") {
                        MacPreferencesStore.shared.focus(item.id.setting)
                        dismiss()
                        navigate(WorkPage.macPreferences.rawValue)
                    }
                }
            }
        }
    }

    private func save(_ document: ManagementTransfer) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "WorkBench-v1.json"
        guard panel.runModal() == .OK, let url = panel.url, current else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await Task.detached(priority: .utility) { try document.data().write(to: url, options: .atomic) }.value
                notice = "이전 목록을 저장했습니다. 도구 \(document.tools.count)개 · 설정 \(document.settings.count)개"
                dismiss()
            } catch { self.error = "목록을 저장하지 못했습니다. 저장 위치와 쓰기 권한을 확인하세요." }
        }
    }
}
