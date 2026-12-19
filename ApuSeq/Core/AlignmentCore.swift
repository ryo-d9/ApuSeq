import Foundation

nonisolated struct AlignmentData: Sendable {
    let format: AlignmentFormat
    let rows: [AlignmentRow]
    let length: Int
    let sequenceKind: SequenceKind

    nonisolated static let empty = AlignmentData(format: .plainText, rows: [], length: 0, sequenceKind: .nucleotide)
}

// TextKit offsets count UTF-16 units, including one newline after each row.
nonisolated struct AlignmentTextRows: Sendable {
    let ranges: [NSRange]
    let textLength: Int

    init(lengths: [Int]) {
        var start = 0
        ranges = lengths.map { length in
            defer { start += length + 1 }
            return NSRange(location: start, length: length)
        }
        textLength = start
    }

    init(text: String) {
        var lengths = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.utf16.count }
        if let last = lengths.last, last == 0 { lengths.removeLast() }
        self.init(lengths: lengths)
    }

    func position(at offset: Int) -> (row: Int, column: Int)? {
        guard offset >= 0, offset <= textLength, !ranges.isEmpty else { return nil }
        var lower = 0
        var upper = ranges.count
        while lower + 1 < upper {
            let middle = lower + (upper - lower) / 2
            if ranges[middle].location <= offset {
                lower = middle
            } else {
                upper = middle
            }
        }
        let range = ranges[lower]
        return (lower, min(offset - range.location, range.length))
    }

    func range(row: Int, column: Int, length: Int = 0) -> NSRange? {
        guard ranges.indices.contains(row), column >= 0 else { return nil }
        let rowRange = ranges[row]
        let start = min(column, rowRange.length)
        return NSRange(location: rowRange.location + start, length: min(length, rowRange.length - start))
    }

    func forEachIntersection(in selection: NSRange, _ body: (Int, Range<Int>) -> Void) {
        guard selection.length > 0, let start = position(at: selection.location) else { return }
        let end = selection.location + min(selection.length, textLength - selection.location)
        for row in start.row..<ranges.count {
            let range = ranges[row]
            guard range.location < end else { break }
            let lower = max(selection.location - range.location, 0)
            let upper = min(end - range.location, range.length)
            if lower < upper { body(row, lower..<upper) }
        }
    }
}

nonisolated struct AlignmentRowID: Hashable, Sendable {
    nonisolated let rawValue: UInt64

    nonisolated fileprivate static func make() -> Self {
        AlignmentRowIDGenerator.shared.makeID()
    }
}

nonisolated private final class AlignmentRowIDGenerator: @unchecked Sendable {
    nonisolated static let shared = AlignmentRowIDGenerator()

    private let lock = NSLock()
    private var nextRawValue: UInt64 = 0

    nonisolated func makeID() -> AlignmentRowID {
        lock.lock()
        defer { lock.unlock() }
        nextRawValue &+= 1
        return AlignmentRowID(rawValue: nextRawValue)
    }
}

nonisolated struct AlignmentRow: Equatable, Identifiable, Sendable {
    nonisolated let id: AlignmentRowID
    nonisolated let name: String
    nonisolated let sequence: String

    nonisolated init(
        id: AlignmentRowID = .make(),
        name: String,
        sequence: String
    ) {
        self.id = id
        self.name = name
        self.sequence = sequence
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.sequence == rhs.sequence
    }
}

nonisolated struct AlignmentTextEditResult: Sendable {
    let alignment: AlignmentData
    let changedColumns: Range<Int>
}

enum AlignmentTextEditor {
    nonisolated static func apply(
        changedRows: [AlignmentTextRowChange],
        editedRanges: [NSRange],
        alignmentLength: Int,
        to alignment: AlignmentData,
        textRows: AlignmentTextRows? = nil,
        extendsToEnd: Bool = false
    ) -> AlignmentTextEditResult? {
        guard alignmentLength >= 0, !changedRows.isEmpty else { return nil }
        var rows = alignment.rows
        for change in changedRows {
            guard rows.indices.contains(change.rowIndex) else { return nil }
            let row = rows[change.rowIndex]
            rows[change.rowIndex] = AlignmentRow(id: row.id, name: row.name, sequence: change.sequence)
        }

        let changedColumns = changedColumnRange(
            editedRanges: editedRanges,
            textRows: textRows ?? AlignmentTextRows(lengths: rows.map { $0.sequence.utf16.count }),
            oldLength: alignment.length,
            newLength: alignmentLength,
            extendsToEnd: extendsToEnd
        )
        let sequenceKind: SequenceKind
        switch alignment.sequenceKind {
        case .nucleotide:
            sequenceKind = changedRows.allSatisfy {
                AlignmentParser.isNucleotideSequence(rows[$0.rowIndex].sequence)
            } ? .nucleotide : .aminoAcid
        case .aminoAcid:
            sequenceKind = AlignmentParser.inferSequenceKind(from: rows)
        }

        let editedAlignment = AlignmentData(
            format: alignment.format,
            rows: rows,
            length: alignmentLength,
            sequenceKind: sequenceKind
        )
        return AlignmentTextEditResult(alignment: editedAlignment, changedColumns: changedColumns)
    }

