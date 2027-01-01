import Foundation

/// Per-entity tombstones and revision timestamps synced beside `state.json`.
package struct SyncMetadata: Codable, Equatable, Sendable {
    package var version = 1
    package var deviceID: String
    package var updatedAt: Date
    package var deletedItems: [String: Date]
    package var deletedSpaces: [String: Date]

    package init(
        deviceID: String = "", updatedAt: Date = .distantPast, deletedItems: [String: Date] = [:], deletedSpaces: [String: Date] = [:]
    ) {
        self.deviceID = deviceID
        self.updatedAt = updatedAt
        self.deletedItems = deletedItems
        self.deletedSpaces = deletedSpaces
    }

    /// Records IDs that disappeared between an older state and a newer state so deletions sync cleanly across Macs.
    package mutating func recordDeletions(from older: BrowserState, to newer: BrowserState, at now: Date = .now) {
        let newSpaces = Set(newer.spaces.map(\.id))
        for space in older.spaces where !newSpaces.contains(space.id) {
            deletedSpaces[space.id] = max(deletedSpaces[space.id] ?? .distantPast, now)
        }
        for (id, oldItem) in older.items where newer.items[id] == nil {
            let stamp = max(now, oldItem.active)
            deletedItems[id] = max(deletedItems[id] ?? .distantPast, stamp)
        }
        // If an item was restored from archive, drop its deletion tombstone.
        for id in newer.items.keys { deletedItems[id] = nil }
        for space in newer.spaces { deletedSpaces[space.id] = nil }
        prune(olderThan: now.addingTimeInterval(-90 * 86_400))
    }

    package mutating func prune(olderThan cutoff: Date) {
        deletedItems = deletedItems.filter { $0.value > cutoff }
        deletedSpaces = deletedSpaces.filter { $0.value > cutoff }
    }
}

