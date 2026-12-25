//
//  RestAPIService+Music.swift
//  IntelliNest
//
//  Created by Tobias on 2026-06-09.
//

import Foundation

extension RestAPIService {
    /// Calls `music_assistant.search` with `?return_response` and decodes the
    /// grouped result body. Music Assistant search is the only service in the
    /// app that returns a response body, so it gets a dedicated POST path that
    /// reads the JSON back instead of going through `sendPostRequest` (which
    /// discards bodies).
    func searchMusic(query: String, limit: Int = 25) async throws -> MusicSearchResponse {
        let path = "/api/services/\(Domain.musicAssistant.rawValue)/\(Action.search.rawValue)"
        var json = [JSONKey: Any]()
        json[.configEntryID] = GlobalConstants.musicAssistantConfigEntryID
        json[.name] = query
        json[.mediaType] = MusicMediaType.allCases.map(\.rawValue)
        json[.limit] = limit

        let data = try await postExpectingResponseData(path: path, json: json)
        return try decodeSearchResponse(from: data)
    }

    /// Fetches the most recently played playlists from the Music Assistant
    /// library. Music Assistant tracks last-played, so `order_by:
    /// last_played_desc` returns them newest-first across every source (not just
    /// plays started in this app). The favourite filter is left off so a played
    /// non-favourite still shows up.
    func getRecentlyPlayedPlaylists(limit: Int = 5) async throws -> [MusicSearchItem] {
        try await getLibraryPlaylists(favorite: nil, orderBy: "last_played_desc", limit: limit)
    }

    /// Fetches the favourited playlists from the Music Assistant library. These are
    /// `library://playlist/<id>` items whose `<id>` is the library id needed to
    /// unfavourite over the socket. These are the favourites of Home Assistant's own
    /// Music Assistant user, so the star only uses them when the socket is out of reach.
    func getFavoritePlaylists(limit: Int = 100) async throws -> [MusicSearchItem] {
        try await getLibraryPlaylists(favorite: true, orderBy: "sort_name", limit: limit)
    }

    /// Searches the Music Assistant library's playlists by name — favourited or
    /// not — so a caller can tell whether a playlist is already in the library.
    func searchLibraryPlaylists(name: String, limit: Int = 25) async throws -> [MusicSearchItem] {
        try await getLibraryPlaylists(favorite: nil, orderBy: "sort_name", limit: limit, search: name)
    }

    /// Shared `get_library` call for playlists (`?return_response`). `favorite`
    /// and `search` apply their filters only when non-nil.
    private func getLibraryPlaylists(favorite: Bool?,
                                     orderBy: String,
                                     limit: Int,
                                     search: String? = nil) async throws -> [MusicSearchItem] {
        let path = "/api/services/\(Domain.musicAssistant.rawValue)/\(Action.getLibrary.rawValue)"
        var json = [JSONKey: Any]()
        json[.configEntryID] = GlobalConstants.musicAssistantConfigEntryID
        json[.mediaType] = MusicMediaType.playlist.rawValue
        if let favorite {
            json[.favorite] = favorite
        }
        if let search {
            json[.search] = search
        }
        json[.orderBy] = orderBy
        json[.limit] = limit

        let data = try await postExpectingResponseData(path: path, json: json)
        let decoder = JSONDecoder()
        if let wrapper = try? decoder.decode(MusicLibraryServiceResponse.self, from: data) {
            return wrapper.serviceResponse.playlists
        }
        return try decoder.decode(MusicLibraryResponse.self, from: data).playlists
    }

    /// Browses a playlist's tracks via `media_player.browse_media`. The browse
    /// runs against `entityID` (any available speaker), but only reads the
    /// playlist contents — it does not change what that speaker is playing.
    func browsePlaylistTracks(playlistURI: String, on entityID: EntityId) async throws -> [MusicPlaylistTrack] {
        let path = "/api/services/\(Domain.mediaPlayer.rawValue)/\(Action.browseMedia.rawValue)"
        var json = [JSONKey: Any]()
        json[.entityID] = entityID.rawValue
        json[.mediaContentType] = MusicMediaType.playlist.rawValue
        json[.mediaContentID] = playlistURI

        let data = try await postExpectingResponseData(path: path, json: json)
        let decoder = JSONDecoder()
        if let wrapper = try? decoder.decode(MusicPlaylistBrowseServiceResponse.self, from: data) {
            return wrapper.serviceResponse.tracks
        }
        return try decoder.decode(MusicPlaylistBrowseResponse.self, from: data).tracks
    }

