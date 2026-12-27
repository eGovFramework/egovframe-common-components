import SwiftUI

struct ProjectSheet: View {
    @ObservedObject var model: ProjectSheetModel
    @ViewState private var query = ""
    @ViewState private var picked: SheetCandidate?
    @FocusState private var cancelFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if let error = model.statusError {
                    panel {
                        badge("실행 상태 미확인", "exclamationmark.triangle", .orange)
                        Text(error).textSelection(.enabled)
                        Text("종료 여부를 확인하기 전에는 다른 실행을 시작하지 않습니다.")
                        Button("상태 다시 확인") { model.refreshStatus() }.disabled(model.reconciling)
                    }
                } else if model.submitting {
                    progress("승인한 명령의 시작 여부를 확인하고 있습니다.")
                } else if let run = model.run {
                    panel { ProjectSheetResult(model: model, run: run).id(run.runId) }
                } else if model.reconciling {
                    progress("이전 실행 확인 중…")
                }
                if model.scanning {
                    panel {
                        progress("폴더와 모듈 확인 중…")
                        Button("확인 취소") { model.discardReview() }.keyboardShortcut(.cancelAction)
                    }
                } else if let choices = model.choices {
                    panel { candidates(choices) }
                } else if case .error = model.step {
                    panel { content }
                } else if !model.submitting && model.currentRun == nil {
                    panel { content }
                }
                if let prior = model.previous {
                    DisclosureGroup("이전 결과 · 현재 판단에 사용하지 않음") {
                        ProjectSheetResult(model: model, run: prior, historical: true).padding(.top, 12)
                    }.id(prior.runId)
                }
                if !model.bookmarks.isEmpty {
                    DisclosureGroup("기억한 프로젝트 · \(model.bookmarks.count)개") {
                        ForEach(model.bookmarks) { item in
                            HStack {
                                Text(verbatim: item.folder).font(.body.monospaced()).textSelection(.enabled)
                                Spacer()
                                Button("열기") { model.inventory(item.projectPath, reopening: item) }
                                Button("잊기") { model.forget(item) }
                            }.padding(.top, 10).disabled(model.submitting)
                        }
                    }
                }
                Text("선택한 위치는 직접 기억한 경우에만 30일 동안 보관합니다. 실행 기록에는 경로와 원시 출력을 저장하지 않습니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 840, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(32)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 560, minHeight: 460)
        .tint(.teal)
        .focusedSceneValue(\.projectSheet, model)
        .onAppear { model.appear() }
        .onDisappear { model.disappear() }
        .onChange(of: model.scanning) { _, scanning in
            if scanning { picked = nil; query = "" }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("이 Mac  /  Python 3  /  unittest", systemImage: "desktopcomputer")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if model.selection != nil || model.choices != nil || model.run != nil || model.scanning {
                    openButton
                }
            }
            if let item = model.selection {
                Text(verbatim: item.title + " 테스트").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if let branch = item.branch {
                    Label(branch, systemImage: "arrow.triangle.branch").font(.callout)
                }
                Text(verbatim: item.folder).font(.body.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                if !model.bookmarks.contains(where: { $0.moduleId == item.moduleId }) {
                    Button("이 위치 기억하기", systemImage: "bookmark") { model.remember(item) }.buttonStyle(.link)
                }
            }
        }
    }

    private var openButton: some View {
        Button("프로젝트 열기…", systemImage: "folder") { model.chooseFolder() }
            .controlSize(.large).disabled(model.submitting).help("프로젝트 폴더 열기 (⌘O)")
    }

