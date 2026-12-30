import AppKit
import Common

/// HydroSpace: the place of a window in the tiling tree, remembered while the window is in macOS native fullscreen.
///
/// Holding the parent and the index isn't enough. Once the window leaves, normalization may flatten its parent (or make the
/// root container absorb its only child), and the layout may change while the window is fullscreen. That's why siblings
/// are identified by the windows they contain, and flattened containers are re-created
struct TilingPosition {
    fileprivate struct Sibling {
        let windowIds: Set<OpaqueWindowId>
        let weight: CGFloat
    }

    fileprivate struct Level {
        weak var container: TilingContainer?
        let isRoot: Bool
        let orientation: Orientation
        let layout: Layout
        let children: [Sibling]
        /// The index of the child that is (or contains) the window
        let ownIndex: Int

        var windowIds: Set<OpaqueWindowId> { children.reduce(into: []) { $0.formUnion($1.windowIds) } }
        var ownWeight: CGFloat { children[ownIndex].weight }
    }

    /// From the innermost container to the root
    fileprivate let levels: [Level]

    @MainActor init?(_ window: Window) {
        var levels: [Level] = []
        var node: TreeNode = window
        while let parent = node.parent as? TilingContainer {
            guard let ownIndex = node.ownIndex(in: .all) else { return nil }
            levels.append(Level(
                container: parent,
                isRoot: parent.isRootContainer,
                orientation: parent.orientation,
                layout: parent.layout,
                children: parent.children.map {
                    Sibling(windowIds: $0.allLeafWindowsRecursive.map(\.windowId).toSet(), weight: $0.getWeight(parent.orientation))
                },
                ownIndex: ownIndex,
            ))
            node = parent
        }
        if levels.last?.isRoot != true { return nil }
        self.levels = levels
    }
}