    private static let musicBrowseContentType = "music"

    /// Browses an artist's or album's children via `media_player.browse_media` —
    /// an artist's albums and top tracks, an album's tracks. Same call shape as the
    /// playlist browse and, like it, read-only: it does not change what `entityID`
    /// is playing.
    func browseArtistItems(uri: String, on entityID: EntityId) async throws -> [MusicSearchItem] {
        let path = "/api/services/\(Domain.mediaPlayer.rawValue)/\(Action.browseMedia.rawValue)"
        var json = [JSONKey: Any]()
        json[.entityID] = entityID.rawValue
        // Music Assistant's browse only resolves an artist or album uri under the
        // generic "music" type; "artist" or "album" answers 500 "Media not found".
        json[.mediaContentType] = Self.musicBrowseContentType
        json[.mediaContentID] = uri

        let data = try await postExpectingResponseData(path: path, json: json)
        let decoder = JSONDecoder()
        if let wrapper = try? decoder.decode(MusicArtistBrowseServiceResponse.self, from: data) {
            return wrapper.serviceResponse.items
        }
        return try decoder.decode(MusicArtistBrowseResponse.self, from: data).items
    }

    /// Reads the active queue for `entityID` via `music_assistant.get_queue`
    /// (`?return_response`). Returns the queue id (needed to target the WebSocket
    /// delete command), the current item ("Spelas nu"), and the immediate next
    /// item. The full upcoming list is fetched separately over the Music Assistant
    /// WebSocket, since `get_queue` only carries the current/next item; the next
    /// item backs "Näst på tur" over REST when that socket is unreachable.
    func getQueue(on entityID: EntityId) async throws -> MusicQueueState {
        let path = "/api/services/\(Domain.musicAssistant.rawValue)/\(Action.getQueue.rawValue)"
        var json = [JSONKey: Any]()
        json[.entityID] = entityID.rawValue

        let data = try await postExpectingResponseData(path: path, json: json)
        return MusicGetQueueParser.parse(data)
    }

    /// POSTs a service call with `?return_response` and returns the response
    /// body, retrying against the external URL when the internal one fails.
    /// Used by the music services that read data back (search, browse).
    private func postExpectingResponseData(path: String, json: [JSONKey: Any]) async throws -> Data {
        let queryParams = ["return_response": "true"]
        let jsonData = createJSONData(json: json)

        guard let request = createURLRequest(path: path, jsonData: jsonData, queryParams: queryParams, method: .post) else {
            throw EntityError.badRequest
        }

        let (statusCode, data) = await sendRequest(request)
        if statusCode == statusCodeOK, let data {
            return data
        }

        let url = request.url?.absoluteString ?? ""
        guard !url.contains(GlobalConstants.baseExternalUrlString) else {
            throw EntityError.httpRequestFailure
        }
        guard let externalRequest = createURLRequest(shouldForceExternalURL: true,
                                                     path: path,
                                                     jsonData: jsonData,
                                                     queryParams: queryParams,
                                                     method: .post) else {
            throw EntityError.badRequest
        }
        let (externalStatusCode, externalData) = await sendRequest(externalRequest)
        guard externalStatusCode == statusCodeOK, let externalData else {
            throw EntityError.httpRequestFailure
        }
        return externalData
    }

    /// The service envelope wraps the actual result under `service_response`.
    /// Decode that wrapper when present, otherwise decode the body directly.
    private func decodeSearchResponse(from data: Data) throws -> MusicSearchResponse {
        let decoder = JSONDecoder()
        if let wrapper = try? decoder.decode(MusicSearchServiceResponse.self, from: data) {
            return wrapper.serviceResponse
        }
        return try decoder.decode(MusicSearchResponse.self, from: data)
    }