    nonisolated static func apply(
        text: String,
        editedRanges: [NSRange],
        alignmentLength: Int,
        to alignment: AlignmentData
    ) -> AlignmentTextEditResult? {
        guard alignmentLength >= 0 else { return nil }
        let textRows = AlignmentTextRows(text: text)
        guard textRows.ranges.count == alignment.rows.count else { return nil }
        let rowIndices = editedRanges.isEmpty
            ? Set(alignment.rows.indices)
            : Set(editedRanges.compactMap { textRows.position(at: $0.location)?.row })
        let source = text as NSString
        return apply(
            changedRows: rowIndices.map { index in
                AlignmentTextRowChange(rowIndex: index, sequence: source.substring(with: textRows.ranges[index]))
            },
            editedRanges: editedRanges,
            alignmentLength: alignmentLength,
            to: alignment,
            textRows: textRows
        )
    }

    nonisolated private static func changedColumnRange(
        editedRanges: [NSRange],
        textRows: AlignmentTextRows,
        oldLength: Int,
        newLength: Int,
        extendsToEnd: Bool
    ) -> Range<Int> {
        guard newLength > 0 else { return 0..<0 }
        var lower = newLength
        var upper = 0
        for range in editedRanges {
            guard let position = textRows.position(at: range.location) else { continue }
            let column = min(position.column, newLength - 1)
            lower = min(lower, column)
            upper = max(upper, column + max(range.length, 1))
        }
        guard lower < newLength else { return 0..<newLength }
        return lower..<(extendsToEnd || oldLength != newLength ? newLength : min(upper, newLength))
    }
}

enum SequenceKind: String, Sendable {
    case nucleotide = "Nucleotide"
    case aminoAcid = "Amino acid"
}

enum AlignmentFormat: String, Sendable {
    case fasta = "FASTA"
    case clustal = "CLUSTAL"
    case plainText = "Plain Text"
}

enum AlignmentParseError: LocalizedError {
    case unsupportedFormat

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return String(localized: "Input data is not in FASTA, CLUSTAL, MUSCLE, or plain-text sequence format.")
        }
    }
}

enum AlignmentSequenceInput {
    nonisolated static func isValidEditingReplacement(_ text: String, format: AlignmentFormat) -> Bool {
        if format == .clustal {
            return text.utf8.allSatisfy {
                switch $0 {
                case 65...90, 97...122, 45, 46, 42, 63: true // Letters, -, ., *, ?
                default: false
                }
            }
        }
        return text.utf8.allSatisfy { (33...126).contains($0) }
    }

    nonisolated static func canStoreEditedRow(_ sequence: String, format: AlignmentFormat) -> Bool {
        switch format {
        case .fasta:
            return sequence.utf8.first != 59 && sequence.utf8.first != 62 // ; and >
        case .clustal:
            return !sequence.isEmpty
        case .plainText:
            return true
        }
    }

    nonisolated static func canStoreEditedRows(_ rows: [AlignmentRow], format: AlignmentFormat) -> Bool {
        rows.allSatisfy { row in
            canStoreEditedRow(row.sequence, format: format)
                && (format != .clustal || !row.name.hasPrefix("#"))
        }
    }
}

enum AlignmentParser {
    nonisolated static func parse(_ text: String) throws -> AlignmentData {
        try Task.checkCancellation()
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return .empty }

