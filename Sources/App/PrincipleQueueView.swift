import SwiftUI

struct PrincipleQueueView: View {
    @Binding var queue: PrincipleQueue
    let study: PrincipleStudy
    let select: (UUID) -> Void

    var body: some View {
        let events = queue.items.reversed().filter { $0.projectID == study.projectID }
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            Form {
                PrincipleQueueAuthorization(queue: $queue, study: study, now: clock.date)
                    .id(study.key)
                Section("이 프로젝트의 재검토 이력 · 최신순") {
                    if events.isEmpty {
                        Text("근거가 바뀌거나 실험 결과가 기록되면 이곳에서 확인할 수 있습니다.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(events) { item in
                        event(item, at: clock.date)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    private func event(_ item: PrincipleQueue.Item, at date: Date) -> some View {
        let status = item.status(at: date)
        return VStack(alignment: .leading, spacing: 6) {
            Text(item.change.rawValue).font(.headline)
            Text("원리 \(item.studyID.uuidString.prefix(8)) · v\(item.version) · \(item.at.formatted())")
                .font(.caption).foregroundStyle(.secondary)
            if item.resultTask == nil {
                Text("실패 사례 \(item.previousFailures) → \(item.failures)건 · 기존 결론과 연결 작업은 변경되지 않았습니다.")
            }
            if !item.taskIDs.isEmpty {
                Text("연결 작업: " + item.taskIDs.map { String($0.uuidString.prefix(8)) }.joined(separator: ", "))
                    .font(.caption).textSelection(.enabled)
            }
            HStack {
                Text(status.rawValue).fontWeight(.medium)
                Spacer()
                if status == .manual || status == .proposed {
                    Button("보류") { queue.decide(item.id, projectID: study.projectID, decision: .held, at: .now) }
                    if status == .proposed {
                        Button("제안 취소") { queue.decide(item.id, projectID: study.projectID, decision: .cancelled, at: .now) }
                    }
                }
                Button("현재 판본 열기") {
                    queue.decide(item.id, projectID: study.projectID, decision: .opened, at: .now)
                    select(item.studyID)
                }
            }
            .buttonStyle(.bordered)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PrincipleQueueAuthorization: View {
    @Binding var queue: PrincipleQueue
    let study: PrincipleStudy
    let now: Date
    @ViewState private var limit = 2
    @ViewState private var expires = Date.now.addingTimeInterval(7 * 86400)
    @ViewState private var rejected = false

    var body: some View {
        Section("원리 \(study.id.uuidString.prefix(8)) · v\(study.version) · 이 Mac에서만") {
            Text("마루는 같은 목표·제약·가설에서 새 근거나 실험 기각이 있을 때만 재검토를 제안합니다. 하루의 형식·해시 비교는 내용 검증이 아닙니다. 모델 호출, 승인, 작업 생성·재개는 하지 않습니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let grant = queue.grant(for: study)
            if let grant {
                LabeledContent(status(grant)) {
                    Text("\(grant.used)/\(grant.limit)회 · \(grant.expires.formatted()) 만료")
                }
                HStack {
                    if grant.expires > now && grant.used < grant.limit {
                        Button(grant.paused ? "새 제안 다시 받기" : "일시 정지") {
                            queue.pause(study, paused: !grant.paused, at: .now)
                        }
                    }
                    Button("승인 철회", role: .destructive) { queue.cancel(study) }
                }
                .buttonStyle(.bordered)
            }
            if grant == nil || grant.map({ $0.expires <= now || $0.used >= $0.limit }) == true {
                if let obstacle = queue.obstacle(study) {
                    Text("수동 검토 · " + obstacle).foregroundStyle(.secondary)
                } else {
                    Stepper("승인당 최대 \(limit)회", value: $limit, in: 1...10)
                    DatePicker("제안 기한", selection: $expires, displayedComponents: [.date, .hourAndMinute])
                    Button("이 원리의 재검토 제안만 허용") {
                        rejected = !queue.authorize(study, expires: expires, limit: limit, at: .now)
                    }
                    .disabled(expires <= now)
                    if rejected { Text("현재 판본과 제안 기한을 다시 확인하세요.").foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func status(_ grant: PrincipleQueue.Grant) -> String {
        if grant.expires <= now { return "기한 만료" }
        if grant.used >= grant.limit { return "제안 한도 소진" }
        return grant.paused ? "일시 정지" : "새 제안 허용 중"
    }
}
