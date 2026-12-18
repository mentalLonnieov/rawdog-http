import Foundation
import Testing
@testable import RawdogCore

@Suite("Moving requests and folders")
struct CollectionReorderingTests {
    // Collection A: folders [f1 (requests r3), f2 (folder f3 (request r4))], requests [r1, r2]
    // Collection B: empty
    let r1 = APIRequest(name: "r1"), r2 = APIRequest(name: "r2"), r3 = APIRequest(name: "r3"), r4 = APIRequest(name: "r4")
    let f1ID = UUID(), f2ID = UUID(), f3ID = UUID()
    let aID = UUID(), bID = UUID()

    var tree: [RequestCollection] {
        [
            RequestCollection(id: aID, name: "A", requests: [r1, r2], folders: [
                RequestFolder(id: f1ID, name: "f1", requests: [r3]),
                RequestFolder(id: f2ID, name: "f2", folders: [RequestFolder(id: f3ID, name: "f3", requests: [r4])]),
            ]),
            RequestCollection(id: bID, name: "B"),
        ]
    }

    /// `#expect` can't take a mutating call, so this wraps `move` and returns its result.
    private func moved(_ c: inout [RequestCollection], _ item: CollectionItem, to target: CollectionDropTarget) -> Bool {
        c.move(item, to: target)
    }

    private func names(_ requests: [APIRequest]) -> [String] { requests.map(\.name) }

    @Test func reordersRequestsInTheSameLevel() {
        var c = tree
        #expect(moved(&c, .request(r2.id), to: .before(.request(r1.id))))
        #expect(names(c[0].requests) == ["r2", "r1"])
        #expect(moved(&c, .request(r2.id), to: .after(.request(r1.id))))
        #expect(names(c[0].requests) == ["r1", "r2"])
    }

    @Test func reordersFolders() {
        var c = tree
        #expect(moved(&c, .folder(f2ID), to: .before(.folder(f1ID))))
        #expect(c[0].folders.map(\.name) == ["f2", "f1"])
    }

    @Test func movesRequestsBetweenFoldersAndCollections() {
        var c = tree
        #expect(moved(&c, .request(r1.id), to: .intoFolder(f3ID)))
        #expect(names(c[0].requests) == ["r2"])
        #expect(names(c[0].folders[1].folders[0].requests) == ["r4", "r1"])

        #expect(moved(&c, .request(r3.id), to: .after(.request(r4.id))))
        #expect(c[0].folders[0].requests.isEmpty)
        #expect(names(c[0].folders[1].folders[0].requests) == ["r4", "r3", "r1"])

        #expect(moved(&c, .request(r4.id), to: .intoCollection(bID)))
        #expect(names(c[1].requests) == ["r4"])
    }

    @Test func movesFolderWithItsContents() {
        var c = tree
        #expect(moved(&c, .folder(f3ID), to: .intoCollection(bID)))
        #expect(c[0].folders[1].folders.isEmpty)
        #expect(c[1].folders.first?.id == f3ID)
        #expect(names(c[1].folders[0].requests) == ["r4"])
    }

    @Test func keepsFoldersAboveRequests() {
        var c = tree
        // A folder dropped among requests joins the end of that level's folders.
        #expect(moved(&c, .folder(f3ID), to: .before(.request(r2.id))))
        #expect(c[0].folders.map(\.name) == ["f1", "f2", "f3"])
        // A request dropped next to a folder goes to the top of that level's requests.
        #expect(moved(&c, .request(r2.id), to: .after(.folder(f1ID))))
        #expect(names(c[0].requests) == ["r2", "r1"])
    }

    @Test func refusesImpossibleMoves() {
        var c = tree
        let before = c
        #expect(!moved(&c, .folder(f2ID), to: .intoFolder(f2ID)))          // into itself
        #expect(!moved(&c, .folder(f2ID), to: .intoFolder(f3ID)))          // into its subfolder
        #expect(!moved(&c, .folder(f2ID), to: .after(.request(r4.id))))    // next to something inside it
        #expect(!moved(&c, .request(r1.id), to: .before(.request(r1.id)))) // onto itself
        #expect(!moved(&c, .request(UUID()), to: .intoCollection(bID)))    // unknown item
        #expect(!moved(&c, .request(r1.id), to: .intoFolder(UUID())))      // unknown target
        #expect(c == before)
    }

    @Test func movingIntoALaterSiblingRebasesTheFolderPath() {
        var c = tree
        let before = c
        let source = CollectionItem.folder(f1ID)
        let target = CollectionDropTarget.intoFolder(f3ID)
        #expect(c.canMove(source, to: target))
        #expect(!c.canMove(.folder(f2ID), to: target))
        #expect(!c.canMove(source, to: .intoFolder(UUID())))
        #expect(c == before)
        #expect(moved(&c, source, to: target))
        #expect(c[0].folders.map(\.id) == [f2ID])
        #expect(c[0].folders[0].folders[0].folders.map(\.id) == [f1ID])
    }

    @Test func updatesAndDeletesRequestsWithoutChangingFolderIdentity() {
        var c = tree
        let renamed = c.updateRequest(withID: r4.id) { $0.name = "renamed" }
        #expect(renamed)
        #expect(c.folder(withID: f3ID, in: aID)?.requests.first?.name == "renamed")
        c.removeRequests(withID: r4.id)
        #expect(c.folder(withID: f3ID, in: aID)?.requests.isEmpty == true)
        let deleted = c.removeFolder(withID: f3ID, in: aID)
        #expect(deleted)
        #expect(c.folder(withID: f3ID, in: aID) == nil)
    }
}