        if firstContentLine(in: normalized)?.hasPrefix(">") == true {
            return normalize(rows: try parseFASTARows(normalized), format: .fasta)
        }
        if isCLUSTALHeader(normalized) {
            return try parseCLUSTAL(normalized)
        }
        return try parsePlainText(normalized)
    }

    nonisolated static func parseFASTARows(_ text: String) throws -> [AlignmentRow] {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard firstContentLine(in: normalized)?.hasPrefix(">") == true else {
            throw AlignmentParseError.unsupportedFormat
        }
        let lines = text.components(separatedBy: .newlines)
        var rows: [AlignmentRow] = []
        var currentName: String?
        var currentSequenceParts: [String] = []

        func commitCurrent() {
            guard let currentName else { return }
            let sequence = currentSequenceParts.joined()
            rows.append(AlignmentRow(name: currentName, sequence: sequence))
        }

        for rawLine in lines {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard !isFASTACommentLine(line) else { continue }
            if line.hasPrefix(">") {
                commitCurrent()
                let title = String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                currentName = title.isEmpty ? "Unnamed Sequence" : title
                currentSequenceParts = []
            } else {
                let cleaned = sanitizedSequenceText(from: line)
                currentSequenceParts.append(cleaned)
            }
        }

        commitCurrent()
        guard !rows.isEmpty else { throw AlignmentParseError.unsupportedFormat }
        return rows
    }

    nonisolated private static func parseCLUSTAL(_ text: String) throws -> AlignmentData {
        let lines = text.components(separatedBy: .newlines)
        var names: [String] = []
        var sequences: [String] = []
        var blockRowIndex = 0
        var hasSequenceRow = false

        for rawLine in lines.dropFirst() {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else {
                if hasSequenceRow {
                    blockRowIndex = 0
                }
                continue
            }
            if isCLUSTALConsensusLine(line) {
                continue
            }
            if isCLUSTALCommentLine(line) {
                continue
            }

            let columns = line.split(whereSeparator: \.isWhitespace)
            guard columns.count >= 2 else { continue }
            let name = String(columns[0])
            let chunk = sanitizedSequenceText(from: String(columns[1]))
            guard !chunk.isEmpty, AlignmentSequenceInput.isValidEditingReplacement(chunk, format: .clustal) else { continue }

            if blockRowIndex == names.count, names.count > 1, name == names[0] {
                blockRowIndex = 0
            }
            if blockRowIndex < names.count {
                guard names[blockRowIndex] == name else { continue }
                sequences[blockRowIndex] += chunk
            } else {
                names.append(name)
                sequences.append(chunk)
            }
            blockRowIndex += 1
            hasSequenceRow = true
        }

        let rows = zip(names, sequences).map { AlignmentRow(name: $0, sequence: $1) }
        guard !rows.isEmpty else { throw AlignmentParseError.unsupportedFormat }
        return normalize(rows: rows, format: .clustal)
    }

    nonisolated private static func isCLUSTALHeader(_ line: String) -> Bool {
        let uppercaseLine = line.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return uppercaseLine.hasPrefix("CLUSTAL") || uppercaseLine.hasPrefix("MUSCLE")
    }

    nonisolated private static func isCLUSTALConsensusLine(_ line: String) -> Bool {
        let characters = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !characters.isEmpty else { return false }
        return characters.allSatisfy { character in
            character == "*" || character == ":" || character == "." || character.isWhitespace
        }
    }

    nonisolated private static func isCLUSTALCommentLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#")
    }

    nonisolated private static func isFASTACommentLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(";")
    }

    nonisolated private static func firstContentLine(in text: String) -> String? {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !isFASTACommentLine($0) }
    }

    nonisolated private static func sanitizedSequenceText(from text: String) -> String {
        var output = String()
        output.reserveCapacity(text.utf8.count)
        var needsUnicodeFallback = false

        for byte in text.utf8 {
            switch byte {
            case 9, 10, 11, 12, 13, 32:
                continue
            case 33...126:
                output.append(Character(UnicodeScalar(byte)))
            default:
                needsUnicodeFallback = true
                break
            }
        }

        if !needsUnicodeFallback {
            return output
        }

        return sanitizedUnicodeSequenceText(from: text)
    }

    nonisolated private static func sanitizedUnicodeSequenceText(from text: String) -> String {
        let halfWidthText = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        var output = String()
        output.reserveCapacity(halfWidthText.utf8.count)

        for scalar in halfWidthText.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                continue
            }
            if scalar.value >= 33 && scalar.value <= 126 {
                output.append(Character(scalar))
            } else {
                output.append("?")
            }
        }

        return output
    }

    nonisolated private static func parsePlainText(_ text: String) throws -> AlignmentData {
        var rows: [AlignmentRow] = []
        for line in text.components(separatedBy: .newlines) {
            try Task.checkCancellation()
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            rows.append(
                AlignmentRow(
                    name: "Sequence \(rows.count + 1)",
                    sequence: sanitizedSequenceText(from: trimmed)
                )
            )
        }

        guard !rows.isEmpty else { throw AlignmentParseError.unsupportedFormat }
        return normalize(rows: rows, format: .plainText)
    }

    nonisolated static func normalize(rows: [AlignmentRow], format: AlignmentFormat) -> AlignmentData {
        let maxLength = rows.map { ($0.sequence as NSString).length }.max() ?? 0
        let normalizedRows = rows.enumerated().map { index, row in
            let cleanName = row.name.isEmpty ? "Sequence \(index + 1)" : row.name
            return AlignmentRow(id: row.id, name: cleanName, sequence: row.sequence)
        }
        return AlignmentData(
            format: format,
            rows: normalizedRows,
            length: maxLength,
            sequenceKind: inferSequenceKind(from: normalizedRows)
        )
    }

    // Parsed and editable sequences use printable ASCII.
    nonisolated private static let nucleotideBytes: [Bool] = {
        var allowed = Array(repeating: false, count: 256)
        for byte in "ACGTUNRYSWKMBDHVacgtunryswkmbdhv-.?".utf8 {
            allowed[Int(byte)] = true
        }
        return allowed
    }()

    nonisolated static func isNucleotideSequence(_ sequence: String) -> Bool {
        sequence.utf8.allSatisfy { nucleotideBytes[Int($0)] }
    }

    nonisolated static func inferSequenceKind(from rows: [AlignmentRow]) -> SequenceKind {
        rows.allSatisfy { isNucleotideSequence($0.sequence) } ? .nucleotide : .aminoAcid
    }
}

