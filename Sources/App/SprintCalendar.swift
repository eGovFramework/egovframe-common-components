import SwiftUI
import EventKit
import UniformTypeIdentifiers

struct SprintCalendarLink: Codable, Equatable, Identifiable {
    var id = UUID()
    let blockID: UUID
    let version: Int
    let reminder: Bool
    let calendar: String
    var itemID: String?
    var modified: Date?
}

enum SprintICS {
    static func document(block: SprintBlock, title: String, stamped: Date = Date()) -> String {
        let clock = DateFormatter()
        clock.locale = Locale(identifier:"en_US_POSIX")
        clock.timeZone = TimeZone(secondsFromGMT:0)
        clock.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let name = title.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:",",with:"\\,")
            .replacingOccurrences(of:";",with:"\\;").components(separatedBy:.newlines).joined(separator:"\\n")
        let lines = ["BEGIN:VCALENDAR","VERSION:2.0","PRODID:-//MARU//WorkBench//KO","BEGIN:VEVENT",
                     "UID:\(block.id.uuidString)@local.maru.workbench","SEQUENCE:\(block.version)","DTSTAMP:"+clock.string(from:stamped),
                     "DTSTART:"+clock.string(from:block.start),"DTEND:"+clock.string(from:block.end),"SUMMARY:"+name,
                     "END:VEVENT","END:VCALENDAR"]
        var result = ""
        for line in lines {
            var count = 0
            for scalar in line.unicodeScalars {
                if count + scalar.utf8.count > 75 { result += "\r\n "; count = 1 }
                result.unicodeScalars.append(scalar)
                count += scalar.utf8.count
            }
            result += "\r\n"
        }
        return result
    }
}

private struct CalendarApproval: Identifiable {
    let id = UUID()
    let block: SprintBlock
    let name: String
    let calendar: EKCalendar
    let reminder: Bool
    let existing: SprintCalendarLink?
}

