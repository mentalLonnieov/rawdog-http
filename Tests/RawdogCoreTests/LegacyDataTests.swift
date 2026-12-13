import Foundation
import Testing
@testable import RawdogCore

@Suite("Data from the Postwoman name")
struct LegacyDataTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RawdogLegacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func copiesTheOldFolderOnceAndKeepsIt() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent(PersistenceStore.legacyDirectoryName)
        let current = root.appendingPathComponent(PersistenceStore.directoryName)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: legacy.appendingPathComponent("collections.json"))

        #expect(PersistenceStore.adoptLegacyData(from: legacy, into: current))
        #expect(FileManager.default.fileExists(atPath: current.appendingPathComponent("collections.json").path))
        #expect(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("collections.json").path))

        // Once the new folder exists, the old one is never copied over it again.
        try Data("[1]".utf8).write(to: legacy.appendingPathComponent("collections.json"))
        #expect(!PersistenceStore.adoptLegacyData(from: legacy, into: current))
        #expect(try Data(contentsOf: current.appendingPathComponent("collections.json")) == Data("[]".utf8))
    }

    @Test func doesNothingWithoutAnOldFolder() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent(PersistenceStore.directoryName)
        #expect(!PersistenceStore.adoptLegacyData(from: root.appendingPathComponent("missing"), into: current))
        #expect(!FileManager.default.fileExists(atPath: current.path))
    }

    @Test func loadsWhatWasCopied() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent(PersistenceStore.legacyDirectoryName)
        let old = PersistenceStore(baseDirectory: legacy)
        old.saveCollections([RequestCollection(name: "Kept")])
        old.flush()

        let current = root.appendingPathComponent(PersistenceStore.directoryName)
        PersistenceStore.adoptLegacyData(from: legacy, into: current)
        #expect(PersistenceStore(baseDirectory: current).loadAll().collections.map(\.name) == ["Kept"])
    }
}