enum AlignmentSerializer {
    nonisolated private static let clustalBlockWidth = 60
    nonisolated private static let clustalNamePadding = 4

    nonisolated static func serialize(rows: [AlignmentRow], preferredFormat: AlignmentFormat) -> String {
        switch preferredFormat {
        case .fasta:
            return serializeFASTA(rows: rows)
        case .clustal:
            return serializeCLUSTAL(rows: rows)
        case .plainText:
            return serializePlainText(rows: rows)
        }
    }

    nonisolated static func characterCount(of alignment: AlignmentData) -> Int {
        let rows = alignment.rows
        let residueCount = rows.reduce(0) { $0 + $1.sequence.count }
        switch alignment.format {
        case .fasta:
            return residueCount + rows.reduce(0) { $0 + (">" + $1.name).count + 2 }
        case .plainText:
            return residueCount + rows.count
        case .clustal:
            guard !rows.isEmpty else { return "CLUSTAL\n".count }
            let names = rows.map { sanitizedCLUSTALName($0.name) }
            let nameWidth = clustalNameWidth(names)
            let nameCount = names.reduce(0) { count, name in
                count + name.padding(toLength: nameWidth, withPad: " ", startingAt: 0).count
            }
            let length = rows.map { $0.sequence.count }.max() ?? 0
            let blockCount = (max(length, 1) - 1) / clustalBlockWidth + 1
            return "CLUSTAL\n\n".count + residueCount + blockCount * (nameCount + rows.count + 1)
        }
    }

    nonisolated private static func clustalNameWidth(_ names: [String]) -> Int {
        (names.map(\.count).max() ?? 0) + clustalNamePadding
    }

    nonisolated private static func serializeFASTA(rows: [AlignmentRow]) -> String {
        var output = ""
        let sequenceLength = rows.reduce(0) { $0 + $1.sequence.count }
        output.reserveCapacity(sequenceLength + (rows.count * 16))

        for row in rows {
            output += ">"
            output += row.name
            output += "\n"
            output += row.sequence
            output += "\n"
        }
        return output
    }

    nonisolated private static func serializePlainText(rows: [AlignmentRow]) -> String {
        guard !rows.isEmpty else { return "" }
        return rows.map(\.sequence).joined(separator: "\n") + "\n"
    }