    private func panel<Content: View>(@ViewBuilder _ body: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 17, content: body)
            .padding(26).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))
    }

    private func badge(_ title: String, _ symbol: String, _ color: Color) -> some View {
        Label(title, systemImage: symbol).font(.headline).foregroundStyle(color)
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 12) { ProgressView().controlSize(.small); Text(text) }
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .idle:
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 16) {
                    if model.selection == nil {
                        Text("어느 프로젝트를 확인할까요?").font(.title.bold())
                        Text("폴더를 고르면 그 안에서 테스트할 모듈을 찾습니다. 승인하기 전에는 프로젝트 코드를 실행하지 않습니다.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        openButton.buttonStyle(.borderedProminent)
                    } else {
                        badge("미확인", "clock", .secondary)
                        Text("테스트를 실행할 수 있을까요?").font(.title.bold())
                        Text("필요한 도구와 시험 범위를 읽습니다. 프로젝트 코드는 실행하지 않습니다.").foregroundStyle(.secondary)
                        Button("준비 확인", systemImage: "magnifyingglass") { model.prepare() }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "folder").resizable().scaledToFit()
                    .symbolRenderingMode(.hierarchical).foregroundStyle(.teal)
                    .frame(width: 104, height: 100).accessibilityHidden(true)
            }.padding(.vertical, 18)
        case .checking, .planning:
            progress("현재 폴더와 시험 범위를 확인하고 있습니다.")
            Button("확인 취소") { model.discardReview() }.keyboardShortcut(.cancelAction)
        case .checked(let report):
            prepared(report)
        case .review(let plan):
            review(plan)
        case .error(let text):
            badge("확인 필요", "exclamationmark.triangle", .orange)
            Text(text).font(.title3).textSelection(.enabled)
            if model.selection != nil { Button("다시 확인") { model.prepare() } }
            else if model.run == nil { openButton }
        }
    }

    @ViewBuilder private func candidates(_ report: SheetInventory) -> some View {
        let visible = report.candidates.filter {
            query.isEmpty || $0.folder.localizedCaseInsensitiveContains(query) || $0.branch?.localizedCaseInsensitiveContains(query) == true
        }
        Text("테스트할 모듈을 선택하세요").font(.title2.bold())
        if !report.complete || !report.issues.isEmpty {
            Label("확인하지 못한 범위가 있습니다. 원하는 폴더가 없다면 더 좁은 범위를 직접 여세요.", systemImage: "exclamationmark.triangle")
        }
        TextField("이름·경로·브랜치로 찾기", text: $query).textFieldStyle(.roundedBorder)
        if visible.isEmpty {
            Text(query.isEmpty ? "선택할 수 있는 모듈이 없습니다." : "일치하는 모듈이 없습니다.")
        } else {
            List(visible, id: \.self, selection: $picked) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(verbatim: item.title).font(.headline)
                        if let branch = item.branch { Label(branch, systemImage: "arrow.triangle.branch").font(.callout) }
                    }
                    Text(verbatim: item.folder).font(.body.monospaced()).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 5).tag(item)
            }.listStyle(.inset).frame(height: min(290, max(100, CGFloat(visible.count) * 65)))
        }
        HStack {
            Button("취소") { model.discardReview() }.keyboardShortcut(.cancelAction)
            Spacer()
            Button("이 대상 선택") {
                if let picked, visible.contains(picked) { model.choose(picked) }
            }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                .disabled(picked.map { !visible.contains($0) } ?? true)
        }.controlSize(.large)
    }

    @ViewBuilder private func prepared(_ report: SheetPreparation) -> some View {
        let ready = report.readiness == "ready"
        HStack {
            badge(ready ? "준비됨" : report.readiness == "blocked" ? "준비 불가" : "확인 실패",
                  ready ? "doc.text.magnifyingglass" : "exclamationmark.triangle", ready ? .secondary : .orange)
            Spacer()
            Text(sheetTime(report.observedAt) + " 확인 · 읽기 전용").font(.callout).foregroundStyle(.secondary)
        }
        Text(ready ? "명령을 검토할 수 있습니다. 아직 실행하지 않았습니다." : "필수 조건과 확인하지 못한 항목을 살펴보세요.").font(.title2.bold())
        ForEach(report.checks.indices, id: \.self) { index in
            let check = report.checks[index]
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Label(check.sheetLabel, systemImage: check.state == "met" ? "checkmark.circle" : "exclamationmark.circle")
                    .frame(width: 128, alignment: .leading)
                Text(check.sheetDescription)
                Spacer(minLength: 6)
                Text(verbatim: check.source).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        HStack(spacing: 16) {
            if ready {
                Button("실행 내용 보기", systemImage: "arrow.right.circle") { model.review() }
                    .buttonStyle(.borderedProminent).disabled(model.occupied)
            }
            Button("다시 확인") { model.prepare() }
        }.controlSize(.large)
    }

    @ViewBuilder private func review(_ plan: SheetPlan) -> some View {
        badge("실행 검토 · 미실행", "lock", .secondary)
        Text("이 명령 하나를 실행할까요?").font(.title.bold())
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 11) {
            row("작업 폴더", plan.cwd)
            row("실행 파일", plan.argv.first ?? "미확인")
            row("인수 · 순서대로", plan.argv.dropFirst().map { String(reflecting: $0) }.joined(separator: "  "))
            row("시험 범위", plan.scope.patterns.joined(separator: ", "))
            row("근거", "모듈 선언 · Python 3 · unittest")
            row("사전 작업", "없음 · 검토 유효 시간 \(plan.approvalTtlSeconds)초 · 실행 한도 \(plan.timeoutSeconds)초")
        }.textSelection(.enabled)
        VStack(alignment: .leading, spacing: 6) {
            Label("내 계정으로 프로젝트 코드를 실행합니다.", systemImage: "exclamationmark.triangle").font(.headline)
            Text("파일을 바꾸거나 네트워크에 접속할 수 있습니다. 신뢰하지 않는 폴더라면 취소하세요.")
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        HStack(spacing: 14) {
            Spacer()
            Button("취소") { model.discardReview() }.keyboardShortcut(.cancelAction).focused($cancelFocused)
            Button("이 명령 한 번 실행", systemImage: "play.fill") { model.approve(plan.planId) }
                .buttonStyle(.borderedProminent).disabled(model.occupied)
                .onKeyPress(.return) { .handled }
                .accessibilityHint("선택한 모듈의 테스트를 실제로 실행합니다.")
        }.controlSize(.large).onAppear { cancelFocused = true }
    }

    private func row(_ key: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(key).foregroundStyle(.secondary).fixedSize()
            Text(verbatim: value).font(.body.monospaced()).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension SheetCheck {
    var sheetLabel: String {
        switch key {
        case "identity": return "폴더 식별"
        case "scope": return "모듈 범위"
        case "declaration": return "프로젝트 선언"
        case "runtime": return "Python 3"
        default: return "시험 범위"
        }
    }
    var sheetDescription: String {
        if state == "met" { return "충족" }
        switch reasonCode {
        case "ACCESS_DENIED": return "읽기 권한이 없어 미확인"
        case "SCAN_INCOMPLETE": return "읽지 못한 항목이 있습니다. 범위를 좁혀 보세요."
        case "INVALID_DECLARATION": return "선언 형식을 확인하세요."
        case "RUNTIME_MISSING": return "실행 파일을 찾지 못했습니다."
        case "RUNTIME_MISMATCH": return "필요한 버전과 다릅니다."
        case "UNSUPPORTED_SCOPE": return "지원하지 않는 범위입니다."
        default: return state == "missing" ? "필수 조건 누락" : "확인할 수 없습니다."
        }
    }
}
