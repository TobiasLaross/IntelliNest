//
//  MusicViewModel+Favourites.swift
//  IntelliNest
//
//  Created by Tobias on 2026-06-13.
//

import Foundation

/// Music Assistant favourite (star) handling for playlists, split out of
/// `MusicViewModel+Playback` to keep that file under the file-length limit.
extension MusicViewModel {
    // MARK: - Favourites (Music Assistant)

    /// Whether to show the favourite star: any playlist can be favourited in MA
    /// (and MA's Spotify 2-way sync mirrors it to the follow). Spotify writes are
    /// blocked for this dev-mode app, so the star goes through MA, not Spotify.
    func canFavoritePlaylist(_ playlist: MusicSearchItem) -> Bool {
        playlist.mediaType == .playlist
    }

    /// Whether the playlist is currently favourited in Music Assistant. MA
    /// favourites are `library://` items while the listing is `spotify://`, so
    /// they are matched by normalized name.
    func isSaved(_ playlist: MusicSearchItem) -> Bool {
        maFavoriteNames.contains(normalizedName(playlist.name))
    }

    var maFavoriteNames: Set<String> {
        Set(maFavorites.map { normalizedName($0.name) })
    }

    /// Resolves the Spotify playlist id for a playlist (used by the add-to-playlist
    /// feature). A `spotify://playlist/<id>` uri gives it directly; a `library://`
    /// item is matched by name against the account's playlists.
    func spotifyPlaylistID(for playlist: MusicSearchItem) -> String? {
        if let id = directSpotifyPlaylistID(from: playlist.uri) {
            return id
        }
        let name = normalizedName(playlist.name)
        let match = favoritePlaylists.first { normalizedName($0.name) == name }
        return match.flatMap { directSpotifyPlaylistID(from: $0.uri) }
    }

    private func directSpotifyPlaylistID(from uri: String) -> String? {
        let prefix = "spotify://playlist/"
        guard uri.hasPrefix(prefix) else {
            return nil
        }
        let id = String(uri.dropFirst(prefix.count))
        return id.isNotEmpty ? id : nil
    }

    /// Lowercased, trimmed playlist name used to match across sources: MA
    /// favourites are `library://` items while the Spotify listing is `spotify://`,
    /// so they can only be reconciled by name. Internal so the playlist loader can
    /// dedupe the favourites union against the Spotify library.
    func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The Music Assistant library id from a `library://playlist/<id>` uri, needed
    /// to unfavourite over the socket.
    private func libraryPlaylistID(from uri: String) -> String? {
        let prefix = "library://playlist/"
        guard uri.hasPrefix(prefix) else {
            return nil
        }
        let id = String(uri.dropFirst(prefix.count))
        return id.isNotEmpty ? id : nil
    }

    /// Ensures the MA favourites are loaded so the star reflects reality when a
    /// playlist detail opens straight from a search result.
    func loadSavedState(for _: MusicSearchItem) async {
        if maFavorites.isEmpty {
            await refreshFavorites()
        }
    }

    /// Toggles the playlist's Music Assistant favourite. MA's Spotify 2-way sync
    /// then follows/unfollows it on Spotify, and the next listing reload reflects
    /// it. Flips the star optimistically; reverts and banners on failure.
    func toggleFavorite(_ playlist: MusicSearchItem) async {
        let wasSaved = isSaved(playlist)
        // Capture the unfavourite target's library id before the optimistic flip
        // removes it from `maFavorites`.
        let removalID = wasSaved ? maLibraryID(matching: playlist, in: maFavorites) : nil
        setFavoriteOptimistically(!wasSaved, playlist: playlist)
        let success: Bool = if wasSaved {
            if let removalID = await resolvedRemovalID(removalID, for: playlist) {
                await queueSocket.removeFavorite(mediaType: "playlist", libraryItemID: removalID)
            } else {
                false
            }
        } else {
            await queueSocket.addFavorite(uri: playlist.uri)
        }
        if success {
            // A read that started while the change was being saved may hold the old list.
            favoriteEditCount += 1
            await refreshFavorites()
        } else {
            setFavoriteOptimistically(wasSaved, playlist: playlist)
            setErrorBannerText("Kunde inte uppdatera favorit", "Det gick inte att ändra favoritmarkeringen")
        }
    }

    /// `loadedID`, or the id read over the socket when the loaded favourite has none: a
    /// star set just before the socket dropped is still held under its Spotify uri.
    private func resolvedRemovalID(_ loadedID: String?, for playlist: MusicSearchItem) async -> String? {
        if let loadedID {
            return loadedID
        }
        return await maLibraryID(matching: playlist, in: queueSocket.favoritePlaylists() ?? [])
    }