    nonisolated private static func serializeCLUSTAL(rows: [AlignmentRow]) -> String {
        guard !rows.isEmpty else { return "CLUSTAL\n" }

        let serializedRows = rows.map {
            AlignmentRow(name: sanitizedCLUSTALName($0.name), sequence: $0.sequence)
        }
        let alignmentLength = serializedRows.map(\.sequence.count).max() ?? 0
        let nameColumnWidth = clustalNameWidth(serializedRows.map(\.name))

        var output = "CLUSTAL\n\n"
        for blockStart in stride(from: 0, to: max(alignmentLength, 1), by: clustalBlockWidth) {
            let blockEnd = min(blockStart + clustalBlockWidth, alignmentLength)
            for row in serializedRows {
                let chunk = sequenceChunk(row.sequence, start: blockStart, end: blockEnd)
                output += row.name.padding(toLength: nameColumnWidth, withPad: " ", startingAt: 0)
                output += chunk
                output += "\n"
            }
            output += "\n"
        }
        return output
    }

    nonisolated private static func sequenceChunk(_ sequence: String, start: Int, end: Int) -> String {
        guard start < end else { return "" }
        let source = sequence as NSString
        guard start < source.length else { return "" }
        let length = max(min(end, source.length) - start, 0)
        return source.substring(with: NSRange(location: start, length: length))
    }

    nonisolated private static func sanitizedCLUSTALName(_ name: String) -> String {
        let sanitized = name.map { character in
            character.isWhitespace ? "_" : character
        }
        let output = String(sanitized)
        return output.isEmpty ? "Sequence" : output
    }
}

enum AlignmentSelectionExporter {
    nonisolated static func selectedFASTAString(
        text: String,
        rowNames: [String],
        textRows: AlignmentTextRows,
        selectedRanges: [NSRange]
    ) -> String? {
        let text = text as NSString
        let textLength = text.length
        guard textLength > 0, textLength == textRows.textLength else { return nil }

        var selectedColumnsByRow: [Int: Set<Int>] = [:]
        for range in selectedRanges {
            textRows.forEachIntersection(in: range) { row, columns in
                selectedColumnsByRow[row, default: []].formUnion(columns)
            }
        }

        let rows = selectedColumnsByRow.keys.sorted().compactMap { row -> AlignmentRow? in
            guard row >= 0 else { return nil }
            let rowStart = textRows.ranges[row].location
            guard rowStart < textLength else { return nil }
            let selectedColumns = selectedColumnsByRow[row, default: []].sorted()
            guard !selectedColumns.isEmpty else { return nil }

            var sequence = ""
            sequence.reserveCapacity(selectedColumns.count)
            for column in selectedColumns {
                let location = rowStart + column
                guard location < textLength else { continue }
                sequence += text.substring(with: NSRange(location: location, length: 1))
            }
            guard !sequence.isEmpty else { return nil }
            let name = rowNames.indices.contains(row) ? rowNames[row] : "Sequence \(row + 1)"
            let startColumn = (selectedColumns.first ?? 0) + 1
            let endColumn = (selectedColumns.last ?? 0) + 1
            return AlignmentRow(name: "\(name) [\(startColumn)-\(endColumn)]", sequence: sequence)
        }

        guard !rows.isEmpty else { return nil }
        return AlignmentSerializer.serialize(rows: rows, preferredFormat: .fasta)
    }
}

enum AlignmentColumnEditor {
    struct RowEdit: Sendable {
        let row: Int
        let column: Int
        let length: Int
        let replacement: String

        init(row: Int, column: Int, length: Int, replacement: String) {
            self.row = row
            self.column = column
            self.length = length
            self.replacement = replacement
        }
    }

    nonisolated static func hasTrailingGaps(in rows: [AlignmentRow]) -> Bool {
        rows.contains { row in
            guard let last = row.sequence.unicodeScalars.last else { return false }
            return isGap(last)
        }
    }

    nonisolated static func trimmingTrailingGaps(from rows: [AlignmentRow]) -> [AlignmentRow]? {
        var didTrim = false
        let trimmedRows = rows.map { row in
            let trimmedSequence = trimmingTrailingGaps(in: row.sequence)
            if trimmedSequence != row.sequence {
                didTrim = true
            }
            return AlignmentRow(id: row.id, name: row.name, sequence: trimmedSequence)
        }
        return didTrim ? trimmedRows : nil
    }

