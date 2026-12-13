import SwiftUI
import RawdogCore

// Reordering the collections tree by dragging rows.
//
// This uses a plain drag gesture rather than system drag and drop, which never started inside the
// sidebar `List`. Rows report their frames in the tree's own coordinate space (`.global` was off
// inside the sidebar's scroll view); the controller finds the row under the pointer.

/// What a sidebar row accepts as a drop.
enum SidebarDropRole: Equatable {
    /// A request: drop above or below it.
    case request
    /// A folder: drop above, into or below it. Below is offered only when the folder shows no
    /// children, where a line under it can't be mistaken for "first item inside".
    case folder(allowsBelow: Bool)
    /// A collection header: drop into its root.
    case collection
}

enum SidebarDropZone: Equatable {
    case above, inside, below
}

/// A row of the tree: a request, a folder or a collection header.
enum SidebarRowKey: Hashable {
    case item(CollectionItem)
    case collection(UUID)
}

/// What the floating preview under the pointer shows.
struct SidebarDragPreview: Equatable {
    var title: String
    var method: HTTPMethod?
    var kind: RequestKind = .http
}

@Observable
@MainActor
final class SidebarDragController {
    struct Row {
        var frame: CGRect
        var collectionID: UUID
        var role: SidebarDropRole
    }

    /// The tree's scroll content; row frames, the pointer and the preview all use it.
    nonisolated static let space = "sidebarTree"

    /// Frames (in `space`) of the rows on screen. Read only while dragging, so it isn't
    /// observed: scrolling the list doesn't re-render every row.
    @ObservationIgnored var rows: [SidebarRowKey: Row] = [:]
    /// The tree's content area (in `space`). Drops count only inside it.
    @ObservationIgnored var bounds: CGRect = .null

    private(set) var dragged: CollectionItem?
    private(set) var preview: SidebarDragPreview?
    /// Pointer (in `space`) while dragging.
    private(set) var pointer: CGPoint?
    /// The row and zone the drop would go to; nil where nothing can be dropped.
    private(set) var hover: (key: SidebarRowKey, zone: SidebarDropZone)?

    /// The last row and zone checked, valid or not, so `canMove` runs once per zone change.
    @ObservationIgnored private var lastChecked: (key: SidebarRowKey, zone: SidebarDropZone)?

    /// Rows within this distance of the pointer still count, so the gaps between rows aren't dead.
    private static let rowSlack: CGFloat = 4

    func update(dragging item: CollectionItem, preview: SidebarDragPreview, at location: CGPoint, appState: AppState) {
        if dragged != item {
            dragged = item
            self.preview = preview
            hover = nil
            lastChecked = nil
        }
        pointer = location

        guard let (key, row) = row(at: location) else {
            lastChecked = nil
            if hover != nil { hover = nil }
            return
        }
        let zone = Self.zone(for: row, at: location.y)
        if let lastChecked, lastChecked.key == key, lastChecked.zone == zone { return }
        lastChecked = (key, zone)

        if let target = Self.target(key: key, row: row, zone: zone),
           appState.canMoveCollectionItem(item, to: target) {
            withAnimation(.easeOut(duration: 0.1)) { hover = (key, zone) }
        } else if hover != nil {
            hover = nil
        }
    }

    /// Ends the drag, moving the item if it is over a valid spot.
    func finish(appState: AppState) {
        defer { reset() }
        guard let dragged, let hover, let row = rows[hover.key],
              let target = Self.target(key: hover.key, row: row, zone: hover.zone) else { return }
        appState.moveCollectionItem(dragged, to: target)
    }

    func reset() {
        dragged = nil
        preview = nil
        pointer = nil
        hover = nil
        lastChecked = nil
    }

    func zone(of key: SidebarRowKey) -> SidebarDropZone? {
        hover?.key == key ? hover?.zone : nil
    }

    // MARK: - Hit testing