    /// Replaces the active speaker's queue and starts playback of `mediaID`
    /// (a `spotify://…` uri). Returns whether the request succeeded so the
    /// caller can surface a failure instead of showing a false playing state.
    /// `radioMode` asks Music Assistant to keep filling the queue with similar
    /// tracks after `mediaID`.
    @discardableResult
    func playMedia(on entityID: EntityId,
                   mediaID: String,
                   mediaType: MusicMediaType,
                   enqueue: String = "replace",
                   radioMode: Bool = false) async -> Bool {
        var json = [JSONKey: Any]()
        json[.entityID] = entityID.rawValue
        json[.mediaID] = mediaID
        json[.mediaType] = mediaType.rawValue
        json[.enqueue] = enqueue
        if radioMode {
            json[.radioMode] = true
        }
        return await sendPostWithSilentFailover(domain: .musicAssistant, action: .playMedia, json: json)
    }

    func mediaTransport(entityID: EntityId, action: Action, reloadTimes: Int = 2) {
        update(entityID: entityID, domain: .mediaPlayer, action: action, reloadTimes: reloadTimes)
    }

    /// Sends the same transport command to several players at once. Each POST is
    /// fire-and-forget: a forced pause deliberately hits entities that may not
    /// own the stream, and the one that rejects it must not raise an error banner.
    func mediaTransport(entityIDs: [EntityId], action: Action, reloadTimes: Int = 3) {
        lastCommandTask = Task {
            await withTaskGroup(of: Void.self) { group in
                for entityID in entityIDs {
                    group.addTask {
                        var json = [JSONKey: Any]()
                        json[.entityID] = entityID.rawValue
                        await self.sendPostRequest(json: json, domain: .mediaPlayer, action: action, fireAndForget: true)
                    }
                }
            }
            triggerRepeatReload(times: reloadTimes)
        }
    }

    func setVolume(entityID: EntityId, volume: Double, reloadTimes: Int = 1) {
        update(entityID: entityID,
               domain: .mediaPlayer,
               action: .volumeSet,
               dataKey: .volumeLevel,
               dataValue: volume,
               reloadTimes: reloadTimes)
    }

    /// Seeks the player to `positionSeconds` from the start of the current track
    /// via `media_player.media_seek`. The repeated reload picks up the new
    /// `media_position`/`media_position_updated_at` so the scrubber and lyrics
    /// settle on the real position after the optimistic jump.
    func seek(entityID: EntityId, positionSeconds: Double, reloadTimes: Int = 2) {
        update(entityID: entityID,
               domain: .mediaPlayer,
               action: .mediaSeek,
               dataKey: .seekPosition,
               dataValue: positionSeconds,
               reloadTimes: reloadTimes)
    }

    func setShuffle(entityID: EntityId, shuffle: Bool, reloadTimes: Int = 2) {
        lastCommandTask = Task {
            var json = [JSONKey: Any]()
            json[.entityID] = entityID.rawValue
            json[.shuffle] = shuffle
            await sendPostRequest(json: json, domain: .mediaPlayer, action: .shuffleSet)
            triggerRepeatReload(times: reloadTimes)
        }
    }

    func setRepeat(entityID: EntityId, repeatMode: MediaRepeatMode, reloadTimes: Int = 2) {
        update(entityID: entityID,
               domain: .mediaPlayer,
               action: .repeatSet,
               dataKey: .repeatMode,
               dataValue: repeatMode.rawValue,
               reloadTimes: reloadTimes)
    }

