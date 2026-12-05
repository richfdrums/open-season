import Foundation
import ZIPFoundation

/// The first worksheet of a workbook, as header-keyed rows of trimmed text.
struct XLSXTable: Sendable {
    let headers: [String]
    let rows: [[String: String]]
}

/// A minimal .xlsx reader: an .xlsx file is a ZIP of XML parts. It reads cell
/// text only (no formatting, formulas, or dates) and ignores parts it doesn't
/// need, so newer Office additions (e.g. sensitivity labels) don't break it.
enum XLSXTableReader {
    enum ReadError: LocalizedError {
        case unreadable(String)
        case missingPart(String, String)
        case badXML(String, String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): "Could not open \(name) as an Excel workbook."
            case .missingPart(let name, let part): "\(name) is missing \(part)."
            case .badXML(let name, let part): "\(name) has an unreadable \(part)."
            }
        }
    }

    static func readFirstSheet(at url: URL) throws -> XLSXTable {
        let name = url.lastPathComponent
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw ReadError.unreadable(name)
        }

        func part(_ path: String) throws -> Data? {
            guard let entry = archive[path] else { return nil }
            var data = Data()
            _ = try archive.extract(entry, skipCRC32: true) { data.append($0) }
            return data
        }

        guard let workbook = try part("xl/workbook.xml") else { throw ReadError.missingPart(name, "xl/workbook.xml") }
        let sheetPath = try firstSheetPath(workbook: workbook, relationships: part("xl/_rels/workbook.xml.rels"), name: name)
        guard let sheet = try part(sheetPath) else { throw ReadError.missingPart(name, sheetPath) }
        let sharedStrings = try part("xl/sharedStrings.xml").map { try parseSharedStrings($0, name: name) } ?? []

        return table(fromGrid: try parseSheet(sheet, sharedStrings: sharedStrings, name: name))
    }

    // MARK: - Parts

    /// Resolves the first `<sheet>` in workbook.xml to its part path via the workbook relationships.
    static func firstSheetPath(workbook: Data, relationships: Data?, name: String) throws -> String {
        let fallback = "xl/worksheets/sheet1.xml"
        let sheets = XMLElementCollector(elementName: "sheet")
        guard sheets.parse(workbook) else { throw ReadError.badXML(name, "workbook") }
        guard let relationshipID = sheets.attributes.first?.first(where: { $0.key.hasSuffix(":id") || $0.key == "id" })?.value,
              let relationships
        else { return fallback }

        let rels = XMLElementCollector(elementName: "Relationship")
        guard rels.parse(relationships) else { throw ReadError.badXML(name, "workbook relationships") }
        guard let target = rels.attributes.first(where: { $0["Id"] == relationshipID })?["Target"] else { return fallback }
        // Targets are relative to xl/, or absolute from the package root.
        return target.hasPrefix("/") ? String(target.dropFirst()) : "xl/\(target)"
    }

    static func parseSharedStrings(_ data: Data, name: String) throws -> [String] {
        let parser = SharedStringsParser()
        guard parser.parse(data) else { throw ReadError.badXML(name, "shared strings") }
        return parser.strings
    }

    static func parseSheet(_ data: Data, sharedStrings: [String], name: String) throws -> [[Int: String]] {
        let parser = SheetParser(sharedStrings: sharedStrings)
        guard parser.parse(data) else { throw ReadError.badXML(name, "worksheet") }
        return parser.rows
    }

    // MARK: - Grid to table

    /// Turns a sparse grid (row → column index → text) into a header-keyed table.
    /// Rows with no values are dropped.
    static func table(fromGrid grid: [[Int: String]]) -> XLSXTable {
        guard let headerRow = grid.first, let lastColumn = headerRow.keys.max() else {
            return XLSXTable(headers: [], rows: [])
        }
        let headers = (0...lastColumn).map { headerRow[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let rows: [[String: String]] = grid.dropFirst().compactMap { cells in
            var record: [String: String] = [:]
            for (index, header) in headers.enumerated() where !header.isEmpty && record[header] == nil {
                record[header] = cells[index]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            return record.values.allSatisfy(\.isEmpty) ? nil : record
        }
        return XLSXTable(headers: headers, rows: rows)
    }

    /// "A" → 0, "Z" → 25, "AA" → 26. Accepts a full reference like "AB12".
    static func columnIndex(_ reference: String) -> Int {
        reference.uppercased().unicodeScalars
            .prefix { $0.value >= 65 && $0.value <= 90 }
            .reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1
    }
}

// MARK: - XML parsers

/// Collects the attributes of every element with a given (local) name.
private final class XMLElementCollector: NSObject, XMLParserDelegate {
    let elementName: String
    private(set) var attributes: [[String: String]] = []

    init(elementName: String) { self.elementName = elementName }

    func parse(_ data: Data) -> Bool {
        let parser = XMLParser(data: data)
        parser.delegate = self
        return parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if name.split(separator: ":").last.map(String.init) == elementName {
            self.attributes.append(attributes)
        }
    }
}

/// Reads `<si>` items: plain `<t>`, or rich-text runs `<r><t>`; skips phonetic `<rPh>`.
private final class SharedStringsParser: NSObject, XMLParserDelegate {
    private(set) var strings: [String] = []
    private var current = ""
    private var inItem = false
    private var inText = false
    private var inPhonetic = false

    func parse(_ data: Data) -> Bool {
        let parser = XMLParser(data: data)
        parser.delegate = self
        return parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "si": inItem = true; current = ""
        case "rPh": inPhonetic = true
        case "t": inText = inItem && !inPhonetic
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "si": strings.append(current); inItem = false
        case "rPh": inPhonetic = false
        case "t": inText = false
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { current += string }
    }
}

/// Reads `<row><c r="B2" t="s"><v>3</v></c>` cells into a sparse grid.
private final class SheetParser: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private(set) var rows: [[Int: String]] = []

    private var row: [Int: String] = [:]
    private var column = -1
    private var cellType = ""
    private var text = ""
    private var capturing = false
    private var inInlineString = false

    init(sharedStrings: [String]) { self.sharedStrings = sharedStrings }

    func parse(_ data: Data) -> Bool {
        let parser = XMLParser(data: data)
        parser.delegate = self
        return parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "row":
            row = [:]
            column = -1
        case "c":
            column = attributes["r"].map(XLSXTableReader.columnIndex) ?? column + 1
            cellType = attributes["t"] ?? ""
            text = ""
        case "v":
            capturing = true
        case "is":
            inInlineString = true
        case "t" where inInlineString:
            capturing = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "v", "t":
            capturing = false
        case "is":
            inInlineString = false
        case "c":
            if cellType == "s" {
                let index = Int(text.trimmingCharacters(in: .whitespaces)) ?? -1
                row[column] = sharedStrings.indices.contains(index) ? sharedStrings[index] : ""
            } else {
                row[column] = text
            }
        case "row":
            rows.append(row)
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturing { text += string }
    }
}
