import Foundation

public struct Column: Identifiable, Hashable, Sendable, Codable {
    public var id: String { name }
    public var name: String
    public var type: String
    public init(_ name: String, _ type: String) { self.name = name; self.type = type }
    public var kind: CellKind { CellKind(type: type) }
    /// Lists, structs, maps and blobs are slow to decode, so pages load them after the other columns.
    public var isHeavy: Bool { kind == .nested || kind == .binary }
}
public enum CellKind: String, Sendable {
    case number, text, boolean, temporal, nested, binary
    public init(type: String) {
        let t = type.uppercased()
        if t.contains("[") || t.hasPrefix("STRUCT") || t.hasPrefix("MAP") || t == "JSON" { self = .nested }
        else if ["INT", "DECIMAL", "FLOAT", "DOUBLE", "REAL", "HUGEINT", "UBIGINT"].contains(where: t.contains) { self = .number }
        else if t == "BOOLEAN" { self = .boolean }
        else if t.contains("DATE") || t.contains("TIME") || t == "INTERVAL" { self = .temporal }
        else if t == "BLOB" { self = .binary }
        else { self = .text }
    }
    public var glyph: String { switch self { case .number: "#"; case .text: "Aa"; case .boolean: "◐"; case .temporal: "◷"; case .nested: "{}"; case .binary: "01" } }
}
public struct SortKey: Hashable, Sendable { public var column: String; public var ascending: Bool
    public init(_ column: String, ascending: Bool = true) { self.column = column; self.ascending = ascending }
}
public enum Aggregate: String, CaseIterable, Sendable { case sum, avg, min, max, count, distinct, uniq, nulls }
public enum FilterOperator: String, CaseIterable, Sendable { case equals = "=", notEquals = "!=", greater = ">", less = "<", contains, startsWith, isNull, isNotNull }
public struct FilterRule: Identifiable, Sendable {
    public let id = UUID()
    public var column: String; public var op: FilterOperator; public var value: String
    public init(column: String, op: FilterOperator = .contains, value: String = "") { self.column = column; self.op = op; self.value = value }
}
/// A non-destructive DuckDB expression column added to the view on top of the file's schema.
public struct ComputedColumn: Identifiable, Hashable, Sendable, Codable {
    public var id: String { name }
    public var name: String
    public var expression: String
    public init(name: String, expression: String) { self.name = name; self.expression = expression }
}
public struct ViewState: Sendable {
    public var filter = ""
    public var sorts: [SortKey] = []
    public var columns: [Column] = []
    public var groups: [String] = []
    public var aggregates: [String: Aggregate] = [:]
    public var computed: [ComputedColumn] = []
    public init() {}
}
public struct SQL: Sendable, Equatable {
    public var text: String; public var parameters: [String?]
    public init(_ text: String, _ parameters: [String?] = []) { self.text = text; self.parameters = parameters }
}
public enum QueryError: Error, LocalizedError { case invalidFilter
    public var errorDescription: String? { "Enter a single WHERE expression; statements and comments are not allowed." }
}
public enum Planner {
    public static func identifier(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    public static func literal(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "''") + "'" }
    public static func validateFilter(_ text: String) throws {
        // A WHERE expression is embedded inside a SELECT. Reject statement/comment delimiters outside literals.
        var quote: Character?; var previous: Character?; var closed = false
        for char in text {
            if let q = quote { if char == q { quote = nil }; previous = char; continue }
            if char == "'" || char == "\"" { quote = char }
            if char == ";" || (previous == "-" && char == "-") || (previous == "/" && char == "*") { closed = true }
            previous = char
        }
        if closed || quote != nil { throw QueryError.invalidFilter }
    }
    /// Validates a single DuckDB expression for a virtual/computed column.
    public static func validateExpression(_ text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw EngineQueryError.invalidAsk("Expression cannot be empty.") }
        try validateFilter(trimmed)
        var outside = ""; var inString = false
        for char in trimmed {
            if char == "'" { inString.toggle(); outside.append(" ") }
            else { outside.append(inString ? " " : char) }
        }
        if outside.range(of: #"\b(?:read_csv|read_parquet|read_json|read_text|sqlite_scan|query|attach|copy|install|load)\s*\("#, options: [.regularExpression, .caseInsensitive]) != nil {
            throw EngineQueryError.invalidAsk("Computed columns cannot call functions that read files or modify state.")
        }
    }
    public static func predicate(_ rules: [FilterRule], any: Bool) -> SQL {
        var values: [String?] = []
        let parts = rules.map { r -> String in
            let c = identifier(r.column)
            switch r.op {
            case .isNull: return "\(c) IS NULL"
            case .isNotNull: return "\(c) IS NOT NULL"
            case .contains: values.append(r.value); return "contains(lower(CAST(\(c) AS VARCHAR)), lower(?))"
            case .startsWith: values.append(r.value); return "starts_with(lower(CAST(\(c) AS VARCHAR)), lower(?))"
            default: values.append(r.value); return "\(c) \(r.op.rawValue) ?"
            }
        }
        return SQL(parts.map { "(\($0))" }.joined(separator: any ? " OR " : " AND "), values)
    }
    /// Grid cells show at most this many characters; the inspector fetches longer values in full.
    public static let displayLimit = 160
    public static func display(_ column: Column, alias: String? = nil, full: Bool = false) -> String {
        let c = (alias.map { identifier($0) + "." } ?? "") + identifier(column.name)
        let expression: String
        // Full nested values are JSON, so the inspector can show them as a tree and copies paste as JSON.
        if full && column.kind == .nested { expression = "CAST(to_json(\(c)) AS VARCHAR)" }
        else if full { expression = "CAST(\(c) AS VARCHAR)" }
        // Only top-level lists end in "]"; a STRUCT or MAP containing a list ends in ")".
        else if column.type.hasSuffix("]") { expression = "left(CAST(list_slice(\(c), 1, 8) AS VARCHAR), 160)" }
        else if column.kind == .binary { expression = "concat('⟨', octet_length(\(c)), ' bytes⟩')" }
        else { expression = "left(CAST(\(c) AS VARCHAR), \(displayLimit))" }
        return "\(expression) AS \(identifier(column.name))"
    }
    public static func order(_ keys: [SortKey]) -> String { keys.isEmpty ? "" : " ORDER BY " + keys.map { identifier($0.column) + ($0.ascending ? " ASC" : " DESC") + " NULLS LAST" }.joined(separator: ", ") }
    public static func aggregate(_ op: Aggregate, column: String) -> String {
        let c = identifier(column)
        switch op {
        case .distinct: return "approx_count_distinct(\(c))"
        case .uniq: return "CASE WHEN min(\(c)) = max(\(c)) THEN min(\(c)) END"
        case .nulls: return "count(*) - count(\(c))"
        default: return "\(op.rawValue)(\(c))"
        }
    }
    public static func csv(_ rows: [[String?]], separator: String = ",") -> String {
        rows.map { row in row.map { cell in
            guard let cell else { return "" }
            return cell.contains(separator) || cell.contains("\"") || cell.contains("\n") || cell.contains("\r") ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
        }.joined(separator: separator) }.joined(separator: "\n")
    }
}