@MainActor struct SprintCalendarPanel: View {
    @ObservedObject var store: SprintStore
    @ViewState private var events = EKEventStore()
    @ViewState private var selected: UUID?
    @ViewState private var calendarID = ""
    @ViewState private var calendars: [EKCalendar] = []
    @ViewState private var reminder = false
    @ViewState private var includeName = false
    @ViewState private var message = ""
    @ViewState private var approval: CalendarApproval?
    private var valid: [SprintBlock] { store.data.blocks.filter { !["취소","건너뜀","완료"].contains($0.status) }.sorted { $0.start < $1.start } }
    private func title(_ block: SprintBlock) -> String {
        if includeName, let task = store.data.tasks.first(where: { $0.id == block.taskID }) { return task.title }
        return "스프린트 작업"
    }
    var body: some View {
        Section("시간 블록 보내기") {
            if valid.isEmpty { WBNotice("스프린트 → 일정과 작업에서 먼저 시간을 예약하세요.",symbol:"calendar") }
            else {
                Picker("예약",selection:$selected) {
                    Text("선택하세요").tag(UUID?.none)
                    ForEach(valid) { block in
                        let name = store.data.tasks.first(where: { $0.id == block.taskID })?.title ?? ""
                        Text(block.start.formatted()+" · "+name).tag(Optional(block.id))
                    }
                }
                Toggle("작업 제목 포함",isOn:$includeName)
                if let block = valid.first(where: { $0.id == selected }) {
                    LabeledContent("전달할 제목",value:title(block))
                    LabeledContent("일정",value:block.start.formatted()+" – "+block.end.formatted())
                    Button("캘린더 파일 저장…",systemImage:"square.and.arrow.up") { export(block) }
                    controls(block)
                }
            }
            if !message.isEmpty { Text(verbatim:message).font(.callout).textSelection(.enabled) }
        }.onChange(of:selected) { _,_ in message = "" }
        .confirmationDialog("선택한 목록에 반영할까요?",isPresented:Binding(get:{ approval != nil },set:{ if !$0 { approval = nil } }),presenting:approval) { item in
            Button(item.existing == nil ? "추가" : "기존 항목 수정") { publish(item) }
        } message: { item in
            Text("\(item.calendar.source.title) / \(item.calendar.title) · \(item.name)\n\(item.block.start.formatted())\n공유 목록이면 다른 사람에게 보일 수 있습니다. 스프린트에서 취소해도 외부 항목은 자동 삭제되지 않습니다.")
        }
        if !store.data.calendarLinks.isEmpty {
            Section("연결 기록") {
                ForEach(store.data.calendarLinks) { link in
                    HStack {
                        let block = store.data.blocks.first { $0.id == link.blockID }
                        Text((link.reminder ? "미리 알림" : "일정")+" · "+(block?.start.formatted() ?? "로컬 예약 없음"))
                        Spacer()
                        Text(link.itemID == nil ? "발행 결과 확인 필요" : block?.version == link.version ? "등록됨" : "변경됨").foregroundStyle(.secondary)
                        Menu("관리") {
                            Button("외부 항목을 확인하고 로컬 연결만 해제") {
                                store.update { $0.calendarLinks.removeAll { $0.id == link.id } }
                            }
                        }.fixedSize()
                    }
                }
            }
        }
    }
    @ViewBuilder private func controls(_ block: SprintBlock) -> some View {
        Picker("Apple 앱",selection:$reminder) {
            Text("캘린더").tag(false); Text("미리 알림").tag(true)
        }.pickerStyle(.segmented).onChange(of:reminder) { _,_ in calendars = []; calendarID = ""; message = "" }
        HStack {
            if !reminder { Button("기본 캘린더에 쓰기 허용…") { access(full:false) } }
            Button(reminder ? "미리 알림 목록 선택 권한…" : "캘린더 선택·충돌 확인 권한…") { access(full:true) }
        }
        if !calendars.isEmpty {
            Picker("대상",selection:$calendarID) {
                ForEach(calendars,id:\.calendarIdentifier) { item in Text(item.source.title+" · "+item.title).tag(item.calendarIdentifier) }
            }
            if let target = calendars.first(where: { $0.calendarIdentifier == calendarID }) {
                if !reminder && EKEventStore.authorizationStatus(for:.event) == .fullAccess {
                    Button("선택한 캘린더의 겹치는 시간 확인") {
                        let predicate = events.predicateForEvents(withStart:block.start,end:block.end,calendars:[target])
                        let overlaps = events.events(matching:predicate).filter { $0.availability != .free }
                        message = "겹치는 일정 \(overlaps.count)개 · 제목은 가져오지 않습니다."
                    }
                }
                let link = store.data.calendarLinks.first { $0.blockID == block.id && $0.reminder == reminder }
                Button(link == nil ? "등록 내용 검토…" : "변경 내용 검토…") {
                    approval = CalendarApproval(block:block,name:title(block),calendar:target,reminder:reminder,existing:link)
                }.disabled(link != nil && (link?.itemID == nil || link?.version == block.version || link?.calendar != calendarID))
            }
        }
    }
    private func export(_ block: SprintBlock) {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Sprint.ics"
        if let type = UTType(filenameExtension:"ics") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try SprintICS.document(block:block,title:title(block)).write(to:url,atomically:true,encoding:.utf8); message = "캘린더 파일을 저장했습니다." }
        catch { message = error.localizedDescription }
    }
    private func access(full: Bool) {
        let wantsReminders = reminder
        Task {
            do {
                let ok: Bool
                if wantsReminders { ok = try await events.requestFullAccessToReminders() }
                else if full { ok = try await events.requestFullAccessToEvents() }
                else { ok = try await events.requestWriteOnlyAccessToEvents() }
                guard wantsReminders == reminder else { return }
                guard ok else { throw SprintIssue("시스템 설정 → 개인정보 보호 및 보안에서 해당 권한을 확인하세요.") }
                calendars = full ? events.calendars(for:reminder ? .reminder : .event).filter(\.allowsContentModifications) : [events.defaultCalendarForNewEvents].compactMap { $0 }
                calendarID = calendars.first?.calendarIdentifier ?? ""
                message = calendars.isEmpty ? "등록 가능한 목록이 없습니다." : ""
            } catch { message = error.localizedDescription }
        }
    }
    private func publish(_ item: CalendarApproval) {
        do {
            let block = item.block
            let object: EKCalendarItem
            if let prior = item.existing {
                guard let id = prior.itemID, let current = events.calendarItem(withIdentifier:id), current.calendar.calendarIdentifier == prior.calendar,
                      current.lastModifiedDate == prior.modified, !current.hasRecurrenceRules, !current.hasAttendees else {
                    throw SprintIssue("권한 또는 외부 항목이 변경되었습니다. 캘린더에서 원본을 확인하세요.")
                }
                object = current
            } else if item.reminder { object = EKReminder(eventStore:events) }
            else { object = EKEvent(eventStore:events) }
            var link = SprintCalendarLink(blockID:block.id,version:block.version,reminder:item.reminder,calendar:item.calendar.calendarIdentifier)
            guard store.update({ data in
                guard data.blocks.contains(block), data.calendarLinks.first(where: { $0.blockID == block.id && $0.reminder == item.reminder }) == item.existing else { throw SprintIssue("예약이 변경됐습니다. 다시 검토하세요.") }
                data.calendarLinks.removeAll { $0.id == item.existing?.id }; data.calendarLinks.append(link)
            }) else { return }
            object.title = item.name; object.calendar = item.calendar
            if let event = object as? EKEvent {
                event.startDate = block.start; event.endDate = block.end; event.timeZone = TimeZone(identifier:block.zone)
                try events.save(event,span:.thisEvent)
            } else if let task = object as? EKReminder {
                var calendar = Calendar.current; calendar.timeZone = TimeZone(identifier:block.zone) ?? .current
                task.dueDateComponents = calendar.dateComponents([.year,.month,.day,.hour,.minute,.timeZone],from:block.start)
                try events.save(task,commit:true)
            }
            link.itemID = object.calendarItemIdentifier; link.modified = object.lastModifiedDate
            if store.update({ data in
                guard let i = data.calendarLinks.firstIndex(where: { $0.id == link.id }) else { throw SprintIssue("외부 반영 결과를 확인하세요.") }
                data.calendarLinks[i] = link
            }) { message = "선택한 목록에 반영했습니다." }
        } catch { message = error.localizedDescription }
    }
}