    /// Adds `memberIDs` into the group led by `leaderID`. When `unjoinFirst` is
    /// set, each member is unjoined from its current group before the join —
    /// Music Assistant accepts a bare `join` on an already-synced player but
    /// silently keeps it in its old group, so re-homing needs the unjoin first.
    /// Returns whether the group change succeeded so the caller can surface a
    /// failure; a failed pre-unjoin aborts before the join is attempted.
    @discardableResult
    func joinSpeakers(leaderID: EntityId, memberIDs: [EntityId], unjoinFirst: Bool = false, reloadTimes: Int = 3) async -> Bool {
        // Track whether any state actually changed so a rejected op doesn't churn
        // reloads, while a partial failure (a pre-unjoin succeeded, then the join
        // failed) still refreshes the speaker that did leave its old group.
        var didMutate = false
        if unjoinFirst {
            for memberID in memberIDs {
                var unjoinJSON = [JSONKey: Any]()
                unjoinJSON[.entityID] = memberID.rawValue
                guard await sendPostWithSilentFailover(domain: .mediaPlayer, action: .unjoin, json: unjoinJSON) else {
                    if didMutate {
                        triggerRepeatReload(times: reloadTimes)
                    }
                    return false
                }
                didMutate = true
            }
        }
        var json = [JSONKey: Any]()
        json[.entityID] = leaderID.rawValue
        json[.groupMembers] = memberIDs.map(\.rawValue)
        let success = await sendPostWithSilentFailover(domain: .mediaPlayer, action: .join, json: json)
        if success || didMutate {
            triggerRepeatReload(times: reloadTimes)
        }
        return success
    }

    /// Removes `memberID` from whatever group it is currently in. Returns whether
    /// the unjoin succeeded so the caller can surface a failure.
    @discardableResult
    func unjoinSpeaker(memberID: EntityId, reloadTimes: Int = 3) async -> Bool {
        var json = [JSONKey: Any]()
        json[.entityID] = memberID.rawValue
        let success = await sendPostWithSilentFailover(domain: .mediaPlayer, action: .unjoin, json: json)
        if success {
            triggerRepeatReload(times: reloadTimes)
        }
        return success
    }

    /// Runs `scriptID` and reports whether Home Assistant accepted it, without the generic error banner
    /// `callScript` raises, so the caller can explain the failure in its own words.
    func runScript(_ scriptID: ScriptID) async -> Bool {
        await sendPostWithSilentFailover(domain: .script, action: .turnOn, json: [.entityID: scriptID.rawValue])
    }

    /// Tries the current URL, then the external one, without ever raising the error banner.
    func sendPostWithSilentFailover(domain: Domain, action: Action, json: [JSONKey: Any]) async -> Bool {
        let path = "/api/services/\(domain.rawValue)/\(action.rawValue)"
        let jsonData = createJSONData(json: json)
        guard let request = createURLRequest(path: path, jsonData: jsonData, method: .post) else {
            return false
        }

        let (statusCode, _) = await sendRequest(request)
        if statusCode == statusCodeOK {
            return true
        }

        let url = request.url?.absoluteString ?? ""
        guard !url.contains(GlobalConstants.baseExternalUrlString),
              let externalRequest = createURLRequest(shouldForceExternalURL: true,
                                                     path: path,
                                                     jsonData: jsonData,
                                                     method: .post) else {
            return false
        }
        let (externalStatusCode, _) = await sendRequest(externalRequest)
        return externalStatusCode == statusCodeOK
    }
}

/// Wrapper for the Home Assistant service-call response envelope.
private struct MusicSearchServiceResponse: Decodable {
    let serviceResponse: MusicSearchResponse

    enum CodingKeys: String, CodingKey {
        case serviceResponse = "service_response"
    }
}

/// Wrapper for the `get_library` service-call response envelope.
private struct MusicLibraryServiceResponse: Decodable {
    let serviceResponse: MusicLibraryResponse

    enum CodingKeys: String, CodingKey {
        case serviceResponse = "service_response"
    }
}

/// Wrapper for the artist/album `browse_media` service-call response envelope.
private struct MusicArtistBrowseServiceResponse: Decodable {
    let serviceResponse: MusicArtistBrowseResponse

    enum CodingKeys: String, CodingKey {
        case serviceResponse = "service_response"
    }
}

/// Wrapper for the `browse_media` service-call response envelope.
private struct MusicPlaylistBrowseServiceResponse: Decodable {
    let serviceResponse: MusicPlaylistBrowseResponse

    enum CodingKeys: String, CodingKey {
        case serviceResponse = "service_response"
    }
}
