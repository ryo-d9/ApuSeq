import AppKit

final class AlignmentViewportSequenceTextView: NSTextView {
    private struct SelectionState {
        let selectedRanges: [NSValue]
        let columnSelectionRanges: [NSRange]
        let columnSelectionAnchor: Int?
        let columnSelectionWidth: Int
        let alignmentLength: Int
    }

    private struct TextPatch {
        let oldRange: NSRange
        let newRange: NSRange
        let oldText: String
        let newText: String
    }

    var onAddVerticalCursor: ((Int) -> Bool)?
    var onAddSequence: (() -> Void)?
    var canAddSequenceFromMenu = true
    var rows: [AlignmentRow] = []
    var columnSelectionAnchor: Int?
    var columnSelectionWidth: Int = 1
    var columnSelectionRanges: [NSRange] = []
    private var pendingEditedRanges: [NSRange] = []

    var alignmentLength = 0
    var maintainsRowLengths = false
    var alignmentFormat: AlignmentFormat = .plainText
    private(set) var textRows = AlignmentTextRows(lengths: [])
    private(set) var editedRowLengthsChanged = false
    private var identityByColumn: [Float] = []
    private var majorityResidueByColumn: [UInt8] = []
    private var backgroundMode: AlignmentBackgroundMode = .residue
    private var referenceSequenceForBackground: String?
    private var referenceTextForBackground: NSString?
    private var identityColorThreshold = 0.5

    func replaceAlignmentText(_ text: String, textRows: AlignmentTextRows) {
        guard let textStorage else { return }
        self.textRows = textRows
        let font = font ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textStorage.beginEditing()
        textStorage.replaceCharacters(
            in: NSRange(location: 0, length: textStorage.length),
            with: text
        )
        textStorage.setAttributes(
            [
                .font: font,
                .foregroundColor: NSColor.labelColor
            ],
            range: NSRange(location: 0, length: textStorage.length)
        )
        textStorage.endEditing()
    }