/// Deterministic, conflict-free merge of two `BrowserState` snapshots from different Macs.
package enum StateMerger {
    package struct Result: Equatable, Sendable {
        package var state: BrowserState
        package var metadata: SyncMetadata
        package var localChanged: Bool
    }

    package static func merge(
        local: BrowserState, localMeta: SyncMetadata, remote: BrowserState, remoteMeta: SyncMetadata, now: Date = .now
    ) -> Result {
        // 1. Merge tombstone maps (keep the newest deletion timestamp per ID).
        var deletedItems = localMeta.deletedItems
        for (id, date) in remoteMeta.deletedItems {
            deletedItems[id] = max(deletedItems[id] ?? .distantPast, date)
        }
        var deletedSpaces = localMeta.deletedSpaces
        for (id, date) in remoteMeta.deletedSpaces {
            deletedSpaces[id] = max(deletedSpaces[id] ?? .distantPast, date)
        }

        // 2. Merge items: newer `active` wins; items deleted after their `active` timestamp stay deleted.
        var items: [String: Item] = [:]
        let allItemIDs = Set(local.items.keys).union(remote.items.keys)
        for id in allItemIDs {
            let chosen: Item
            switch (local.items[id], remote.items[id]) {
            case (let l?, let r?):
                chosen = mergeItem(l, r)
            case (let l?, nil):
                if let deletedAt = deletedItems[id], deletedAt >= l.active { continue }
                chosen = l
            case (nil, let r?):
                if let deletedAt = deletedItems[id], deletedAt >= r.active { continue }
                chosen = r
            case (nil, nil):
                continue
            }
            items[id] = chosen
        }

        // 3. Coalesce untouched default "Home" spaces on brand-new devices so two fresh installs don't duplicate "Home".
        let localIsFreshHome = local.spaces.count == 1 && local.items.isEmpty && local.spaces[0].title == "Home"
        let remoteIsFreshHome = remote.spaces.count == 1 && remote.items.isEmpty && remote.spaces[0].title == "Home"

        var spaces: [Space] = []
        if localIsFreshHome && !remoteIsFreshHome {
            spaces = remote.spaces.filter { deletedSpaces[$0.id] == nil }
        } else if remoteIsFreshHome && !localIsFreshHome {
            spaces = local.spaces.filter { deletedSpaces[$0.id] == nil }
        } else {
            let remoteByID = Dictionary(uniqueKeysWithValues: remote.spaces.map { ($0.id, $0) })
            let remoteWinsMeta = remoteMeta.updatedAt > localMeta.updatedAt
            var seenSpaces: Set<String> = []
            for localSpace in local.spaces where deletedSpaces[localSpace.id] == nil {
                seenSpaces.insert(localSpace.id)
                if let remoteSpace = remoteByID[localSpace.id] {
                    spaces.append(mergeSpace(localSpace, remoteSpace, remoteWinsMeta: remoteWinsMeta, validItems: items))
                } else {
                    spaces.append(localSpace)
                }
            }
            for remoteSpace in remote.spaces where !seenSpaces.contains(remoteSpace.id) && deletedSpaces[remoteSpace.id] == nil {
                spaces.append(remoteSpace)
            }
        }

        // 4. Merge favorites per profile (order-preserving union).
        var favorites: [String: [String]] = [:]
        for profile in Set(local.favorites.keys).union(remote.favorites.keys) {
            let merged = orderedUnion(local.favorites[profile] ?? [], remote.favorites[profile] ?? []).filter { items[$0] != nil }
            if !merged.isEmpty { favorites[profile] = merged }
        }

        // 5. Merge archive (deduplicated by ID, newest first, capped at 2000).
        var archiveMap: [String: Archived] = [:]
        for entry in local.archive + remote.archive {
            if let existing = archiveMap[entry.id] {
                if entry.at > existing.at { archiveMap[entry.id] = entry }
            } else {
                archiveMap[entry.id] = entry
            }
        }
        let archive = Array(archiveMap.values.sorted { $0.at > $1.at }.prefix(2000))

        // 6. Merge styles & rules (remote wins on conflict when newer).
        let remoteIsNewer = remoteMeta.updatedAt > localMeta.updatedAt
        let styles = mergeStyles(local: local.styles, remote: remote.styles, remoteWins: remoteIsNewer)
        let rules = orderedUnion(remoteIsNewer ? remote.rules : local.rules, remoteIsNewer ? local.rules : remote.rules)

        // 7. Merge settings: keep machine-specific downloadFolder when local has one set; take newer settings otherwise.
        var settings = remoteIsNewer ? remote.settings : local.settings
        if !local.settings.downloadFolder.isEmpty { settings.downloadFolder = local.settings.downloadFolder }
        // Preserve local iCloud opt-in toggles so one Mac turning off sync doesn't silently disable another Mac.
        settings.iCloudSync = local.settings.iCloudSync
        settings.iCloudHistory = local.settings.iCloudHistory
        settings.iCloudPasswords = local.settings.iCloudPasswords
        settings.syncSafariHistory = local.settings.syncSafariHistory

        var merged = local
        merged.spaces = spaces
        merged.favorites = favorites
        merged.items = items
        merged.archive = archive
        merged.styles = styles
        merged.rules = rules
        merged.settings = settings
        merged.importedFromArc = local.importedFromArc || remote.importedFromArc
        if merged.space(local.current) != nil {
            merged.current = local.current
        } else if merged.space(remote.current) != nil {
            merged.current = remote.current
        }
        merged.repair()

        var mergedMeta = SyncMetadata(
            deviceID: localMeta.deviceID,
            updatedAt: max(localMeta.updatedAt, remoteMeta.updatedAt),
            deletedItems: deletedItems,
            deletedSpaces: deletedSpaces)
        mergedMeta.prune(olderThan: now.addingTimeInterval(-90 * 86_400))

        return Result(state: merged, metadata: mergedMeta, localChanged: merged != local)
    }

    private static func mergeItem(_ local: Item, _ remote: Item) -> Item {
        var newer = remote.active > local.active ? remote : local
        let older = remote.active > local.active ? local : remote
        if var newFolder = newer.folder, let oldFolder = older.folder {
            newFolder.children = orderedUnion(newFolder.children, oldFolder.children)
            newer.folder = newFolder
        }
        return newer
    }

    private static func mergeSpace(_ local: Space, _ remote: Space, remoteWinsMeta: Bool, validItems: [String: Item]) -> Space {
        var out = remoteWinsMeta ? remote : local
        out.pinned = orderedUnion(local.pinned, remote.pinned).filter { validItems[$0] != nil }
        let pinnedSet = Set(out.pinned)
        out.today = orderedUnion(local.today, remote.today).filter { validItems[$0] != nil && !pinnedSet.contains($0) }
        if let sel = local.selected, validItems[sel] != nil {
            out.selected = sel
        } else if let sel = remote.selected, validItems[sel] != nil {
            out.selected = sel
        } else {
            out.selected = nil
        }
        return out
    }

    private static func mergeStyles(local: [SiteStyle], remote: [SiteStyle], remoteWins: Bool) -> [SiteStyle] {
        var map: [String: SiteStyle] = [:]
        for style in (remoteWins ? local + remote : remote + local) { map[style.host] = style }
        return map.values.sorted { $0.host < $1.host }
    }

    private static func orderedUnion<T: Hashable>(_ first: [T], _ second: [T]) -> [T] {
        var seen: Set<T> = []
        var result: [T] = []
        for value in first + second where seen.insert(value).inserted { result.append(value) }
        return result
    }
}