    /// The MA library id for the favourite matching `playlist` by name, or nil if
    /// `favorites` holds no match.
    private func maLibraryID(matching playlist: MusicSearchItem, in favorites: [MusicSearchItem]) -> String? {
        let name = normalizedName(playlist.name)
        guard let item = favorites.first(where: { normalizedName($0.name) == name }) else {
            return nil
        }
        return libraryPlaylistID(from: item.uri)
    }

    /// Optimistically flips the favourite-name membership so the star updates
    /// before the socket round-trip completes.
    private func setFavoriteOptimistically(_ favorite: Bool, playlist: MusicSearchItem) {
        favoriteEditCount += 1
        let name = normalizedName(playlist.name)
        if favorite {
            if !maFavorites.contains(where: { normalizedName($0.name) == name }) {
                maFavorites.append(playlist)
            }
        } else {
            maFavorites.removeAll { normalizedName($0.name) == name }
        }
    }

    /// Re-fetches the MA favourites (drives the star state and the unfavourite id
    /// lookup), then the Spotify listing so the per-owner sections reflect any
    /// follow change the 2-way sync propagated, then stars any Spotify-library
    /// playlist that isn't already an MA favourite. Also re-reads "Senast
    /// spelade", which otherwise loads once per session and misses plays started
    /// outside the app — this runs each time the music view appears.
    func refreshFavorites() async {
        // First, since the socket read below runs into its timeout away from home.
        await refreshRecentlyPlayed()
        let maFavoritesLoaded = await loadMAFavorites()
        await refreshSpotifyPlaylists()
        // Only sync once both sides are actually loaded, otherwise an empty MA
        // fetch would make every Spotify playlist look unfavourited and re-add it.
        if maFavoritesLoaded {
            await syncSpotifyLibraryToMAFavorites()
        }
    }

    /// Loads the favourites over the socket, which is the login the star writes with,
    /// and returns whether that worked. Home Assistant's listing belongs to another
    /// Music Assistant user, so it only fills an empty list when the socket is out of
    /// reach and never replaces what the socket or a tap on the star has set.
    private func loadMAFavorites() async -> Bool {
        let editCountAtStart = favoriteEditCount
        if let favorites = await queueSocket.favoritePlaylists() {
            guard favoriteEditCount == editCountAtStart else {
                // The star was tapped meanwhile; that tap reloads the list itself.
                return false
            }
            maFavorites = favorites
            return true
        }
        if maFavorites.isEmpty, favoriteEditCount == 0 {
            do {
                let favorites = try await restAPIService.getFavoritePlaylists()
                if favoriteEditCount == 0 {
                    maFavorites = favorites
                }
            } catch {
                Log.warning("Failed to load favourite playlists: \(error)")
            }
        }
        return false
    }

    /// Auto-favourites in Music Assistant every playlist in the huset Spotify
    /// library that isn't already an MA favourite, so a playlist saved on Spotify
    /// shows a filled star without a manual tap. MA's own 2-way sync is meant to
    /// keep these aligned but doesn't always; this closes the gap. One-way and
    /// additive — it never removes a favourite, so a deliberate unstar isn't undone
    /// — and runs once per session so it can't fight a manual toggle. Best-effort:
    /// per-item failures are ignored.
    func syncSpotifyLibraryToMAFavorites() async {
        guard spotify.isAuthorized, !hasSyncedSpotifyFavorites else {
            return
        }
        // Only playlists the huset library already carries are auto-starred. A
        // personal playlist discovered from its owner's public profile is shown but
        // not followed — silently adding somebody's whole public catalogue to the
        // house library is not what surfacing it was meant to do.
        let personalFromLibrary = personalPlaylistSections.flatMap(\.playlists)
            .filter { husetLibraryPlaylistURIs.contains($0.uri) }
        let libraryPlaylists = favoritePlaylists + personalFromLibrary
        guard libraryPlaylists.isNotEmpty else {
            // Spotify side not loaded yet — leave the latch open so a later refresh
            // retries once the library is available.
            return
        }
        hasSyncedSpotifyFavorites = true
        let alreadyFavorited = maFavoriteNames
        let toFavorite = libraryPlaylists.filter { !alreadyFavorited.contains(normalizedName($0.name)) }
        guard toFavorite.isNotEmpty else {
            return
        }
        var didAddAny = false
        for playlist in toFavorite {
            let added = await queueSocket.addFavorite(uri: playlist.uri)
            didAddAny = didAddAny || added
        }
        // Reload the favourites so the freshly-starred playlists fill their stars.
        if didAddAny {
            _ = await loadMAFavorites()
        }
    }
}
