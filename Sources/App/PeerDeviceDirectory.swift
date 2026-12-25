import SwiftUI

struct PeerDeviceDirectory {
    enum Order: String, CaseIterable {
        case favorite = "즐겨찾기 우선", name = "이름순", connected = "최근 연결순", synced = "최근 동기화순"
    }
    enum Grouping: String, CaseIterable {
        case none = "그룹 없음", category = "기기 유형", role = "역할", tag = "태그"
    }
    enum Status: String, CaseIterable {
        case all = "모든 상태", connected = "연결됨", offline = "오프라인", paused = "일시 정지", favorite = "즐겨찾기"
    }
    struct Section: Identifiable {
        let id: String?
        var devices: [PeerDevice]
    }
    var query = ""
    var tag: String?
    var role: PeerRole?
    var status = Status.all
    var order = Order.favorite
    var group = Grouping.none

    func sections(_ devices: [PeerDevice], connected: Set<String>) -> [Section] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = devices.filter { device in
            if let tag, device.profile?.tags.contains(tag) != true { return false }
            if let role, device.profile?.roles.contains(role) != true { return false }
            switch status {
            case .connected where !connected.contains(device.id), .offline where connected.contains(device.id),
                 .paused where !device.paused, .favorite where !device.favorite: return false
            default: break
            }
            return words.allSatisfy { word in
                if device.name.localizedStandardContains(word) || device.id.localizedStandardContains(word) { return true }
                guard let profile = device.profile else { return false }
                return profile.name.localizedStandardContains(word) || profile.memo.localizedStandardContains(word)
                    || profile.category.rawValue.localizedStandardContains(word)
                    || profile.tags.contains { $0.localizedStandardContains(word) }
                    || profile.roles.contains { $0.rawValue.localizedStandardContains(word) }
            }
        }.sorted(by: precedes)
        if matches.isEmpty { return [] }
        if group == .none { return [Section(id: nil, devices: matches)] }
        // A multi-role Mac belongs to every matching group, not an arbitrary first role.
        var groups: [String: [PeerDevice]] = [:]
        var unclassified: [PeerDevice] = []
        for device in matches {
            guard let profile = device.profile else { unclassified.append(device); continue }
            switch group {
            case .none: break
            case .category: groups[profile.category.rawValue, default: []].append(device)
            case .role:
                if profile.roles.isEmpty { unclassified.append(device) }
                for role in profile.roles { groups[role.rawValue, default: []].append(device) }
            case .tag:
                if profile.tags.isEmpty { unclassified.append(device) }
                for tag in profile.tags { groups[tag, default: []].append(device) }
            }
        }
        var result = groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { Section(id: $0, devices: groups[$0] ?? []) }
        if !unclassified.isEmpty { result.append(Section(id: nil, devices: unclassified)) }
        return result
    }

    private func precedes(_ a: PeerDevice, _ b: PeerDevice) -> Bool {
        switch order {
        case .favorite where a.favorite != b.favorite: return a.favorite
        case .connected where a.lastConnected != b.lastConnected: return (a.lastConnected ?? .distantPast) > (b.lastConnected ?? .distantPast)
        case .synced where a.lastSync != b.lastSync: return (a.lastSync ?? .distantPast) > (b.lastSync ?? .distantPast)
        default:
            let comparison = a.name.localizedStandardCompare(b.name)
            return comparison == .orderedSame ? a.id < b.id : comparison == .orderedAscending
        }
    }
}

struct PeerDeviceFilters: View {
    @Binding var directory: PeerDeviceDirectory
    let tags: [String]

    var body: some View {
        VStack(spacing: 8) {
            TextField("이름, 태그, 유형, 역할, 메모 또는 기기 ID 검색", text: $directory.query)
                .textFieldStyle(.roundedBorder)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 12)], spacing: 8) {
                Picker("상태", selection: $directory.status) {
                    ForEach(PeerDeviceDirectory.Status.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("태그", selection: $directory.tag) {
                    Text("모두").tag(String?.none)
                    ForEach(tags, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
                }
                Picker("역할", selection: $directory.role) {
                    Text("모두").tag(PeerRole?.none)
                    ForEach(PeerRole.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
                Picker("그룹", selection: $directory.group) {
                    ForEach(PeerDeviceDirectory.Grouping.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("정렬", selection: $directory.order) {
                    ForEach(PeerDeviceDirectory.Order.allCases, id: \.self) { Text($0.rawValue) }
                }
                Button("검색·필터 초기화") { directory = PeerDeviceDirectory() }
            }
        }.padding(.vertical, 4)
        .onChange(of: tags) { _, current in
            if let tag = directory.tag, !current.contains(tag) { directory.tag = nil }
        }
    }
}

private struct PeerTagStyle: Codable {
    var color = "blue"
    var symbol = "tag"
}

struct PeerDeviceTags: View {
    let profile: PeerProfile
    @AppStorage("workbench.peer.tagStyles") private var data = Data()
    @ViewState private var error = ""
    private let symbols = ["tag", "star", "hammer", "brain", "externaldrive", "building.2", "house", "network", "lock.shield", "bolt"]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(([profile.category.rawValue] + PeerRole.allCases.filter(profile.roles.contains).map(\.rawValue)).joined(separator: " · "))
                .font(.callout).foregroundStyle(.secondary)
            if !profile.tags.isEmpty {
                let styles = (try? JSONDecoder().decode([String: PeerTagStyle].self, from: data)) ?? [:]
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), alignment: .leading)], alignment: .leading) {
                    ForEach(profile.tags.sorted(), id: \.self) { tag in
                        let style = styles[tag] ?? PeerTagStyle()
                        Menu {
                            Text("이 Mac의 태그 모양")
                            Picker("색상", selection: setting(\.color, tag: tag, style: style)) {
                                ForEach(PeerProfile.colors, id: \.self) { color in
                                    Image(systemName: "circle.fill").foregroundStyle(PeerProfile.tint(color))
                                        .accessibilityLabel(color).tag(color)
                                }
                            }
                            Picker("아이콘", selection: setting(\.symbol, tag: tag, style: style)) {
                                ForEach(symbols, id: \.self) { Image(systemName: $0).tag($0) }
                            }
                        } label: { WBBadge(tag, symbol: style.symbol, tint: PeerProfile.tint(style.color)) }
                            .menuStyle(.borderlessButton).help("\(tag) · 이 Mac에서 색상과 아이콘 변경")
                    }
                }
            }
            if !profile.memo.isEmpty { Text(verbatim: profile.memo).textSelection(.enabled) }
            if !error.isEmpty { WBNotice(error, symbol: "exclamationmark.triangle", tint: .orange) }
        }
    }

    private func setting<T>(_ path: WritableKeyPath<PeerTagStyle, T>, tag: String, style: PeerTagStyle) -> Binding<T> {
        Binding(get: { style[keyPath: path] }, set: { value in
            do {
                var styles = data.isEmpty ? [:] : try JSONDecoder().decode([String: PeerTagStyle].self, from: data)
                styles[tag, default: PeerTagStyle()][keyPath: path] = value
                data = try JSONEncoder().encode(styles)
                error = ""
            } catch { self.error = "태그 모양을 저장하지 못했습니다." }
        })
    }
}