    private func row(at point: CGPoint) -> (SidebarRowKey, Row)? {
        // Rows are indented, so only the vertical position picks the row; the tree's bounds keep a
        // drag released over the request pane from moving anything.
        guard bounds.contains(point) else { return nil }
        var best: (SidebarRowKey, Row, CGFloat)?
        for (key, row) in rows {
            let distance = point.y < row.frame.minY ? row.frame.minY - point.y
                : point.y > row.frame.maxY ? point.y - row.frame.maxY : 0
            if distance <= Self.rowSlack, distance < (best?.2 ?? .infinity) {
                best = (key, row, distance)
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    private static func zone(for row: Row, at y: CGFloat) -> SidebarDropZone {
        let fraction = row.frame.height > 0 ? (y - row.frame.minY) / row.frame.height : 0.5
        switch row.role {
        case .request:
            return fraction < 0.5 ? .above : .below
        case .folder(let allowsBelow):
            if fraction < 0.3 { return .above }
            if allowsBelow && fraction > 0.7 { return .below }
            return .inside
        case .collection:
            return .inside
        }
    }

    private static func target(key: SidebarRowKey, row: Row, zone: SidebarDropZone) -> CollectionDropTarget? {
        switch (key, zone) {
        case (.item(let item), .above): return .before(item)
        case (.item(let item), .below): return .after(item)
        case (.item(.folder(let id)), .inside): return .intoFolder(id)
        case (.collection(let id), .inside): return .intoCollection(id)
        default: return nil
        }
    }
}

extension View {
    /// Makes a sidebar row draggable (`item`; nil for a collection header, which only takes drops)
    /// and a drop target that reorders requests and folders or moves them into folders and collections.
    func sidebarDragAndDrop(
        item: CollectionItem?,
        collectionID: UUID,
        role: SidebarDropRole,
        preview: SidebarDragPreview? = nil
    ) -> some View {
        modifier(SidebarDragAndDropModifier(item: item, collectionID: collectionID, role: role, preview: preview))
    }
}

private struct SidebarDragAndDropModifier: ViewModifier {
    @Environment(AppState.self) private var appState
    @Environment(SidebarDragController.self) private var controller
    let item: CollectionItem?
    let collectionID: UUID
    let role: SidebarDropRole
    let preview: SidebarDragPreview?

    @GestureState private var isGestureActive = false

    private var key: SidebarRowKey {
        item.map(SidebarRowKey.item) ?? .collection(collectionID)
    }

    func body(content: Content) -> some View {
        content
            .opacity(item != nil && controller.dragged == item ? 0.4 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragController.space)) } action: { frame in
                controller.rows[key] = .init(frame: frame, collectionID: collectionID, role: role)
            }
            .onChange(of: role) { _, role in controller.rows[key]?.role = role }
            .onDisappear { controller.rows[key] = nil }
            .overlay { indicator }
            .simultaneousGesture(dragGesture, including: item == nil ? .subviews : .all)
            .onChange(of: isGestureActive) { _, active in
                // A cancelled gesture never calls onEnded.
                if !active, controller.dragged == item, item != nil { controller.reset() }
            }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(SidebarDragController.space))
            .updating($isGestureActive) { _, active, _ in active = true }
            .onChanged { value in
                guard let item else { return }
                controller.update(
                    dragging: item,
                    preview: preview ?? SidebarDragPreview(title: "", method: nil),
                    at: value.location,
                    appState: appState
                )
            }
            .onEnded { _ in
                guard item != nil else { return }
                controller.finish(appState: appState)
            }
    }

    @ViewBuilder
    private var indicator: some View {
        switch controller.zone(of: key) {
        case .inside:
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.accentColor.opacity(0.14))
                .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5)
                .allowsHitTesting(false)
        case .above:
            InsertionLine().frame(maxHeight: .infinity, alignment: .top).offset(y: -2)
        case .below:
            InsertionLine().frame(maxHeight: .infinity, alignment: .bottom).offset(y: 2)
        case nil:
            EmptyView()
        }
    }
}

/// Finder-style insertion mark: a ring and a line.
private struct InsertionLine: View {
    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .frame(width: 7, height: 7)
            Rectangle()
                .fill(Color.accentColor)
                .frame(height: 2)
        }
        .frame(height: 7)
        .allowsHitTesting(false)
    }
}

/// The dragged row's name, following the pointer. Placed over the tree's scroll content.
struct SidebarDragPreviewLayer: View {
    @Environment(SidebarDragController.self) private var controller

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let preview = controller.preview, let pointer = controller.pointer {
                HStack(spacing: 6) {
                    if let method = preview.method {
                        MethodBadge(request: APIRequest(kind: preview.kind, method: method), compact: true)
                            .fixedSize()
                    } else {
                        Image(systemName: "folder")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Text(preview.title)
                        .font(.callout)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .liquidGlass(interactive: false, in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                .fixedSize()
                // The layer covers the tree's content, so the pointer is already in its coordinates.
                .offset(x: pointer.x + 12, y: pointer.y + 6)
                .allowsHitTesting(false)
            }
        }
        .allowsHitTesting(false)
    }
}