    func applyAlignmentReplacement(_ replacement: String, to ranges: [NSRange]) {
        guard let textStorage else { return }
        guard !ranges.isEmpty else { return }
        guard AlignmentSequenceInput.isValidEditingReplacement(replacement, format: alignmentFormat) else {
            NSSound.beep()
            return
        }

        let previousSelection = captureSelectionState()
        let oldLength = alignmentLength
        let edits = normalizedEdits(from: ranges)
        guard !edits.isEmpty else { return }

        let replacementLength = (replacement as NSString).length
        let sourceText = textStorage.string as NSString
        var editedSequences: [Int: String] = [:]
        let editsByRow = Dictionary(grouping: edits, by: \.row)
        for (row, rowEdits) in editsByRow {
            let sequenceRange = textRows.ranges[row]
            let sequence = NSMutableString(string: sourceText.substring(with: sequenceRange))
            for edit in rowEdits.sorted(by: { $0.column > $1.column }) {
                sequence.replaceCharacters(
                    in: NSRange(location: edit.column, length: edit.length),
                    with: replacement
                )
            }
            if maintainsRowLengths, sequence.length > oldLength {
                // Reuse only gaps in the untouched suffix so a pasted gap is kept.
                let lastEditedColumn = rowEdits.map { $0.column + $0.length }.max() ?? 0
                let availableSuffix = sequenceRange.length - lastEditedColumn
                let maximumRemoval = min(sequence.length - oldLength, availableSuffix)
                var removalCount = 0
                while removalCount < maximumRemoval,
                      sequence.character(at: sequence.length - removalCount - 1) == 45 {
                    removalCount += 1
                }
                if removalCount > 0 {
                    sequence.deleteCharacters(in: NSRange(
                        location: sequence.length - removalCount,
                        length: removalCount
                    ))
                }
            }
            editedSequences[row] = sequence as String
        }

        let editedLength = editedSequences.values.map { $0.utf16.count }.max() ?? 0
        var targetLength = max(oldLength, editedLength)
        if maintainsRowLengths, replacement.isEmpty, oldLength > 1 {
            targetLength = lengthAfterTrimmingNewTrailingGaps(
                from: sourceText,
                editedSequences: editedSequences,
                oldLength: oldLength
            )
        }
        let affectedRows = maintainsRowLengths && targetLength != oldLength
            ? Array(textRows.ranges.indices)
            : editedSequences.keys.sorted()
        var patches: [TextPatch] = []
        var offsetChange = 0
        for row in affectedRows {
            let range = textRows.ranges[row]
            let newLineStart = range.location + offsetChange
            let patch: TextPatch?
            if var newSequence = editedSequences[row] {
                if maintainsRowLengths {
                    let lengthChange = targetLength - newSequence.utf16.count
                    if lengthChange < 0 {
                        newSequence.removeLast(-lengthChange)
                    } else {
                        newSequence += String(repeating: "-", count: lengthChange)
                    }
                }
                guard AlignmentSequenceInput.canStoreEditedRow(newSequence, format: alignmentFormat) else {
                    NSSound.beep()
                    return
                }
                patch = textPatch(
                    from: sourceText.substring(with: range),
                    to: newSequence,
                    oldLineStart: range.location,
                    newLineStart: newLineStart
                )
            } else {
                let sharedLength = min(range.length, targetLength)
                let oldRange = NSRange(location: range.location + sharedLength, length: range.length - sharedLength)
                let newRange = NSRange(location: newLineStart + sharedLength, length: targetLength - sharedLength)
                patch = TextPatch(
                    oldRange: oldRange,
                    newRange: newRange,
                    oldText: sourceText.substring(with: oldRange),
                    newText: String(repeating: "-", count: newRange.length)
                )
            }
            if let patch {
                patches.append(patch)
                offsetChange += patch.newRange.length - patch.oldRange.length
            }
        }
        guard !patches.isEmpty else { return }
        apply(patches, direction: .forward)
        let newSelections = edits.compactMap { edit in
            textRows.range(row: edit.row, column: edit.column + replacementLength)
        }
        setSelectedRanges(
            newSelections.map(NSValue.init(range:)),
            affinity: .downstream,
            stillSelecting: false
        )
        columnSelectionRanges = newSelections.count > 1 ? newSelections : []
        let nextSelection = captureSelectionState()
        registerPatchUndo(
            patches,
            restoreSelection: previousSelection,
            inverseSelection: nextSelection,
            actionName: String(localized: "Edit")
        )
        didChangeText()
    }

    private func lengthAfterTrimmingNewTrailingGaps(
        from sourceText: NSString,
        editedSequences: [Int: String],
        oldLength: Int
    ) -> Int {
        // Shortened rows are treated as padded to the previous width for this comparison.
        // Keep at least one column, including when the edit removes the last residue.
        var newTrailingGaps = oldLength
        for (row, range) in textRows.ranges.enumerated() {
            if let sequence = editedSequences[row] {
                let text = sequence as NSString
                let padding = oldLength - text.length
                newTrailingGaps = min(newTrailingGaps, padding + trailingGapCount(
                    in: text,
                    range: NSRange(location: 0, length: text.length),
                    limit: max(newTrailingGaps - padding, 0)
                ))
            } else {
                newTrailingGaps = trailingGapCount(in: sourceText, range: range, limit: newTrailingGaps)
            }
            if newTrailingGaps == 0 { return oldLength }
        }

        var oldTrailingGaps = newTrailingGaps
        for range in textRows.ranges {
            oldTrailingGaps = trailingGapCount(in: sourceText, range: range, limit: oldTrailingGaps)
            if oldTrailingGaps == 0 { break }
        }
        return max(1, oldLength - (newTrailingGaps - oldTrailingGaps))
    }

    private func trailingGapCount(in text: NSString, range: NSRange, limit: Int) -> Int {
        let end = NSMaxRange(range)
        let maximum = min(range.length, limit)
        var count = 0
        while count < maximum,
              normalizedResidueCode(text.character(at: end - count - 1)) == 45 {
            count += 1
        }
        return count
    }

