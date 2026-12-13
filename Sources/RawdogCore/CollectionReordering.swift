import Foundation

/// A request or folder in the collections tree, as the sidebar drags it.
public enum CollectionItem: Hashable, Sendable {
    case request(UUID)
    case folder(UUID)
}

/// Where a dragged item lands in the collections tree.
public enum CollectionDropTarget: Hashable, Sendable {
    /// Next to another item, in the same folder or collection root.
    case before(CollectionItem)
    case after(CollectionItem)
    /// At the end of a folder.
    case intoFolder(UUID)
    /// At the end of a collection's root.
    case intoCollection(UUID)
}

/// A collection or folder: both hold folders (listed first) and then requests.
protocol RequestContainer {
    var requests: [APIRequest] { get set }
    var folders: [RequestFolder] { get set }
}

extension RequestCollection: RequestContainer {}
extension RequestFolder: RequestContainer {}

/// A collection root or folder, as the collection's index plus folder indices.
struct ContainerPath: Equatable {
    var collection: Int
    var folders: [Int] = []
}

/// A position inside a container's folders or requests.
struct ContainerIndex {
    var container: ContainerPath
    var index: Int
}

extension Array where Element == RequestCollection {
    /// Moves a request or folder (with everything in it) to `target`. Folders always stay above
    /// requests, so a folder dropped next to a request goes to the end of that level's folders and
    /// a request dropped next to a folder goes to the start of that level's requests.
    ///
    /// Returns false and changes nothing when the move is impossible: an unknown item or target,
    /// a drop onto the item itself, or a folder dropped into itself or one of its subfolders.
    @discardableResult
    public mutating func move(_ item: CollectionItem, to target: CollectionDropTarget) -> Bool {
        guard let source = location(of: item) else { return false }
        if case .folder(let folderID) = item, target.isInside(folderID: folderID, of: self) { return false }
        if target.anchor == item { return false }

        // Take the item out first; the target is outside it, so it is still found afterwards.
        let moved: Any
        switch item {
        case .request:
            moved = Self.modify(&self, source.container) { requests, _ in requests.remove(at: source.index) }
        case .folder:
            moved = Self.modify(&self, source.container) { _, folders in folders.remove(at: source.index) }
        }

        guard let destination = destination(for: target, placing: item) else {
            // Unreachable after the checks above; put the item back rather than lose it.
            Self.insert(moved, into: &self, at: ContainerIndex(container: source.container, index: source.index))
            return false
        }
        Self.insert(moved, into: &self, at: destination)
        return true
    }

    // MARK: - Locating

    func location(of item: CollectionItem) -> ContainerIndex? {
        for cIdx in indices {
            if let found = Self.find(item, in: self[cIdx], path: ContainerPath(collection: cIdx)) { return found }
        }
        return nil
    }

    private static func find<C: RequestContainer>(_ item: CollectionItem, in container: C, path: ContainerPath) -> ContainerIndex? {
        switch item {
        case .request(let id):
            if let index = container.requests.firstIndex(where: { $0.id == id }) {
                return ContainerIndex(container: path, index: index)
            }
        case .folder(let id):
            if let index = container.folders.firstIndex(where: { $0.id == id }) {
                return ContainerIndex(container: path, index: index)
            }
        }
        for (fIdx, folder) in container.folders.enumerated() {
            var sub = path
            sub.folders.append(fIdx)
            if let found = find(item, in: folder, path: sub) { return found }
        }
        return nil
    }

    /// The container a folder *is* (as opposed to the one it sits in).
    fileprivate func containerPath(ofFolder id: UUID) -> ContainerPath? {
        guard let found = location(of: .folder(id)) else { return nil }
        var path = found.container
        path.folders.append(found.index)
        return path
    }

    private func destination(for target: CollectionDropTarget, placing item: CollectionItem) -> ContainerIndex? {
        let isFolder: Bool
        if case .folder = item { isFolder = true } else { isFolder = false }

        func end(of path: ContainerPath) -> ContainerIndex {
            let count = Self.read(self, path) { requests, folders in isFolder ? folders.count : requests.count }
            return ContainerIndex(container: path, index: count)
        }

        switch target {
        case .intoCollection(let id):
            guard let cIdx = firstIndex(where: { $0.id == id }) else { return nil }
            return end(of: ContainerPath(collection: cIdx))
        case .intoFolder(let id):
            guard let path = containerPath(ofFolder: id) else { return nil }
            return end(of: path)
        case .before(let anchor), .after(let anchor):
            guard let found = location(of: anchor) else { return nil }
            let after: Bool
            if case .after = target { after = true } else { after = false }
            switch (anchor, isFolder) {
            case (.folder, true), (.request, false):
                return ContainerIndex(container: found.container, index: found.index + (after ? 1 : 0))
            case (.request, true):
                return end(of: found.container) // folders sit above every request
            case (.folder, false):
                return ContainerIndex(container: found.container, index: 0) // requests sit below every folder
            }
        }
    }

    // MARK: - Access by path

    private static func read<R>(_ collections: [RequestCollection], _ path: ContainerPath, _ body: ([APIRequest], [RequestFolder]) -> R) -> R {
        var requests = collections[path.collection].requests
        var folders = collections[path.collection].folders
        for index in path.folders {
            requests = folders[index].requests
            folders = folders[index].folders
        }
        return body(requests, folders)
    }

    private static func modify<R>(_ collections: inout [RequestCollection], _ path: ContainerPath, _ body: (inout [APIRequest], inout [RequestFolder]) -> R) -> R {
        modify(&collections[path.collection], path.folders[...], body)
    }

    private static func modify<C: RequestContainer, R>(_ container: inout C, _ path: ArraySlice<Int>, _ body: (inout [APIRequest], inout [RequestFolder]) -> R) -> R {
        guard let first = path.first else {
            // Both arrays can't be passed inout through the protocol at once: take them out (leaving
            // empty arrays, so the storage stays uniquely owned and isn't copied), then put them back.
            var requests = container.requests
            var folders = container.folders
            container.requests = []
            container.folders = []
            defer {
                container.requests = requests
                container.folders = folders
            }
            return body(&requests, &folders)
        }
        return modify(&container.folders[first], path.dropFirst(), body)
    }

    private static func insert(_ value: Any, into collections: inout [RequestCollection], at destination: ContainerIndex) {
        modify(&collections, destination.container) { requests, folders in
            if let request = value as? APIRequest {
                requests.insert(request, at: Swift.min(destination.index, requests.count))
            } else if let folder = value as? RequestFolder {
                folders.insert(folder, at: Swift.min(destination.index, folders.count))
            }
        }
    }
}

private extension CollectionDropTarget {
    /// The item this target is placed next to, if any.
    var anchor: CollectionItem? {
        switch self {
        case .before(let item), .after(let item): return item
        case .intoFolder, .intoCollection: return nil
        }
    }

    /// Whether this target lies inside the folder `folderID` (or is that folder's own contents).
    func isInside(folderID: UUID, of collections: [RequestCollection]) -> Bool {
        guard let folderPath = collections.containerPath(ofFolder: folderID) else { return false }
        let targetContainer: ContainerPath?
        switch self {
        case .intoCollection:
            return false
        case .intoFolder(let id):
            targetContainer = collections.containerPath(ofFolder: id)
        case .before(let item), .after(let item):
            targetContainer = collections.location(of: item)?.container
        }
        guard let targetContainer, targetContainer.collection == folderPath.collection else { return false }
        return targetContainer.folders.starts(with: folderPath.folders)
    }
}
