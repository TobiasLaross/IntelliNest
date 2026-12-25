//
//  MusicViewModel.swift
//  IntelliNest
//
//  Created by Tobias on 2026-06-09.
//

import Foundation

@MainActor
class MusicViewModel: ObservableObject, Reloadable {
    /// The six controllable Music Assistant speakers, in display order.
    static let speakerIDs: [EntityId] = [
        .mediaPlayerKitchen,
        .mediaPlayerGuestRoom,
        .mediaPlayerPlayroom,
        .mediaPlayerLivingRoom,
        .mediaPlayerOutdoorTable,
        .mediaPlayerSpa
    ]

    /// Maps four of the controllable speakers to their native Sonos hardware
    /// entity (same physical device). The two AirPlay rooms (outdoor table, spa)
    /// have no separate hardware entity and so can't diverge — they're absent here.
    static let hardwareTwinIDs: [EntityId: EntityId] = [
        .mediaPlayerLivingRoom: .mediaPlayerLivingRoomSonos,
        .mediaPlayerKitchen: .mediaPlayerKitchenSonos,
        .mediaPlayerGuestRoom: .mediaPlayerGuestRoomSonos,
        .mediaPlayerPlayroom: .mediaPlayerPlayroomSonos
    ]

    @Published var speakers: [EntityId: MediaPlayerEntity]
    /// The native Sonos hardware entities, keyed by the Music Assistant speaker
    /// they back. Read as the source of truth for the now-playing display when the
    /// MA queue entity has gone stale (playback started outside the app's queue).
    @Published var hardwareTwins: [EntityId: MediaPlayerEntity] = [:]
    @Published var activeSpeakerID: EntityId?
    /// Drives the room sheet; the rooms show inline instead while none is active.
    @Published var isShowingSpeakerPicker = false
    /// Drives the full-screen player opened from the mini player.
    @Published var isShowingNowPlaying = false
    @Published var searchText = ""
    @Published var searchSections: [MusicSearchSection] = []
    @Published var hasSearched = false
    @Published var isSearching = false
    /// The artist or album opened from the search results, presented in its own
    /// sheet over the music screen.
    @Published var browsingArtist: MusicSearchItem?
    @Published var playlistTracks: [MusicPlaylistTrack] = []
    /// The playlist `playlistTracks` was loaded for, whichever surface opened it.
    /// Lets an add-to-playlist refresh the list it is looking at without the caller
    /// having to know how the detail was presented.
    var lastBrowsedPlaylist: MusicSearchItem?
    @Published var isLoadingPlaylist = false
    /// The favourites shown for quick launch in place of the speaker list: the
    /// huset Spotify library (minus the per-person sections) unioned with any
    /// Music Assistant favourite not yet mirrored into that library, so a freshly
    /// starred playlist appears here at once. Loaded on the first reload.
    @Published var favoritePlaylists: [MusicSearchItem] = []
    /// "Senast spelade": playing now, unlisted session plays, then MA's `last_played`.
    @Published var recentlyPlayedPlaylists: [MusicSearchItem] = []
    /// MA's `last_played_desc` listing as last fetched — MA *library* playlists only.
    var maRecentlyPlayedPlaylists: [MusicSearchItem] = []
    /// Playlists started from the app this session, newest first; resets on relaunch.
    var sessionPlayedPlaylists: [MusicSearchItem] = []
    /// The fire-and-forget MA library add after a playlist launch; tests await it.
    var pendingLibraryAddTask: Task<Void, Never>?
    /// A library playlist opened to browse from the music screen, in its own sheet.
    @Published var browsingLibraryPlaylist: MusicSearchItem?
    @Published var playerBrowsingPlaylist: MusicSearchItem? // Opened by the player's "Spelar från" link.
    /// The playlists favourited in Music Assistant (`library://playlist/<id>` items). Drives the star fill (matched
    /// by name) and carries the library id needed to unfavourite over the socket. With MA's Spotify 2-way sync on,
    /// this mirrors what the huset account follows on Spotify.
    @Published var maFavorites: [MusicSearchItem] = []
    /// Counts star changes, so a favourites read that started before a tap can't overwrite it.
    var favoriteEditCount = 0
    /// Whether the user is logged into Spotify. Drives the login warning triangle, shown only while logged out.
    @Published var isSpotifyAuthorized = false
    /// The playlist each room is playing from, keyed by the speaker it was started
    /// on, so two rooms playing different things each keep their own source. Read
    /// through `nowPlayingSourcePlaylist` in `MusicViewModel+Rooms`.
    @Published var sourcePlaylistsBySpeaker: [EntityId: MusicSearchItem] = [:] {
        didSet { applyRecentlyPlayed() }
    }