    private func captureSelectionState() -> SelectionState {
        SelectionState(
            selectedRanges: selectedRanges,
            columnSelectionRanges: columnSelectionRanges,
            columnSelectionAnchor: columnSelectionAnchor,
            columnSelectionWidth: columnSelectionWidth,
            alignmentLength: alignmentLength
        )
    }

    private func applySelectionState(_ state: SelectionState) {
        alignmentLength = state.alignmentLength
        setSelectedRanges(state.selectedRanges, affinity: .downstream, stillSelecting: false)
        columnSelectionRanges = state.columnSelectionRanges
        columnSelectionAnchor = state.columnSelectionAnchor
        columnSelectionWidth = state.columnSelectionWidth
    }

    private enum PatchDirection {
        case forward
        case reverse
    }

    private func apply(_ patches: [TextPatch], direction: PatchDirection) {
        guard let textStorage else { return }
        let changes = patches.compactMap { patch -> (row: Int, delta: Int)? in
            let delta = patch.newRange.length - patch.oldRange.length
            guard delta != 0 else { return nil }
            let source = direction == .forward ? patch.oldRange : patch.newRange
            guard let row = textRows.position(at: source.location)?.row else { return nil }
            return (row, direction == .forward ? delta : -delta)
        }
        editedRowLengthsChanged = !changes.isEmpty
        if editedRowLengthsChanged {
            var lengths = textRows.ranges.map(\.length)
            for change in changes {
                lengths[change.row] += change.delta
            }
            textRows = AlignmentTextRows(lengths: lengths)
            alignmentLength = lengths.max() ?? 0
        }
        textStorage.beginEditing()
        for patch in patches.reversed() {
            switch direction {
            case .forward:
                textStorage.replaceCharacters(in: patch.oldRange, with: patch.newText)
            case .reverse:
                textStorage.replaceCharacters(in: patch.newRange, with: patch.oldText)
            }
        }
        textStorage.endEditing()
        switch direction {
        case .forward:
            pendingEditedRanges = patches.map(\.newRange)
        case .reverse:
            pendingEditedRanges = patches.map(\.oldRange)
        }
    }

    func consumeEditedRanges() -> [NSRange] {
        defer { pendingEditedRanges = [] }
        return pendingEditedRanges
    }

    func editedRowChanges(for editedRanges: [NSRange]) -> [AlignmentTextRowChange] {
        guard let textStorage, alignmentLength >= 0 else { return [] }
        let rowIndices = Set(editedRanges.compactMap { textRows.position(at: $0.location)?.row })
        let text = textStorage.string as NSString
        return rowIndices.sorted().map { row in
            AlignmentTextRowChange(
                rowIndex: row,
                sequence: text.substring(
                    with: textRows.ranges[row]
                )
            )
        }
    }

