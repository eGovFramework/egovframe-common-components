import Foundation

struct MediaOffice {
    struct Section {
        let title: String
        let text: String
    }
    let sections: [Section]
    let notice: String

    init(_ file: ArtifactFile) throws {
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
                let part = try MediaXML(archive.read(path), shared: strings, limit: budget)
                var text = part.pages.joined(separator: "\n")
                if grid {
                    if let range = manifest.printAreas[index] { text = "인쇄 범위: \(range)\n" + text }
                    if !part.range.isEmpty { text = "셀 범위: \(part.range)\n" + text }
                }
                budget -= text.utf8.count
                guard budget >= 0 else { throw MediaXML.invalid }
                parts.append(Section(title: grid ? item.name : "슬라이드 \(index + 1)", text: text))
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
    private let shared: [String]
    private var budget: Int
    private var stack = [String]()
    private var text = "", value = "", formula = "", reference = "", kind = ""
    private var formulaPresent = false
    private var printIndex: Int?
    private var count = 0

    init(_ data: Data, shared: [String] = [], limit: Int = 4 << 20) throws {
        self.shared = shared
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
        case "p", "ParagraphStyleRange": append("\n", parser)
        case "si": strings.append(text)
        case "definedName": if let printIndex { printAreas[printIndex] = text }
        case "c":
            if kind == "s" {
                guard let index = Int(value), shared.indices.contains(index) else { parser.abortParsing(); return }
                value = shared[index]
            } else if kind == "inlineStr" { value = text }
            if formulaPresent && value.isEmpty { value = "미계산" }
            append(reference + "\t", parser)
            append(value, parser)
            if formulaPresent { append("  [=\(formula)]", parser) }
            append("\n", parser)
        default: break
        }
    }
}