/// Turns a tab's file URL into a safe, unique SQL identifier for cross-tab queries.
public enum TabNaming {
    private static let reserved: Set<String> = [
        "scan_data", "source", "imported", "scan_order", "preview_rows",
        "geo_features", "sqlite_data", "excel_data", "computed_source"
    ]
    public static func sqlName(for url: URL, used: Set<String> = []) -> String {
        var name = url.lastPathComponent.lowercased()
        for suffix in [".gz", ".zst", ".zstd"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
            break
        }
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            name = String(name[..<dot])
        }
        var sanitized = ""
        var lastWasUnderscore = false
        for scalar in name.unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) {
                sanitized.unicodeScalars.append(scalar)
                lastWasUnderscore = false
            } else if !lastWasUnderscore {
                sanitized.append("_")
                lastWasUnderscore = true
            }
        }
        while sanitized.hasPrefix("_") { sanitized.removeFirst() }
        while sanitized.hasSuffix("_") { sanitized.removeLast() }
        if sanitized.isEmpty { sanitized = "t" }
        else if let first = sanitized.first, first.isNumber { sanitized = "t_" + sanitized }
        let blocked = reserved.union(used.map { $0.lowercased() })
        if !blocked.contains(sanitized) { return sanitized }
        var n = 2
        while blocked.contains("\(sanitized)_\(n)") { n += 1 }
        return "\(sanitized)_\(n)"
    }
}

