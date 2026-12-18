import Foundation

public extension Array where Element == RequestCollection {
    func folder(withID id: UUID, in collectionID: UUID) -> RequestFolder? {
        guard let location = folderLocation(id, in: collectionID) else { return nil }
        return Self.read(self, location.container) { _, folders in folders[location.index] }
    }

    @discardableResult
    mutating func updateFolder(withID id: UUID, in collectionID: UUID, _ update: (inout RequestFolder) -> Void) -> Bool {
        guard let location = folderLocation(id, in: collectionID) else { return false }
        Self.modify(&self, location.container) { _, folders in update(&folders[location.index]) }
        return true
    }

    @discardableResult
    mutating func updateRequest(withID id: UUID, _ update: (inout APIRequest) -> Void) -> Bool {
        guard let location = location(of: .request(id)) else { return false }
        Self.modify(&self, location.container) { requests, _ in update(&requests[location.index]) }
        return true
    }

    /// When a destination folder has been removed, keep the request in the collection root.
    @discardableResult
    mutating func insertRequest(_ request: APIRequest, in collectionID: UUID, folderID: UUID?) -> Bool {
        if let folderID, updateFolder(withID: folderID, in: collectionID, { $0.requests.append(request) }) {
            return true
        }
        guard let index = firstIndex(where: { $0.id == collectionID }) else { return false }
        self[index].requests.append(request)
        return true
    }

    @discardableResult
    mutating func insertFolder(_ folder: RequestFolder, in collectionID: UUID, parentID: UUID?) -> Bool {
        if let parentID {
            return updateFolder(withID: parentID, in: collectionID) { $0.folders.append(folder) }
        }
        guard let index = firstIndex(where: { $0.id == collectionID }) else { return false }
        self[index].folders.append(folder)
        return true
    }

    @discardableResult
    mutating func removeFolder(withID id: UUID, in collectionID: UUID) -> Bool {
        guard let location = folderLocation(id, in: collectionID) else { return false }
        _ = Self.modify(&self, location.container) { _, folders in folders.remove(at: location.index) }
        return true
    }

    mutating func removeRequests(withID id: UUID) {
        for index in indices { Self.removeRequests(withID: id, from: &self[index]) }
    }

    private static func removeRequests<C: RequestContainer>(withID id: UUID, from container: inout C) {
        container.requests.removeAll { $0.id == id }
        for index in container.folders.indices { removeRequests(withID: id, from: &container.folders[index]) }
    }

    private func folderLocation(_ id: UUID, in collectionID: UUID) -> ContainerIndex? {
        guard let index = firstIndex(where: { $0.id == collectionID }) else { return nil }
        return Self.find(.folder(id), in: self[index], path: ContainerPath(collection: index))
    }
}
