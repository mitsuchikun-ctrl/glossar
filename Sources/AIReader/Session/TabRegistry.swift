import AppKit

/// Finds which tabs form a group (`NSWindow.tabGroup`) and gives every tab of a group the same `TopicSession`.
/// A tab that joins a group adopts the group's topic; a tab dragged out keeps the topic it has.
@MainActor
final class TabRegistry {
    static let shared = TabRegistry()

    private struct Entry {
        weak var model: ReaderModel?
        var group: ObjectIdentifier?
    }

    private var entries: [Entry] = []
    private var observers: [any NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didEndLiveResizeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reconcileSoon() }
            })
        }
    }

    func register(_ model: ReaderModel) {
        guard !entries.contains(where: { $0.model === model }) else { return }
        entries.append(Entry(model: model, group: nil))
        reconcileSoon()
    }

    func model(for window: NSWindow?) -> ReaderModel? {
        guard let window else { return nil }
        return entries.lazy.compactMap(\.model).first { $0.window === window }
    }

    private func reconcileSoon() {
        reconcile()
        // Tab-group membership settles a moment after a window appears or a tab is dropped.
        for delay in [0.15, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.reconcile() }
        }
    }

    func reconcile() {
        entries.removeAll { $0.model == nil || $0.model?.window == nil }
        // Phase 1: who changed group since last time.
        var changed = Set<Int>()
        var groupOf: [Int: ObjectIdentifier?] = [:]
        for i in entries.indices {
            guard let window = entries[i].model?.window else { continue }
            entries[i].model?.refreshName()
            let gid = window.tabGroup.map(ObjectIdentifier.init)
            groupOf[i] = gid
            if gid != entries[i].group { changed.insert(i) }
        }
        // Phase 2: a tab that joined a group adopts the topic of a tab that was already there.
        for i in changed.sorted() {
            guard let model = entries[i].model, let window = model.window, let tabGroup = window.tabGroup,
                  tabGroup.windows.count > 1 else { continue }
            let gid = ObjectIdentifier(tabGroup)
            let peers = entries.indices.filter { $0 != i && groupOf[$0] == gid }
            guard !peers.isEmpty else { continue }
            let stable = peers.filter { !changed.contains($0) }
            let anchorIndex: Int
            if let first = stable.first {
                anchorIndex = first
            } else if let first = peers.first, first < i {
                anchorIndex = first // everyone moved at once: the earliest opened tab keeps its topic
            } else {
                continue
            }
            if let anchor = entries[anchorIndex].model, anchor.topic !== model.topic {
                model.adopt(anchor.topic)
            }
        }
        for i in entries.indices { entries[i].group = groupOf[i] ?? nil }
    }
}