public enum AskQuery {
    public static func validate(_ sql: String, allowedRelations: Set<String> = ["scan_data"]) throws -> String {
        var value = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        // Models often wrap otherwise valid SQL in a code block or add the
        // conventional terminating semicolon. Normalize only that outer syntax.
        if value.hasPrefix("```"), value.hasSuffix("```"), let newline = value.firstIndex(of:"\n") {
            let language = value[value.index(value.startIndex,offsetBy:3)..<newline].lowercased()
            if ["", "sql", "duckdb"].contains(language) {
                value = String(value[value.index(after:newline)..<value.index(value.endIndex,offsetBy:-3)])
                    .trimmingCharacters(in:.whitespacesAndNewlines)
            }
        }
        if value.hasSuffix(";") { value.removeLast(); value = value.trimmingCharacters(in:.whitespacesAndNewlines) }
        guard value.utf8.count <= 20_000 else { throw EngineQueryError.invalidAsk("The generated query is too long.") }
        do { try Planner.validateFilter(value) }
        catch { throw EngineQueryError.invalidAsk("Ask needs one SELECT query without extra statements or SQL comments.") }
        // Remove literals before checking SQL syntax. String values cannot supply
        // a relation name, function, or statement keyword.
        var outside = ""; var inString = false
        for char in value {
            if char == "'" { inString.toggle(); outside.append(" ") }
            else { outside.append(inString ? " " : char) }
        }
        guard outside.range(of: #"^\s*(?:SELECT|WITH)\b"#, options:[.regularExpression,.caseInsensitive]) != nil else {
            throw EngineQueryError.invalidAsk("Ask can run SELECT queries only.")
        }
        let range = NSRange(outside.startIndex..<outside.endIndex, in: outside)
        var cteNames: Set<String> = []
        for pattern in [#"\bWITH\s+(?:RECURSIVE\s+)?([\w\"]+)\s+AS\s*\("#, #",\s*([\w\"]+)\s+AS\s*\("#] {
            let cteRegex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            for match in cteRegex.matches(in: outside, range: range) {
                if let r = Range(match.range(at: 1), in: outside) {
                    cteNames.insert(String(outside[r]).replacingOccurrences(of: "\"", with: "").lowercased())
                }
            }
        }
        let allowed = Set(allowedRelations.map { $0.lowercased() }).union(cteNames)
        let relationPattern = #"\b(?:FROM|JOIN)\s+([\w\"]+)"#
        let regex = try NSRegularExpression(pattern:relationPattern,options:[.caseInsensitive])
        let relations = regex.matches(in:outside,range:range).compactMap { match -> String? in
            guard let r = Range(match.range(at:1),in:outside) else { return nil }
            return String(outside[r]).replacingOccurrences(of:"\"",with:"").lowercased()
        }
        guard !relations.isEmpty, relations.allSatisfy({ allowed.contains($0) }) else {
            if allowedRelations.count <= 1 {
                throw EngineQueryError.invalidAsk("The query must read only the open table, scan_data.")
            } else {
                let list = allowedRelations.sorted().joined(separator: ", ")
                throw EngineQueryError.invalidAsk("The query may only read open tables: \(list).")
            }
        }
        if outside.range(of:#"\b(?:read_csv|read_parquet|read_json|read_text|sqlite_scan|query|attach|copy|install|load)\s*\("#,options:[.regularExpression,.caseInsensitive]) != nil {
            throw EngineQueryError.invalidAsk("The query calls a function that can read other files.")
        }
        return value
    }
}
public enum EngineQueryError: Error, LocalizedError {
    case invalidAsk(String)
    public var errorDescription: String? { if case let .invalidAsk(message) = self { message } else { nil } }
}
/// One column of a page, stored as a single byte buffer plus end offsets, so a page holds a few large
/// allocations instead of one `String` per cell. It reads like an array of optional strings.
public struct PackedColumn: RandomAccessCollection, Sendable, Equatable, ExpressibleByArrayLiteral {
    private var bytes = ContiguousArray<UInt8>()
    private var ends = ContiguousArray<UInt32>()
    /// One bit per row, set when the cell is NULL. Empty until the first NULL arrives.
    private var nulls = ContiguousArray<UInt64>()
    public init() {}
    public init(arrayLiteral elements: String?...) { self.init(elements) }
    public static func == (a: PackedColumn, b: PackedColumn) -> Bool { a.count == b.count && a.elementsEqual(b) }
    public init<S: Sequence>(_ values: S) where S.Element == String? {
        self.init(); for value in values { append(value) }
    }
    public var startIndex: Int { 0 }
    public var endIndex: Int { ends.count }
    public var byteCount: Int { bytes.count + ends.count * 4 + nulls.count * 8 }
    public mutating func reserve(rows: Int) { ends.reserveCapacity(rows) }
    public mutating func appendNull() {
        let row = ends.count
        if nulls.count <= row / 64 { nulls.append(contentsOf: repeatElement(0, count: row / 64 + 1 - nulls.count)) }
        nulls[row / 64] |= 1 << UInt64(row % 64)
        ends.append(UInt32(bytes.count))
    }
    public mutating func append(_ value: String?) {
        guard let value else { appendNull(); return }
        bytes.append(contentsOf: value.utf8); ends.append(UInt32(bytes.count))
    }
    public mutating func append(utf8 buffer: UnsafeRawBufferPointer) {
        bytes.append(contentsOf: buffer); ends.append(UInt32(bytes.count))
    }
    public subscript(row: Int) -> String? {
        let row = row
        if row / 64 < nulls.count, nulls[row / 64] & (1 << UInt64(row % 64)) != 0 { return nil }
        let start = row == 0 ? 0 : Int(ends[row - 1]), end = Int(ends[row])
        return bytes.withUnsafeBufferPointer { String(decoding: UnsafeBufferPointer(rebasing: $0[start..<end]), as: UTF8.self) }
    }
    /// A copy of rows `range`, as one memcpy of the bytes.
    public func slice(_ range: Range<Int>) -> PackedColumn {
        var result = PackedColumn()
        guard !range.isEmpty else { return result }
        let base = range.lowerBound == 0 ? 0 : Int(ends[range.lowerBound - 1])
        let base32 = UInt32(base)
        result.bytes = ContiguousArray(bytes[base..<Int(ends[range.upperBound - 1])])
        result.ends.reserveCapacity(range.count)
        for end in ends[range] { result.ends.append(end - base32) }
        if !nulls.isEmpty {
            for row in range where row / 64 < nulls.count && nulls[row / 64] & (1 << UInt64(row % 64)) != 0 {
                let target = row - range.lowerBound
                if result.nulls.count <= target / 64 { result.nulls.append(contentsOf: repeatElement(0, count: target / 64 + 1 - result.nulls.count)) }
                result.nulls[target / 64] |= 1 << UInt64(target % 64)
            }
        }
        return result
    }
}
public struct RowPage: Sendable {
    public let offset: Int; public let columns: [PackedColumn]
    public var count: Int { columns.lazy.map(\.count).max() ?? 0 }
    public var byteCount: Int { columns.reduce(0) { $0 + $1.byteCount } }
    public init(offset: Int, columns: [PackedColumn]) { self.offset = offset; self.columns = columns }
    public init(offset: Int, columns: [[String?]]) { self.init(offset: offset, columns: columns.map { PackedColumn($0) }) }
    public func row(_ index: Int) -> [String?] { columns.map { $0[index] } }
    /// A column that has not loaded yet is empty; the grid draws a placeholder for it.
    public func isLoaded(_ column: Int) -> Bool { columns.indices.contains(column) && columns[column].count == count }
    public var isComplete: Bool { columns.allSatisfy { $0.count == count } }
    /// Fills this page's unloaded columns from `other`, which covers the same rows.
    public func merging(_ other: RowPage) -> RowPage {
        let rows = max(count, other.count)
        return RowPage(offset: offset, columns: columns.indices.map { i in
            columns[i].count == rows || !other.columns.indices.contains(i) ? columns[i] : other.columns[i]
        })
    }
}
public struct PivotNode: Identifiable, Sendable {
    public var id: UUID = UUID(); public var path: [String?]; public var values: [String?]; public var children: [PivotNode]?; public var expanded = false
    public init(path: [String?], values: [String?]) { self.path = path; self.values = values }
    public var flattened: [PivotNode] { [self] + (expanded ? (children ?? []).flatMap(\.flattened) : []) }
}