    private func registerPatchUndo(
        _ patches: [TextPatch],
        restoreSelection: SelectionState,
        inverseSelection: SelectionState,
        actionName: String
    ) {
        guard allowsUndo, let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            target.apply(patches, direction: .reverse)
            target.applySelectionState(restoreSelection)
            target.registerPatchRedo(
                patches,
                restoreSelection: inverseSelection,
                inverseSelection: restoreSelection,
                actionName: actionName
            )
            target.didChangeText()
        }
        undoManager.setActionName(actionName)
    }

    private func registerPatchRedo(
        _ patches: [TextPatch],
        restoreSelection: SelectionState,
        inverseSelection: SelectionState,
        actionName: String
    ) {
        guard allowsUndo, let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            target.apply(patches, direction: .forward)
            target.applySelectionState(restoreSelection)
            target.registerPatchUndo(
                patches,
                restoreSelection: inverseSelection,
                inverseSelection: restoreSelection,
                actionName: actionName
            )
            target.didChangeText()
        }
        undoManager.setActionName(actionName)
    }

    private func textPatches(from oldLines: [String], to newLines: [String]) -> [TextPatch] {
        guard oldLines.count == newLines.count else { return [] }
        var patches: [TextPatch] = []
        var oldLineStart = 0
        var newLineStart = 0

        for (oldLine, newLine) in zip(oldLines, newLines) {
            let oldText = oldLine as NSString
            let newText = newLine as NSString
            let commonPrefix = commonPrefixLength(oldText, newText)
            let commonSuffix = commonSuffixLength(oldText, newText, excludingPrefix: commonPrefix)
            let oldLength = oldText.length - commonPrefix - commonSuffix
            let newLength = newText.length - commonPrefix - commonSuffix

            if oldLength > 0 || newLength > 0 {
                patches.append(
                    TextPatch(
                        oldRange: NSRange(location: oldLineStart + commonPrefix, length: oldLength),
                        newRange: NSRange(location: newLineStart + commonPrefix, length: newLength),
                        oldText: oldText.substring(with: NSRange(location: commonPrefix, length: oldLength)),
                        newText: newText.substring(with: NSRange(location: commonPrefix, length: newLength))
                    )
                )
            }

            oldLineStart += oldText.length + 1
            newLineStart += newText.length + 1
        }
        return patches
    }

    private func textPatch(
        from oldLine: String,
        to newLine: String,
        oldLineStart: Int,
        newLineStart: Int
    ) -> TextPatch? {
        let oldText = oldLine as NSString
        let newText = newLine as NSString
        let commonPrefix = commonPrefixLength(oldText, newText)
        let commonSuffix = commonSuffixLength(oldText, newText, excludingPrefix: commonPrefix)
        let oldLength = oldText.length - commonPrefix - commonSuffix
        let newLength = newText.length - commonPrefix - commonSuffix
        guard oldLength > 0 || newLength > 0 else { return nil }
        return TextPatch(
            oldRange: NSRange(location: oldLineStart + commonPrefix, length: oldLength),
            newRange: NSRange(location: newLineStart + commonPrefix, length: newLength),
            oldText: oldText.substring(with: NSRange(location: commonPrefix, length: oldLength)),
            newText: newText.substring(with: NSRange(location: commonPrefix, length: newLength))
        )
    }

    private func commonPrefixLength(_ first: NSString, _ second: NSString) -> Int {
        let maximum = min(first.length, second.length)
        var length = 0
        while length < maximum, first.character(at: length) == second.character(at: length) {
            length += 1
        }
        return length
    }

    private func commonSuffixLength(_ first: NSString, _ second: NSString, excludingPrefix prefix: Int) -> Int {
        let maximum = min(first.length, second.length) - prefix
        var length = 0
        while length < maximum,
              first.character(at: first.length - length - 1) == second.character(at: second.length - length - 1) {
            length += 1
        }
        return length
    }

    private func normalizedEdits(from ranges: [NSRange]) -> [AlignmentColumnEditor.RowEdit] {
        ranges.compactMap { range in
            guard let position = textRows.position(at: range.location) else { return nil }
            let length = min(range.length, textRows.ranges[position.row].length - position.column)
            return AlignmentColumnEditor.RowEdit(
                row: position.row,
                column: position.column,
                length: length,
                replacement: ""
            )
        }
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard isEditable else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        let ranges = columnSelectionRanges
        guard ranges.count > 1 else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }

        let replacement: String
        if let attributed = insertString as? NSAttributedString {
            replacement = attributed.string
        } else if let string = insertString as? String {
            replacement = string
        } else {
            replacement = "\(insertString)"
        }

        applyAlignmentReplacement(replacement, to: ranges)
    }

    @objc func selectColumnUp(_ sender: Any?) {
        _ = onAddVerticalCursor?(-1)
    }

    @objc func selectColumnDown(_ sender: Any?) {
        _ = onAddVerticalCursor?(1)
    }

    @objc func insertGapColumn(_ sender: Any?) {
        guard isEditable else { return }
        guard let textStorage else { return }
        let text = textStorage.string as NSString
        let lines = textRows.ranges.map { text.substring(with: $0) }
        guard !lines.isEmpty, alignmentLength > 0 else {
            NSSound.beep()
            return
        }

        guard let position = textRows.position(at: selectedRange().location) else { return }
        let (row, column) = position

        let previousSelection = captureSelectionState()
        let rows = lines.enumerated().map { index, sequence in
            AlignmentRow(name: "Row \(index + 1)", sequence: sequence)
        }
        guard let editedRows = AlignmentColumnEditor.insertingGapColumn(in: rows, column: column, maintainsRowLengths: maintainsRowLengths) else {
            NSSound.beep()
            return
        }

        let editedSequences = editedRows.map(\.sequence)
        let patches = textPatches(from: lines, to: editedSequences)
        guard !patches.isEmpty else { return }
        apply(patches, direction: .forward)
        if let selection = textRows.range(row: row, column: column + 1) {
            setSelectedRange(selection)
        }
        columnSelectionRanges = []
        columnSelectionAnchor = nil
        let nextSelection = captureSelectionState()
        registerPatchUndo(
            patches,
            restoreSelection: previousSelection,
            inverseSelection: nextSelection,
            actionName: AppStrings.insertGapColumn
        )
        didChangeText()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isControlShift = flags.contains([.control, .shift]) && !flags.contains(.command) && !flags.contains(.option)
        if isControlShift {
            if event.keyCode == 126, onAddVerticalCursor?(-1) == true { return }
            if event.keyCode == 125, onAddVerticalCursor?(1) == true { return }
        }
        super.keyDown(with: event)
    }

    override func doCommand(by selector: Selector) {
        let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        let isControlShift = flags.contains([.control, .shift]) && !flags.contains(.command) && !flags.contains(.option)
        if isControlShift {
            if selector == #selector(moveUp(_:)), onAddVerticalCursor?(-1) == true { return }
            if selector == #selector(moveDown(_:)), onAddVerticalCursor?(1) == true { return }
            if selector == #selector(moveUpAndModifySelection(_:)), onAddVerticalCursor?(-1) == true { return }
            if selector == #selector(moveDownAndModifySelection(_:)), onAddVerticalCursor?(1) == true { return }
        }
        super.doCommand(by: selector)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu(title: AppStrings.sequenceMenu)
        if canCopySelectionAsFASTA {
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            let copySelectionItem = NSMenuItem(title: AppStrings.copySelectionAsFASTA, action: #selector(copySelectionAsFASTA(_:)), keyEquivalent: "")
            copySelectionItem.target = self
            menu.addItem(copySelectionItem)
        }
        guard isEditable && canAddSequenceFromMenu else { return menu }
        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        let addItem = NSMenuItem(title: AppStrings.addSequence, action: #selector(addSequenceFromMenu(_:)), keyEquivalent: "")
        addItem.target = self
        menu.addItem(addItem)
        return menu
    }

    @objc private func addSequenceFromMenu(_ sender: NSMenuItem) {
        onAddSequence?()
    }

    @objc func copySelectionAsFASTA(_ sender: Any?) {
        guard let fasta = AlignmentSelectionExporter.selectedFASTAString(
            text: string,
            rowNames: rows.map(\.name),
            alignmentLength: alignmentLength,
            selectedRanges: selectedRanges.map(\.rangeValue)
        ), !fasta.isEmpty else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(fasta, forType: .string)
    }

    private var canCopySelectionAsFASTA: Bool {
        selectedRanges.contains { $0.rangeValue.length > 0 } && alignmentLength > 0
    }

    func updateAlignmentDisplay(
        alignmentLength: Int,
        identityByColumn: [Float],
        majorityResidueByColumn: [UInt8],
        backgroundMode: AlignmentBackgroundMode,
        referenceSequenceForBackground: String?,
        identityColorThreshold: Double
    ) {
        let effectiveAlignmentLength = alignmentLength
        let needsRedraw =
            self.alignmentLength != effectiveAlignmentLength ||
            self.identityByColumn.count != identityByColumn.count ||
            self.majorityResidueByColumn.count != majorityResidueByColumn.count ||
            self.backgroundMode != backgroundMode ||
            self.referenceSequenceForBackground != referenceSequenceForBackground ||
            abs(self.identityColorThreshold - identityColorThreshold) > 0.001
        self.alignmentLength = effectiveAlignmentLength
        self.identityByColumn = identityByColumn
        self.majorityResidueByColumn = majorityResidueByColumn
        self.backgroundMode = backgroundMode
        self.referenceSequenceForBackground = referenceSequenceForBackground
        self.referenceTextForBackground = referenceSequenceForBackground.map { $0 as NSString }
        self.identityColorThreshold = identityColorThreshold
        if needsRedraw {
            needsDisplay = true
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard backgroundMode != .none else { return }
        guard alignmentLength > 0 else { return }
        guard let font else { return }

        let charWidth = max(("M" as NSString).size(withAttributes: [.font: font]).width, 1)
        let lineHeight = alignmentLineHeight(for: font)
        let inset = textContainerInset
        let text = string as NSString
        guard !textRows.ranges.isEmpty else { return }

        let visibleMinY = max(rect.minY - inset.height, 0)
        let visibleMaxY = max(rect.maxY - inset.height, 0)
        let firstRow = max(Int(floor(visibleMinY / lineHeight)), 0)
        let lastRow = min(Int(ceil(visibleMaxY / lineHeight)), textRows.ranges.count - 1)
        let firstColumn = max(Int(floor((rect.minX - inset.width) / charWidth)), 0)
        let lastColumn = min(Int(ceil((rect.maxX - inset.width) / charWidth)), alignmentLength - 1)
        guard firstRow <= lastRow, firstColumn <= lastColumn else { return }

        for row in firstRow...lastRow {
            let rowRange = textRows.ranges[row]
            let rowEndColumn = min(lastColumn, rowRange.length - 1)
            guard firstColumn <= rowEndColumn else { continue }
            var runStart: Int?
            var runColor: NSColor?

            func flushRun(endColumn: Int) {
                guard let start = runStart, let color = runColor, endColumn > start else { return }
                color.setFill()
                let runRect = NSRect(
                    x: inset.width + CGFloat(start) * charWidth,
                    y: inset.height + CGFloat(row) * lineHeight,
                    width: CGFloat(endColumn - start) * charWidth,
                    height: lineHeight
                )
                runRect.fill()
            }

            for column in firstColumn...rowEndColumn {
                guard let color = backgroundColor(in: text, at: rowRange.location + column, column: column) else {
                    flushRun(endColumn: column)
                    runStart = nil
                    runColor = nil
                    continue
                }
                if runStart == nil {
                    runStart = column
                    runColor = color
                } else if color != runColor {
                    flushRun(endColumn: column)
                    runStart = column
                    runColor = color
                }
            }
            flushRun(endColumn: rowEndColumn + 1)
        }
    }

    private func backgroundColor(in text: NSString, at textIndex: Int, column: Int) -> NSColor? {
        switch backgroundMode {
        case .none:
            return nil
        case .residue:
            return ResiduePalette.backgroundColor(for: text.character(at: textIndex))
        case .minority:
            let residue = normalizedResidueCode(text.character(at: textIndex))
            guard let majorityResidue = majorityResidueByColumn[safe: column], majorityResidue != 0 else { return nil }
            guard residue != UInt16(majorityResidue) else { return nil }
            return ResiduePalette.backgroundColor(for: residue)
        case .reference:
            guard let referenceTextForBackground, column < referenceTextForBackground.length else { return nil }
            return ReferenceDifferencePalette.backgroundColor(
                for: text.character(at: textIndex),
                referenceResidue: referenceTextForBackground.character(at: column)
            )
        case .identity:
            return identityByColumn[safe: column].flatMap {
                IdentityPalette.backgroundColor(for: $0, threshold: identityColorThreshold)
            }
        }
    }
}
