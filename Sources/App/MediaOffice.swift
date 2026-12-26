import Foundation

struct MediaOffice {
    struct Section {
        let title: String
        let text: String
        var table: Table?
    }
    struct Table {
        struct Cell: Equatable {
            let address: String
            let value: String
            let formula: String?
            var display: String { value + (formula.map { "  [=\($0)]" } ?? "") }
        }
        let printArea: String
        let cells: [Cell]

        var markdown: String {
            func literal(_ text: String) -> String {
                text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: "|", with: "&#124;").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            }
            var result = "| 셀 | 저장된 값 |\n| --- | --- |"
            for cell in cells { result += "\n| \(literal(cell.address)) | \(literal(cell.value)) |" }
            return result
        }

        func changes(since previous: Self) throws -> [String] {
            var old = [String: Cell]()
            for cell in previous.cells {
                guard cell.address != "?", old.updateValue(cell, forKey: cell.address) == nil else { throw MediaXML.invalid }
            }
            var lines = [String]()
            if printArea != previous.printArea { lines.append("인쇄 범위: \(previous.printArea) → \(printArea)") }
            var seen = Set<String>()
            for cell in cells {
                guard cell.address != "?", seen.insert(cell.address).inserted else { throw MediaXML.invalid }
                let before = old.removeValue(forKey: cell.address)
                if before != cell { lines.append("\(cell.address): \(before?.display ?? "없음") → \(cell.display)") }
            }
            for (key, cell) in old.sorted(by: { $0.key < $1.key }) { lines.append("\(key): \(cell.display) → 삭제") }
            return lines
        }
    }

    func sheetChanges(since previous: Self) throws -> [String] {
        var tables = [String: Table]()
        for part in previous.sections {
            guard let table = part.table, tables.updateValue(table, forKey: part.title) == nil else { throw MediaXML.invalid }
        }
        var lines = [String]()
        var seen = Set<String>()
        for part in sections {
            guard let table = part.table, seen.insert(part.title).inserted else { throw MediaXML.invalid }
            guard let old = tables.removeValue(forKey: part.title) else { lines.append("시트 추가 · \(part.title)"); continue }
            let changes = try table.changes(since: old)
            if !changes.isEmpty { lines.append("시트 · \(part.title)"); lines += changes }
        }
        for key in tables.keys.sorted() { lines.append("시트 삭제 · \(key)") }
        return lines
    }
    let sections: [Section]
    let notice: String

    var references = [String]()

    init(_ file: ArtifactFile) throws {
        if file.ext == "mcraft" || file.ext == "sbs" {
            let xml: Data
            if file.ext == "mcraft" {
                var archive = try MediaArchive(file.data)
                xml = try archive.read("package.sbs")
            } else {
                guard file.data.count <= 12 << 20 else { throw MediaXML.invalid }
                xml = file.data
            }
            sections = try MediaXML(xml).graphs
            guard !sections.isEmpty else { throw MediaXML.invalid }
            notice = "재질 그래프와 출력 채널 · 외부 자원·플러그인 실행 없이 목록만 표시합니다."
            return
        }
        if file.format == .craft {
            let project = try MediaProject(file)
            sections = project.sections
            references = project.references
            notice = project.notice
            return
        }
        var archive = try MediaArchive(file.data)
        var parts = [Section]()
        switch file.ext {
        case "docx":
            let document = try MediaXML(archive.read("word/document.xml"))
            for (index, page) in document.pages.enumerated() {
                parts.append(Section(title: "구간 \(index + 1)", text: page))
            }
            notice = "본문 · 명시된 쪽 나눔 기준입니다. 인쇄 배치는 PDF에서 확인하세요."
        case "xlsx", "pptx":
            let grid = file.ext == "xlsx"
            let root = grid ? "xl" : "ppt", name = grid ? "workbook.xml" : "presentation.xml"
            let manifest = try MediaXML(archive.read("\(root)/\(name)"))
            let links = try MediaXML(archive.read("\(root)/_rels/\(name).rels"))
            let strings = grid && archive.contains("xl/sharedStrings.xml") ? try MediaXML(archive.read("xl/sharedStrings.xml")).strings : []
            guard manifest.items.count <= 512 else { throw MediaXML.invalid }
            var budget = 4 << 20
            for (index, item) in manifest.items.enumerated() {
                guard let target = links.targets[item.id] else { throw MediaXML.invalid }
                let path = target.hasPrefix("/") ? String(target.dropFirst()) : "\(root)/\(target)"
                guard path.hasPrefix(grid ? "xl/worksheets/" : "ppt/slides/"), path.hasSuffix(".xml"), !path.contains("..") else { throw MediaXML.invalid }
                let part = try MediaXML(archive.read(path), shared: strings, limit: budget, collectCells: grid)
                var text = part.pages.joined(separator: "\n")
                if grid {
                    if let range = manifest.printAreas[index] { text = "인쇄 범위: \(range)\n" + text }
                    if !part.range.isEmpty { text = "셀 범위: \(part.range)\n" + text }
                }
                budget -= text.utf8.count
                guard budget >= 0 else { throw MediaXML.invalid }
                let table = grid ? Table(printArea: manifest.printAreas[index] ?? "지정 없음", cells: part.cells) : nil
                parts.append(Section(title: grid ? item.name : "슬라이드 \(index + 1)", text: text, table: table))
            }
            notice = grid ? "저장된 셀 값 · 수식을 계산하지 않습니다. 빈 결과는 미계산으로 표시합니다." : "발표 순서 · 텍스트만 표시합니다. 그림·배치는 PDF에서 비교하세요."
        case "idml":
            let design = try MediaXML(archive.read("designmap.xml"))
            guard design.items.count <= 512 else { throw MediaXML.invalid }
            for item in design.items where item.id.hasPrefix("Spreads/") || item.id.hasPrefix("Stories/") {
                let part = try MediaXML(archive.read(item.id))
                parts.append(Section(title: item.name + " · " + String(item.id.drop(while: { $0 != "/" }).dropFirst()), text: part.pages.joined(separator: "\n")))
            }
            notice = "펼침면의 쪽·텍스트 프레임과 본문 목록 · 연결 그림은 읽지 않습니다."
        default: throw MediaXML.invalid
        }
        guard !parts.isEmpty else { throw MediaXML.invalid }
        sections = parts
    }
}