    /// URIs of tracks currently in the user's Spotify Liked Songs, driving the
    /// song favourite star wherever a track is shown. Loaded on demand per view.
    @Published var savedSongURIs: Set<String> = []
    /// Spotify ids of the account playlists the user can edit (owned or
    /// collaborative). Gates the add-to-playlist picker and the remove action.
    @Published var editablePlaylistSpotifyIDs: Set<String> = []
    /// The queue shown on the Queue screen: the current track and the upcoming
    /// tracks for the active speaker's group leader.
    @Published var queue: MusicQueue = .empty
    @Published var isLoadingQueue = false
    /// Drives the Queue sheet presented from the now-playing area.
    @Published var isShowingQueue = false
    /// Tracks the app enqueued this session, newest last. Used as the "Näst på
    /// tur" fallback when the live queue contents can't be read over the socket.
    @Published var sessionEnqueuedItems: [MusicQueueItem] = []
    /// Queue-item ids of tracks the user enqueued by hand (play next / add to
    /// queue): synthetic session ids before the live queue is read, real server
    /// ids after reconciliation. Drives the "I kö" grouping on the Queue screen.
    /// Music Assistant's queue carries no origin marker, so the app tracks this
    /// itself. Reconciled against the live queue on each load. Tracked per session
    /// only — like `nowPlayingSourcePlaylist`, the grouping resets after a relaunch
    /// rather than risk mislabelling playlist tracks from stale persisted state.
    var manualQueueItemIDs: Set<String> = []
    /// Monotonic sequence for synthetic session-item ids. Never decreases, so a
    /// remove-then-re-add of the same track can't reuse an id still in the list
    /// (a plain count would collide).
    var sessionEnqueueSequence = 0
    /// One section per configured personal account that currently has public
    /// playlists, in configured order, rendered below "Favoriter". Accounts with
    /// no playlists (empty/failed fetch, or logged out) are kept off the list.
    @Published var personalPlaylistSections: [PersonalPlaylistSection] = []
    /// Speakers with an in-flight join/unjoin. Home Assistant applies a group
    /// change a beat after the call returns, so each grouping row shows a small
    /// spinner while its speaker is in this set — bridging the gap between the tap
    /// and the refreshed membership. Mutated by the grouping calls in
    /// `MusicViewModel+Grouping`.
    @Published var pendingGroupingSpeakers: Set<EntityId> = []
    /// Speakers with a play/pause Home Assistant hasn't confirmed yet. Their play
    /// button shows a spinner, and reloads keep the requested state instead of
    /// flipping it back while Music Assistant is still starting the stream.
    @Published var pendingPlaybackSpeakers: Set<EntityId> = []
    /// Drives the inline lyrics peek inside the now-playing card.
    @Published var isLyricsExpanded = false
    /// Drives the full-screen lyrics sheet opened from the peek.
    @Published var isShowingFullLyrics = false
    /// The lyrics loaded for the current track (synced, plain, or not found).
    @Published var lyrics: LyricsResult = .notFound
    /// Whether a lyrics fetch is in flight, so the UI shows a spinner instead of
    /// flashing "not found" while a new track's lyrics load.
    @Published var isLoadingLyrics = false
    /// A manual timing nudge added to every synced-lyrics lookup so the user can
    /// scroll a line to "now" and correct drifting LRC timestamps. Reset to 0 on
    /// each track change (offset-per-track).
    @Published var lyricsOffset: TimeInterval = 0
    /// The track (title+artist) whose lyrics are currently applied, so a refresh
    /// only refetches when the song actually changes. Latched **only on a
    /// successful** load, so a transient failure doesn't permanently suppress
    /// retries. Set by `MusicViewModel+Lyrics`.
    var lyricsTrackKey: String?
    /// The track key of an in-flight lyrics fetch, used to dedupe concurrent
    /// requests for the same song without latching the cached key. Set by
    /// `MusicViewModel+Lyrics`.
    var inFlightLyricsKey: String?

