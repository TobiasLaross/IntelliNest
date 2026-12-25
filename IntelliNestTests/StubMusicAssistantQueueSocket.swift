import Foundation
@testable import IntelliNest

/// Records queue-socket calls so the view model's read/add/remove queue logic
/// can be tested without the Music Assistant WebSocket.
actor StubMusicAssistantQueueSocket: MusicAssistantQueueSocket {
    var items: [MusicQueueItem]
    var deleteSucceeds: Bool
    var favoriteSucceeds: Bool
    var moveSucceeds: Bool
    var playSucceeds = true
    private(set) var deletedItemIDs: [String] = []
    private(set) var movedItems: [(itemID: String, positions: Int)] = []
    private(set) var playedItemIDs: [String] = []
    private(set) var addedFavoriteURIs: [String] = []
    private(set) var removedFavorites: [String] = []
    private(set) var addedLibraryURIs: [String] = []
    var links: MusicTrackLinks?

    init(items: [MusicQueueItem] = [], deleteSucceeds: Bool = true, favoriteSucceeds: Bool = true, moveSucceeds: Bool = true) {
        self.items = items
        self.deleteSucceeds = deleteSucceeds
        self.favoriteSucceeds = favoriteSucceeds
        self.moveSucceeds = moveSucceeds
    }

    /// Reads served before falling back to `items`, one per `queueItems` call, so a
    /// test can model the live queue changing between reads inside one action.
    private var pendingReads: [[MusicQueueItem]] = []

    func queueItems(queueID _: String) async -> [MusicQueueItem] {
        pendingReads.isEmpty ? items : pendingReads.removeFirst()
    }

    func setPendingReads(_ reads: [[MusicQueueItem]]) {
        pendingReads = reads
    }

    /// Replaces the items a later `queueItems` read returns, so a test can model
    /// the live queue changing between two `loadQueue` calls.
    func setItems(_ newItems: [MusicQueueItem]) {
        items = newItems
    }

    func deleteItem(queueID _: String, itemID: String) async -> Bool {
        deletedItemIDs.append(itemID)
        return deleteSucceeds
    }

    func moveItem(queueID _: String, itemID: String, positions: Int) async -> Bool {
        movedItems.append((itemID, positions))
        return moveSucceeds
    }

    func setPlaySucceeds(_ succeeds: Bool) {
        playSucceeds = succeeds
    }

    func playItem(queueID _: String, itemID: String) async -> Bool {
        playedItemIDs.append(itemID)
        return playSucceeds
    }

    private var favorites: [MusicSearchItem]? // nil models an unreachable socket
    /// Runs while a favourites read is in flight, after its answer is fixed.
    private var duringFavoritesRead: (@Sendable () async -> Void)?
    func setDuringFavoritesRead(_ action: (@Sendable () async -> Void)?) { duringFavoritesRead = action }

    /// Runs while a star is being saved.
    private var duringAddFavorite: (@Sendable () async -> Void)?
    func setDuringAddFavorite(_ action: (@Sendable () async -> Void)?) { duringAddFavorite = action }

    func setFavorites(_ newFavorites: [MusicSearchItem]?) { favorites = newFavorites }
    func favoritePlaylists() async -> [MusicSearchItem]? {
        let answer = favorites
        await duringFavoritesRead?()
        return answer
    }

    func addFavorite(uri: String) async -> Bool {
        addedFavoriteURIs.append(uri)
        await duringAddFavorite?()
        return favoriteSucceeds
    }

    func removeFavorite(mediaType: String, libraryItemID: String) async -> Bool {
        removedFavorites.append("\(mediaType):\(libraryItemID)")
        return favoriteSucceeds
    }

    func addToLibrary(uri: String) async -> Bool {
        addedLibraryURIs.append(uri)
        return favoriteSucceeds
    }

    func trackLinks(uri _: String) async -> MusicTrackLinks? { links }
    func setLinks(_ newLinks: MusicTrackLinks?) { links = newLinks }
}