extension Window {
    /// - Returns: false if none of the former neighbors are tiled in the workspace. The window isn't touched in this case
    @MainActor
    func restoreTilingPosition(_ position: TilingPosition, on workspace: Workspace) -> Bool {
        let root = workspace.rootTilingContainer
        let restoredLevel: Int
        if root.children.isEmpty {
            bind(to: root, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            restoredLevel = position.levels.count - 1
        } else if let level = restoreNextToFormerNeighbors(position, on: workspace) {
            restoredLevel = level
        } else {
            return false
        }
        if !config.enableNormalizationFlattenContainers {
            // The window was alone in its container, and the container is gone
            for level in position.levels[..<restoredLevel].reversed() {
                wrapInContainer(level.orientation, level.layout)
            }
        }
        return true
    }

    @MainActor
    private func wrapInContainer(_ orientation: Orientation, _ layout: Layout) {
        let binding = unbindFromParent()
        let container = TilingContainer(
            parent: binding.parent,
            adaptiveWeight: binding.adaptiveWeight,
            orientation,
            layout,
            index: binding.index,
        )
        bind(to: container, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }

    /// - Returns: the index of the level that the window is restored on
    @MainActor
    private func restoreNextToFormerNeighbors(_ position: TilingPosition, on workspace: Workspace) -> Int? {
        let root = workspace.rootTilingContainer
        let live = root.allLeafWindowsRecursive.filter { $0 != self }
        for (levelIndex, level) in position.levels.enumerated() {
            let siblings: [(index: Int, windows: [Window])] = level.children.enumerated().compactMap { index, child in
                if index == level.ownIndex { return nil }
                let windows = live.filter { child.windowIds.contains($0.windowId) }
                return windows.isEmpty ? nil : (index, windows)
            }
            // Prefer the previous sibling
            guard let neighbor = siblings.last(where: { $0.index < level.ownIndex }) ?? siblings.first else { continue }
            let isAfter = neighbor.index < level.ownIndex

            func insert(into parent: TilingContainer) -> Int? {
                let indices = parent.children.indices.filter { i in
                    neighbor.windows.contains { $0.parentsWithSelf.contains(parent.children[i]) }
                }
                guard let index = isAfter ? indices.last.map({ $0 + 1 }) : indices.first else { return nil }
                parent.reviveWithParents()
                let isSameSetOfChildren = siblings.count == level.children.count - 1 && parent.children.count == siblings.count
                let canRestoreWeights = isSameSetOfChildren && parent.orientation == level.orientation &&
                    parent.layout == .tiles && level.layout == .tiles
                bind(to: parent, adaptiveWeight: canRestoreWeights ? level.ownWeight : WEIGHT_AUTO, index: index)
                if canRestoreWeights { // The siblings grew when the window left
                    for sibling in siblings {
                        guard let child = parent.children.first(where: { sibling.windows[0].parentsWithSelf.contains($0) }) else { continue }
                        child.setWeight(level.orientation, level.children[sibling.index].weight)
                    }
                }
                return levelIndex
            }

            func insertNextToNeighborWindow() -> Int? {
                guard let window = isAfter ? neighbor.windows.last : neighbor.windows.first,
                      let parent = window.parent as? TilingContainer else { return nil }
                return insert(into: parent)
            }

            let ancestor = closestCommonAncestor(siblings.flatMap(\.windows))
            if siblings.count > 1 {
                return (ancestor as? TilingContainer).flatMap(insert)
            }

            // Only one sibling is left, so its container might have been flattened
            let outsideIds = position.levels.last.orDie().windowIds.subtracting(level.windowIds)
            if ancestor.allLeafWindowsRecursive.contains(where: { outsideIds.contains($0.windowId) }) {
                return insertNextToNeighborWindow() // The sibling was torn apart in the meantime
            }
            if ancestor === root {
                if root.orientation == level.orientation && root.layout == level.layout {
                    return insertNextToNeighborWindow()
                }
                // The root container absorbed the sibling
                let mru = Array(root._mruChildren)
                let children = root.children
                let absorbed = TilingContainer(
                    parent: root,
                    adaptiveWeight: level.children[neighbor.index].weight,
                    root.orientation,
                    root.layout,
                    index: INDEX_BIND_LAST,
                )
                for child in children {
                    let weight = child.unbindFromParent().adaptiveWeight
                    child.bind(to: absorbed, adaptiveWeight: weight, index: INDEX_BIND_LAST)
                }
                for child in mru.reversed() { child.markAsMostRecentChild() }
                root.changeOrientation(level.orientation)
                root.layout = level.layout
                bind(to: root, adaptiveWeight: level.ownWeight, index: isAfter ? INDEX_BIND_LAST : 0)
                return levelIndex
            }
            guard let parent = ancestor.parent as? TilingContainer else { return nil }
            if parent === (level.isRoot ? root : level.container) {
                let isSameKind = parent.orientation == level.orientation && parent.layout == level.layout
                if !level.isRoot || isSameKind { return insert(into: parent) }
                if parent.children.count == 1 {
                    parent.changeOrientation(level.orientation)
                    parent.layout = level.layout
                    return insert(into: parent)
                }
            }
            // The container was flattened. Re-create it in place of the sibling
            parent.reviveWithParents()
            let binding = ancestor.unbindFromParent()
            let container = TilingContainer(
                parent: parent,
                adaptiveWeight: binding.adaptiveWeight,
                level.orientation,
                level.layout,
                index: binding.index,
            )
            ancestor.bind(to: container, adaptiveWeight: level.children[neighbor.index].weight, index: 0)
            bind(to: container, adaptiveWeight: level.ownWeight, index: isAfter ? 1 : 0)
            return levelIndex
        }
        return nil
    }
}

extension TilingContainer {
    /// Containers of the desktop are tombstones while the fullscreen Space is active, and the status is only updated by the
    /// next normalization. The returning window makes them inhabited again
    @MainActor fileprivate func reviveWithParents() {
        lifeStatus = .alive
        for parent in parents {
            guard let parent = parent as? TilingContainer else { return }
            if parent.lifeStatus == .deadOrInvisible { parent.lifeStatus = .alive }
        }
    }
}

/// - Parameter windows: non-empty, all windows are in the same tree
@MainActor private func closestCommonAncestor(_ windows: [Window]) -> TreeNode {
    windows[0].parentsWithSelf.first { ancestor in
        windows.allSatisfy { $0.parentsWithSelf.contains(ancestor) }
    }.orDie("Windows must be in the same tree")
}
