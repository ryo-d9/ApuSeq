//
//  ApuSeqDocument.swift
//  ApuSeq
//
//  Created by Ryo A Suda on 2026/04/27.
//

import Combine
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

@Observable
final class ApuSeqDocument: ReferenceFileDocument, @unchecked Sendable {
    enum Snapshot: Sendable {
        case rawText(String)
        case alignment(AlignmentData)

        var isEmpty: Bool {
            switch self {
            case .rawText(let text): text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .alignment(let alignment): alignment.rows.isEmpty
            }
        }

        var characterCount: Int {
            switch self {
            case .rawText(let text): text.count
            case .alignment(let alignment): AlignmentSerializer.characterCount(of: alignment)
            }
        }
    }

    // ReferenceFileDocument still requires ObservableObject; Observation drives SwiftUI reads.
    @ObservationIgnored
    let objectWillChange = ObservableObjectPublisher()

    private let lock = NSLock()
    @ObservationIgnored private var storage: Snapshot
    private(set) var restorationVersion = 0

    var content: Snapshot {
        access(keyPath: \.content)
        return lock.withLock { storage }
    }

    init(rawText: String = "") {
        storage = .rawText(rawText)
    }

    func replaceContent(with snapshot: Snapshot) {
        objectWillChange.send()
        withMutation(keyPath: \.content) {
            lock.withLock { storage = snapshot }
        }
    }

    func restoreContent(_ snapshot: Snapshot) {
        replaceContent(with: snapshot)
        restorationVersion += 1
    }

    // Keep runtime type handling aligned with Info.plist declarations.
    static let readableContentTypes: [UTType] = [
        .fasta,
        .clustal,
        .plainText,
        .text
    ]

    static let writableContentTypes: [UTType] = [
        .fasta,
        .clustal,
        .plainText
    ]

    required init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let decoded = TextDecoding.decode(data) ?? String(decoding: data, as: UTF8.self)
        storage = .rawText(decoded)
    }

    func snapshot(contentType: UTType) throws -> Snapshot {
        lock.withLock { storage }
    }

    func fileWrapper(snapshot: Snapshot, configuration: WriteConfiguration) throws -> FileWrapper {
        let text: String
        switch snapshot {
        case .rawText(let rawText):
            text = rawText
        case .alignment(let alignment):
            text = AlignmentSerializer.serialize(
                rows: alignment.rows,
                preferredFormat: alignment.format
            )
        }
        let data = Data(text.utf8)
        return .init(regularFileWithContents: data)
    }
}

extension UTType {
    static let fasta = UTType("org.fasta") ?? UTType(importedAs: "org.fasta")
    static let clustal = UTType("org.clustal") ?? UTType(importedAs: "org.clustal")
}