    /// An optimistic playback position (set by a seek or a pause) the reload loop
    /// keeps on the active speaker until Home Assistant confirms it, so a transient
    /// pre-seek / mid-pause position can't snap the scrubber and lyrics back. Read
    /// and cleared in `reloadSpeakers`; set by the transport calls in
    /// `MusicViewModel+Playback`.
    var positionHold: PlaybackPositionHold?

    var isReloading = false
    private var hasSelectedDefaultSpeaker = false
    /// Read/written by the library-playlist loader in `MusicViewModel+Playback`.
    var hasLoadedLibrary = false
    /// Guards the one-time load of the Spotify account's playlists. Reset after a
    /// favourite toggle so the favourites section reflects the change next reload.
    var hasLoadedSpotifyPlaylists = false
    /// Guards the one-time Spotify-library → MA-favourite sync so it runs once per
    /// session and can't re-add a playlist the user just unstarred.
    var hasSyncedSpotifyFavorites = false
    /// Bumped on sign-out so a mid-fetch playlist refresh can't restore the old account.
    var spotifySignOutCount = 0
    /// Increments on every search so a slow, older response can't overwrite the
    /// results of a newer query. Internal so `MusicViewModel+Search` can bump it.
    var searchRequestToken = 0
    /// The query whose results `searchSections` currently holds, so pressing Enter
    /// on a query the debounced background search already fetched doesn't pay for a
    /// second round trip. Nil whenever the results are empty or stale.
    var lastCompletedSearchQuery: String?
    /// The in-flight debounced search, cancelled on the next keystroke so only the
    /// pause the user actually stopped at reaches Home Assistant.
    var pendingSearchTask: Task<Void, Never>?
    /// The in-flight seek. A seek resolves the group leader asynchronously before
    /// routing the command, so this is what a test awaits to know the command has
    /// reached `RestAPIService` — whose `lastCommandTask` then covers the POST.
    var pendingSeekTask: Task<Void, Never>?
    /// Per speaker: the confirm-and-retry loop of a play/pause (awaited by tests),
    /// and its POST in flight, which a force pause waits out so the pause lands last.
    var pendingPlaybackTasks: [EntityId: Task<Void, Never>] = [:]
    var playbackSendTasks: [EntityId: Task<Void, Never>] = [:]
    /// URIs of the playlists the huset Spotify library carries. A personal playlist
    /// found on its owner's public profile is deliberately absent, which keeps the
    /// MA auto-favourite sync from following somebody's whole public catalogue.
    var husetLibraryPlaylistURIs: Set<String> = []
    /// The library section the user opened via "Visa alla", shown full-screen with
    /// its own filter field. Nil while no section is expanded.
    @Published var expandedLibrarySection: MusicLibrarySection?
    /// Playlist URIs pinned to the start screen, per library section id, in pin
    /// order. Managed by `MusicViewModel+Library`.
    @Published var pinnedPlaylistURIs: [String: [String]] = [:]
    let pinnedPlaylistStore: PinnedPlaylistStore
    /// The library as last loaded, drawn at launch so the network fetch only refreshes it.
    let libraryCache: MusicLibraryCache