// Parse plain text only. Never follow relationships outside the in-memory package.
private final class MediaXML: NSObject, XMLParserDelegate {
    static let invalid = ArtifactError("문서 구조를 읽을 수 없거나 분석 한도를 넘었습니다. PDF 출력을 여세요.")
    var items = [(id: String, name: String)]()
    var targets = [String: String]()
    var printAreas = [Int: String]()
    var strings = [String]()
    var pages = [""]
    var range = ""
    var graphs = [MediaOffice.Section]()
    private var graphName = "", outputs = [String](), nodes = 0
    private let shared: [String]
    private let collectCells: Bool
    var cells = [MediaOffice.Table.Cell]()
    private var budget: Int
    private var stack = [String]()
    private var text = "", value = "", formula = "", reference = "", kind = ""
    private var formulaPresent = false
    private var printIndex: Int?
    private var count = 0

    init(_ data: Data, shared: [String] = [], limit: Int = 4 << 20, collectCells: Bool = false) throws {
        self.shared = shared
        self.collectCells = collectCells
        budget = limit
        super.init()
        guard !data.contains(0), data.range(of: Data("<!DOCTYPE".utf8)) == nil,
              data.range(of: Data("<!ENTITY".utf8)) == nil, String(data: data, encoding: .utf8) != nil else { throw Self.invalid }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        guard parser.parse(), parser.parserError == nil, stack.isEmpty, budget >= 0 else { throw Self.invalid }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        count += 1
        guard count <= 250_000, stack.count < 96, !Task.isCancelled else { parser.abortParsing(); return }
        let tag = String(elementName.split(separator: ":").last ?? "")
        stack.append(tag)
        switch tag {
        case "graph":
            graphName = ""; outputs = []; nodes = 0
        case "compNode": nodes += 1
        case "identifier":
            if stack.dropLast().last == "graph" { graphName = a["v"] ?? "" }
            if stack.dropLast().last == "graphoutput", let name = a["v"] { outputs.append(name) }
        case "Relationship":
            if a["TargetMode"] != "External", let id = a["Id"], let target = a["Target"] {
                if targets.updateValue(target, forKey: id) != nil { parser.abortParsing() }
            }
        case "sheet", "sldId":
            if let id = a["r:id"] { items.append((id, a["name"] ?? id)) }
        case "Spread", "Story":
            if let path = a["src"] { items.append((path, tag == "Spread" ? "펼침면" : "본문")) }
        case "Page": append("쪽: \(a["Name"] ?? "–")\n", parser)
        case "TextFrame": append("텍스트 프레임 → \(a["ParentStory"] ?? "–")\n", parser)
        case "dimension": range = a["ref"] ?? ""
        case "definedName":
            printIndex = a["name"] == "_xlnm.Print_Area" ? Int(a["localSheetId"] ?? "") : nil
            text = ""
        case "si": text = ""
        case "c":
            reference = a["r"] ?? "?"; kind = a["t"] ?? ""
            value = ""; text = ""; formula = ""; formulaPresent = false
        case "f": formulaPresent = true
        case "br":
            if a["w:type"] == "page" {
                guard pages.count < 1024 else { parser.abortParsing(); return }
                pages.append("")
            } else { append("\n", parser) }
        case "tab": append("\t", parser)
        default: break
        }
    }

    private func append(_ string: String, _ parser: XMLParser) {
        budget -= string.utf8.count
        guard budget >= 0 else { parser.abortParsing(); return }
        pages[pages.count - 1] += string
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        switch stack.last {
        case "v": value += string
        case "f": formula += string
        case "definedName": text += string
        case "t" where stack.contains("si") || stack.contains("is"): text += string
        case "t", "Content": append(string, parser)
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        switch stack.popLast() {
        case "graph":
            guard graphs.count < 512 else { parser.abortParsing(); return }
            graphs.append(.init(title: graphName.isEmpty ? "그래프 \(graphs.count + 1)" : graphName,
                                text: "노드 \(nodes)개 · 출력: " + outputs.joined(separator: ", ")))
        case "p", "ParagraphStyleRange": append("\n", parser)
        case "si": strings.append(text)
        case "definedName": if let printIndex { printAreas[printIndex] = text }
        case "c":
            if kind == "s" {
                guard let index = Int(value), shared.indices.contains(index) else { parser.abortParsing(); return }
                value = shared[index]
            } else if kind == "inlineStr" { value = text }
            if formulaPresent && value.isEmpty { value = "미계산" }
            if collectCells { cells.append(.init(address: reference, value: value, formula: formulaPresent ? formula : nil)) }
            append(reference + "\t", parser)
            append(value, parser)
            if formulaPresent { append("  [=\(formula)]", parser) }
            append("\n", parser)
        default: break
        }
    }
}