/// A filter made from one value: a cell, a facet or a profile entry.
public enum ValueFilter: String, CaseIterable, Sendable {
    case only, exclude, greater, greaterOrEqual, less, lessOrEqual, contains, isNull, isNotNull
    public var title: String {
        switch self {
        case .only: "Only This Value"; case .exclude: "Exclude This Value"
        case .greater: "Greater Than"; case .greaterOrEqual: "At Least"
        case .less: "Less Than"; case .lessOrEqual: "At Most"
        case .contains: "Contains"; case .isNull: "Is Empty (NULL)"; case .isNotNull: "Is Not Empty"
        }
    }
    /// Whether this filter makes sense for a column of this kind.
    public func applies(to kind: CellKind) -> Bool {
        switch self {
        case .greater, .greaterOrEqual, .less, .lessOrEqual: kind == .number || kind == .temporal || kind == .text
        case .contains: kind == .text
        case .only, .exclude: kind != .binary
        case .isNull, .isNotNull: true
        }
    }
}

extension Planner {
    /// A WHERE predicate comparing a column with one displayed value. Values arrive as the text
    /// DuckDB printed for them, so a string literal is cast back to the column's own type.
    /// Nested values are compared as JSON text, the form the inspector and profile show them in.
    public static func predicate(_ filter: ValueFilter, column: Column, value: String?) -> String {
        let c = identifier(column.name)
        let target = column.kind == .nested ? "CAST(to_json(\(c)) AS VARCHAR)" : c
        guard let value else {
            switch filter {
            case .exclude, .isNotNull: return "\(c) IS NOT NULL"
            default: return "\(c) IS NULL"
            }
        }
        let v = column.kind == .number && Double(value) != nil ? value : literal(value)
        switch filter {
        case .only: return "\(target) = \(v)"
        case .exclude: return "\(target) IS DISTINCT FROM \(v)"
        case .greater: return "\(target) > \(v)"
        case .greaterOrEqual: return "\(target) >= \(v)"
        case .less: return "\(target) < \(v)"
        case .lessOrEqual: return "\(target) <= \(v)"
        case .contains: return "contains(lower(CAST(\(c) AS VARCHAR)), lower(\(literal(value))))"
        case .isNull: return "\(c) IS NULL"
        case .isNotNull: return "\(c) IS NOT NULL"
        }
    }
    /// Adds a predicate to an existing filter with AND, keeping the existing text readable.
    public static func and(_ existing: String, _ predicate: String) -> String {
        let current = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty { return predicate }
        if current == predicate || current.hasSuffix(" AND \(predicate)") { return current }
        // Parenthesize an existing OR so the new condition applies to all of it.
        let needsParens = current.range(of: " or ", options: .caseInsensitive) != nil && !(current.hasPrefix("(") && current.hasSuffix(")"))
        return (needsParens ? "(\(current))" : current) + " AND " + predicate
    }
}