    /// Injected dependencies — internal (not private) so the playback/playlist
    /// methods extracted into `MusicViewModel+Playback` can reach them.
    let restAPIService: RestAPIService
    let setErrorBannerText: StringStringClosure
    /// Reads the account's playlists and saves/removes playlists in the user's
    /// Spotify library. Defaults to a disabled no-op so previews and non-Spotify
    /// tests need no setup.
    let spotify: SpotifyPlaylistService
    /// Reads and edits the Music Assistant queue over its WebSocket (the commands
    /// Home Assistant exposes no REST service for). Defaults to a disabled no-op
    /// so previews and tests need no socket.
    let queueSocket: MusicAssistantQueueSocket
    /// Fetches lyrics for the now-playing track. Defaults to a disabled no-op so
    /// previews and tests reach no network; the real LRCLIB/lyrics.ovh service is
    /// injected by the `Navigator`.
    let lyricsService: LyricsService
    /// The personal accounts whose public playlists are surfaced as their own
    /// sections. Injectable so tests can exercise multiple-account ordering and the
    /// hide-when-empty rule without depending on the baked-in list.
    let personalAccounts: [SpotifyPersonalAccount]
    /// The logged-in app user, read when building the personal sections so the
    /// viewer's own playlists are shown first (each section is titled by its
    /// owner's name). Injected as a closure so tests don't depend on shared
    /// `UserDefaults`.
    let currentUser: @MainActor () -> User
    /// The pause between the last keystroke and the Music Assistant search it
    /// triggers. Injected as a closure for the same reason as the group recheck
    /// below: a test drives the debounce without sleeping.
    let searchDebounce: @MainActor () async -> Void
    /// Pauses between the reloads that confirm a group change landed. Home Assistant
    /// applies the membership a beat after the service call returns, so it has to be
    /// re-read rather than trusted once. Injected so tests confirm without wall time.
    let waitBeforeGroupRecheck: @MainActor () async -> Void
    /// Pauses between the reads that confirm a play/pause landed. Injected for the
    /// same reason as `waitBeforeGroupRecheck`.
    let waitBeforePlaybackRecheck: @MainActor () async -> Void

    /// Reads/writes the last speaker the user controlled, so it can be
    /// pre-selected when the music view next opens. Injected as closures so tests
    /// don't depend on shared `UserDefaults`.
    let loadLastSpeaker: @MainActor () -> EntityId?
    let saveLastSpeaker: @MainActor (EntityId) -> Void

    /// Speakers that are reachable right now, in the fixed display order, each
    /// mirroring its hardware twin so the now-playing metadata and play indicator
    /// reflect what's actually audible. Reachability is judged on the raw Music
    /// Assistant entity (the control path) — never the mirrored copy, whose twin
    /// could otherwise paint an `unavailable` MA entity as playing and make an
    /// uncontrollable speaker look selectable.
    var availableSpeakers: [MediaPlayerEntity] {
        Self.speakerIDs
            .filter { speakers[$0]?.isUnavailable == false }
            .compactMap { displayedSpeaker($0) }
    }

    /// The raw Music Assistant entity for the active speaker. Used by the playback,
    /// grouping, and volume commands, which must target the MA entity — not the
    /// mirrored display copy. The now-playing card reads `displayedActiveSpeaker`.
    var activeSpeaker: MediaPlayerEntity? {
        guard let activeSpeakerID else {
            return nil
        }
        return speakers[activeSpeakerID]
    }

    init(restAPIService: RestAPIService,
         setErrorBannerText: @escaping StringStringClosure = { _, _ in },
         spotify: SpotifyPlaylistService = DisabledSpotifyPlaylistService(),
         queueSocket: MusicAssistantQueueSocket = DisabledMusicAssistantQueueSocket(),
         lyricsService: LyricsService = DisabledLyricsService(),
         personalAccounts: [SpotifyPersonalAccount] = SpotifyPersonalAccount.configured,
         currentUser: @escaping @MainActor () -> User = { UserManager.currentUser },
         pinnedPlaylistStore: PinnedPlaylistStore = .userDefaults,
         libraryCache: MusicLibraryCache = .disabled,
         loadLastSpeaker: @escaping @MainActor () -> EntityId? = {
             UserDefaults.shared.string(forKey: StorageKeys.lastMusicSpeaker.rawValue).flatMap { EntityId(rawValue: $0) }
         },
         saveLastSpeaker: @escaping @MainActor (EntityId) -> Void = {
             UserDefaults.shared.set($0.rawValue, forKey: StorageKeys.lastMusicSpeaker.rawValue)
         },
         searchDebounce: @escaping @MainActor () async -> Void = {
             try? await Task.sleep(for: .milliseconds(400))
         },
         waitBeforeGroupRecheck: @escaping @MainActor () async -> Void = {
             try? await Task.sleep(for: .seconds(1))
         },
         waitBeforePlaybackRecheck: @escaping @MainActor () async -> Void = {
             try? await Task.sleep(for: .seconds(1))
         }) {
        self.restAPIService = restAPIService
        self.setErrorBannerText = setErrorBannerText
        self.spotify = spotify
        self.queueSocket = queueSocket
        self.lyricsService = lyricsService
        self.personalAccounts = personalAccounts
        self.currentUser = currentUser
        self.pinnedPlaylistStore = pinnedPlaylistStore
        pinnedPlaylistURIs = pinnedPlaylistStore.load()
        self.libraryCache = libraryCache
        self.loadLastSpeaker = loadLastSpeaker
        self.saveLastSpeaker = saveLastSpeaker
        self.searchDebounce = searchDebounce
        self.waitBeforeGroupRecheck = waitBeforeGroupRecheck
        self.waitBeforePlaybackRecheck = waitBeforePlaybackRecheck
        isSpotifyAuthorized = spotify.isAuthorized
        var initialSpeakers: [EntityId: MediaPlayerEntity] = [:]
        for speakerID in Self.speakerIDs {
            initialSpeakers[speakerID] = MediaPlayerEntity(entityId: speakerID)
        }
        speakers = initialSpeakers
        restoreCachedLibrary()
    }