    nonisolated static func replacingRowsOnly(in sequences: [String], edits: [RowEdit]) -> (sequences: [String], length: Int)? {
        guard !sequences.isEmpty, !edits.isEmpty else { return nil }

        var editedSequences = sequences
        let editsByRow = Dictionary(grouping: edits) { $0.row }
        for (row, rowEdits) in editsByRow {
            guard editedSequences.indices.contains(row) else { continue }
            let sortedEdits = rowEdits.sorted {
                if $0.column == $1.column { return $0.length > $1.length }
                return $0.column > $1.column
            }
            for edit in sortedEdits {
                replaceCharacters(
                    in: &editedSequences[row],
                    column: edit.column,
                    length: edit.length,
                    with: edit.replacement
                )
            }
        }

        let maxLength = editedSequences.map { ($0 as NSString).length }.max() ?? 0
        let paddedSequences = editedSequences.map { sequence in
            let paddingCount = maxLength - sequence.utf16.count
            return sequence + String(repeating: "-", count: max(paddingCount, 0))
        }
        return (paddedSequences, maxLength)
    }

    nonisolated static func insertingGapColumn(in rows: [AlignmentRow], column: Int, maintainsRowLengths: Bool = false) -> [AlignmentRow]? {
        guard !rows.isEmpty else { return nil }
        let maxLength = rows.map { ($0.sequence as NSString).length }.max() ?? 0
        guard column >= 0, column <= maxLength else { return nil }

        return rows.map { row in
            var sequence = row.sequence
            guard maintainsRowLengths || column <= sequence.utf16.count else { return row }
            let paddingCount = maintainsRowLengths ? maxLength - sequence.utf16.count : 0
            if paddingCount > 0 {
                sequence += String(repeating: "-", count: paddingCount)
            }
            insertCharacters("-", in: &sequence, column: column)
            return AlignmentRow(id: row.id, name: row.name, sequence: sequence)
        }
    }

    nonisolated static func removingAllGapColumns(from rows: [AlignmentRow], length: Int) -> [AlignmentRow]? {
        guard let keepColumns = removableAllGapColumnMask(rows: rows, length: length) else { return nil }
        let keptColumnCount = keepColumns.filter(\.self).count
        return rows.map { row in
            AlignmentRow(
                id: row.id,
                name: row.name,
                sequence: sequence(row.sequence, keepingColumns: keepColumns, keptColumnCount: keptColumnCount)
            )
        }
    }

    nonisolated private static func removableAllGapColumnMask(rows: [AlignmentRow], length: Int) -> [Bool]? {
        guard !rows.isEmpty, length > 0 else { return nil }

        let sequences = rows.map { $0.sequence as NSString }
        var keepColumns = Array(repeating: true, count: length)
        var removedCount = 0

        for column in 0..<length {
            let isAllGap = sequences.allSatisfy { sequence in
                guard column < sequence.length else { return true }
                return isGap(sequence.character(at: column))
            }
            if isAllGap {
                keepColumns[column] = false
                removedCount += 1
            }
        }

        guard removedCount > 0, removedCount < length else { return nil }
        return keepColumns
    }

    nonisolated private static func sequence(_ sequence: String, keepingColumns keepColumns: [Bool], keptColumnCount: Int) -> String {
        let source = sequence as NSString
        var result = ""
        result.reserveCapacity(keptColumnCount)
        for (column, shouldKeep) in keepColumns.enumerated() where shouldKeep {
            guard column < source.length else { continue }
            result += source.substring(with: NSRange(location: column, length: 1))
        }
        return result
    }

    nonisolated private static func trimmingTrailingGaps(in sequence: String) -> String {
        let scalars = sequence.unicodeScalars
        var endIndex = scalars.endIndex
        while endIndex > scalars.startIndex {
            let previousIndex = scalars.index(before: endIndex)
            guard isGap(scalars[previousIndex]) else { break }
            endIndex = previousIndex
        }
        return String(scalars[..<endIndex])
    }

    nonisolated private static func replaceCharacters(in sequence: inout String, column: Int, length: Int, with replacement: String) {
        let source = sequence as NSString
        let start = min(max(column, 0), source.length)
        let safeLength = min(max(length, 0), source.length - start)
        sequence = source.replacingCharacters(in: NSRange(location: start, length: safeLength), with: replacement)
    }

    nonisolated private static func insertCharacters(_ insertion: String, in sequence: inout String, column: Int) {
        replaceCharacters(in: &sequence, column: column, length: 0, with: insertion)
    }

    nonisolated private static func isGap(_ scalar: UnicodeScalar) -> Bool {
        scalar.value == 45 || scalar.value == 46
    }

    nonisolated private static func isGap(_ residue: UInt16) -> Bool {
        residue == 45 || residue == 46
    }
}
