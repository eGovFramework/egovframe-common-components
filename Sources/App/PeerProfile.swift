import SwiftUI

extension PeerProfile {
    static let colors = ["indigo", "blue", "teal", "green", "orange", "pink", "purple", "gray"]
    static let icons = ["desktopcomputer", "laptopcomputer", "macmini", "macstudio", "server.rack", "cpu", "externaldrive", "network"]
    static func tint(_ key: String) -> Color {
        switch key {
        case "blue": return .blue
        case "teal": return .teal
        case "green": return .green
        case "orange": return .orange
        case "pink": return .pink
        case "purple": return .purple
        case "gray": return .gray
        default: return .indigo
        }
    }
    func checked() throws -> Self {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 60,
              tags.count <= 24, tags.allSatisfy({ !$0.isEmpty && $0.count <= 30 }), memo.count <= 1000,
              Self.colors.contains(color), Self.icons.contains(icon),
              ([name,memo]+tags).allSatisfy({ !PeerMerge.sensitive($0) }),
              ([name]+tags).allSatisfy({ $0.rangeOfCharacter(from:.controlCharacters) == nil }) else {
            throw SprintIssue("이름·태그 길이와 민감한 정보가 포함되어 있는지 확인하세요.")
        }
        return self
    }
    func record() throws -> PeerRecord {
        func list(_ values: Set<String>) throws -> String {
            String(decoding: try JSONEncoder().encode(values.sorted()), as: UTF8.self)
        }
        _ = try checked()
        return try PeerRecord(id:id,kind:.device,scope:id,fields:["name":name,"category":category.rawValue,
            "roles": list(Set(roles.map(\.rawValue))), "tags": list(tags), "icon":icon,"color":color,"memo":memo])
    }
    static func decode(_ row: PeerRecord) throws -> Self {
        let f = row.fields
        guard row.kind == .device, row.id == row.scope, f.count == 7,
              let name = f["name"], let category = PeerCategory(rawValue:f["category"] ?? ""),
              let roles = f["roles"], let tags = f["tags"], let icon = f["icon"], let color = f["color"], let memo = f["memo"] else {
            throw SprintIssue("지원하지 않는 기기 정보입니다.")
        }
        let decoder = JSONDecoder()
        return try PeerProfile(id:row.id,name:name,category:category,roles:decoder.decode(Set<PeerRole>.self,from:Data(roles.utf8)),
                               tags:decoder.decode(Set<String>.self,from:Data(tags.utf8)),icon:icon,color:color,memo:memo).checked()
    }
}

struct PeerProfileEditor: View {
    @ViewState private var draft: PeerProfile
    @ViewState private var tag = ""
    @ViewState private var error = ""
    @Environment(\.dismiss) private var dismiss
    let save: (PeerProfile) throws -> Void
    init(profile: PeerProfile, save: @escaping (PeerProfile) throws -> Void) {
        _draft = ViewState(initialValue:profile); self.save = save
    }
    private func addTag() {
        let value = tag.trimmingCharacters(in:.whitespacesAndNewlines)
        if !value.isEmpty { draft.tags.insert(value); tag = "" }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Label("기기 정보",systemImage:draft.icon).font(.title2.bold()).foregroundStyle(PeerProfile.tint(draft.color))
            Form {
                Section("기기 식별") {
                    TextField("표시명",text:$draft.name)
                    Picker("유형",selection:$draft.category) {
                        ForEach(PeerCategory.allCases,id:\.self) { Text($0.rawValue) }
                    }.pickerStyle(.segmented)
                    Picker("아이콘",selection:$draft.icon) {
                        ForEach(PeerProfile.icons,id:\.self) { Image(systemName:$0) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Text("색상"); Spacer()
                        ForEach(PeerProfile.colors,id:\.self) { key in
                            Button { draft.color = key } label: {
                                Image(systemName:key == draft.color ? "checkmark.circle.fill" : "circle.fill")
                                    .font(.title2).foregroundStyle(PeerProfile.tint(key))
                            }.buttonStyle(.plain).accessibilityLabel(key)
                        }
                    }
                }
                Section("역할 · 권한을 부여하지 않습니다") {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:135),alignment:.leading)]) {
                        ForEach(PeerRole.allCases,id:\.self) { role in
                            Toggle(role.rawValue,isOn:Binding(get:{draft.roles.contains(role)},set:{ enabled in
                                if enabled {draft.roles.insert(role)} else {draft.roles.remove(role)}
                            })).toggleStyle(.checkbox)
                        }
                    }
                }
                Section("태그와 설명 · 기기 정보 공유 시 상대에게 표시됩니다") {
                    HStack { TextField("새 태그",text:$tag).onSubmit(addTag); Button("추가",action:addTag) }
                    ForEach(draft.tags.sorted(),id:\.self) { value in
                        HStack { Text(value); Spacer(); Button("제거") {draft.tags.remove(value)} }
                    }
                    TextField("설명",text:$draft.memo,axis:.vertical).lineLimit(2...4)
                }
            }.formStyle(.grouped)
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer(); Button("취소") {dismiss()}.keyboardShortcut(.cancelAction)
                Button("저장") {
                    do { addTag(); try save(draft.checked()); dismiss() } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width:575,height:550)
    }
}