    func reload() async {
        await withReloadGuard {
            await self.reloadSpeakers()
            self.selectDefaultSpeakerIfNeeded()
            self.dropActiveSpeakerIfUnavailable()
            self.dropSourcePlaylistIfDiverged()
        }
        await loadLibraryPlaylistsIfNeeded()
        await refreshQueueIfShowing()
    }

    /// Re-fetches every speaker entity in parallel and republishes it. Split out
    /// from `reload()` so a grouping change (in `MusicViewModel+Grouping`) can
    /// confirm the new membership right away instead of waiting for the next
    /// 5-second loop.
    func reloadSpeakers() async {
        let service = restAPIService
        await withTaskGroup(of: (EntityId, MediaPlayerEntity)?.self) { group in
            for speakerID in Self.speakerIDs {
                group.addTask {
                    do {
                        let speaker = try await service.reload(entityId: speakerID, entityType: MediaPlayerEntity.self)
                        return (speakerID, speaker)
                    } catch {
                        Log.error("Failed to reload speaker: \(speakerID): \(error)")
                        return nil
                    }
                }
            }

            for await result in group {
                if let (speakerID, speaker) = result {
                    self.speakers[speakerID] = reconcileOptimisticState(speakerID: speakerID, fresh: speaker)
                }
            }
        }
        await reloadHardwareTwins()
    }

    /// Applies the pending position hold to a freshly reloaded speaker. Only the
    /// active speaker (whose position drives the scrubber and lyrics) is held; every
    /// other speaker is published as-is. Drops the hold once HA confirms the position
    /// or it expires. Internal so the targeted `refreshActiveSpeaker` in
    /// `MusicViewModel+Playback` reuses it and doesn't clobber a just-seeked position.
    func reconcilePositionHold(speakerID: EntityId, fresh: MediaPlayerEntity) -> MediaPlayerEntity {
        guard speakerID == activeSpeakerID, let hold = positionHold else {
            return fresh
        }
        let (entity, stillPending) = hold.reconcile(fresh, asOf: Date())
        if !stillPending {
            positionHold = nil
        }
        return entity
    }

    /// On the first reload after the view appears, default the active speaker to
    /// whatever is currently playing, falling back to the last speaker the user
    /// controlled (if it's reachable). If neither applies, leave it unselected so
    /// the picker is shown. Runs only once so it never overrides a manual pick.
    private func selectDefaultSpeakerIfNeeded() {
        guard !hasSelectedDefaultSpeaker else {
            return
        }
        hasSelectedDefaultSpeaker = true
        if let playing = availableSpeakers.first(where: { $0.isPlaying }) {
            activeSpeakerID = playing.entityId
        } else if let lastUsed = loadLastSpeaker(),
                  availableSpeakers.contains(where: { $0.entityId == lastUsed }) {
            activeSpeakerID = lastUsed
        }
    }

    private func dropActiveSpeakerIfUnavailable() {
        if let activeSpeakerID, speakers[activeSpeakerID]?.isUnavailable == true {
            self.activeSpeakerID = nil
        }
    }

    func selectSpeaker(_ entityID: EntityId) {
        // A different speaker has its own position; drop any hold tied to the old one.
        if entityID != activeSpeakerID {
            positionHold = nil
        }
        activeSpeakerID = entityID
        saveLastSpeaker(entityID)
    }
}
