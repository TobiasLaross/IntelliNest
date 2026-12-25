@testable import IntelliNest
import XCTest

/// Covers where the playlist stars are read from and how reads and taps on the star
/// interleave. An extension on `MusicViewModelTests` to reuse its stubbed setup.
@MainActor
extension MusicViewModelTests {
    // MARK: - Favourites are per Music Assistant user

    /// Stubs `get_library`, which answers for Home Assistant's own MA user.
    private func stubHomeAssistantLibrary(names: [String]) {
        var components = URLComponents(string: GlobalConstants.baseInternalUrlString)!
        components.path = "/api/services/music_assistant/get_library"
        components.queryItems = [URLQueryItem(name: "return_response", value: "true")]
        let url = components.url!
        let items = names.map { "{\"uri\":\"library://playlist/\($0)\",\"name\":\"\($0)\"}" }.joined(separator: ",")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        URLProtocolStub.setStub(for: url, data: Data("{\"service_response\":{\"items\":[\(items)]}}".utf8),
                                response: response, error: nil)
    }

    func testRefreshReadsFavouritesFromTheUserTheStarWritesWith() async {
        struct FavouritesCase {
            let description: String
            let loaded: [String]
            let socket: [String]?
            let expected: [String]
        }
        // Home Assistant's user only has "Lugnt" starred in every case.
        let cases = [
            FavouritesCase(description: "the socket's favourites win", loaded: [], socket: ["Lugnt", "Trolle"],
                           expected: ["Lugnt", "Trolle"]),
            FavouritesCase(description: "no favourites on the socket is an answer", loaded: ["Lugnt"], socket: [], expected: []),
            FavouritesCase(description: "an unreachable socket keeps the loaded stars", loaded: ["Trolle"], socket: nil,
                           expected: ["Trolle"]),
            FavouritesCase(description: "Home Assistant fills an empty list", loaded: [], socket: nil, expected: ["Lugnt"])
        ]
        stubHomeAssistantLibrary(names: ["Lugnt"])
        func items(_ names: [String]) -> [MusicSearchItem] {
            names.map { playlistItem(uri: "library://playlist/\($0)", name: $0) }
        }
        for testCase in cases {
            let socket = StubMusicAssistantQueueSocket()
            await socket.setFavorites(testCase.socket.map(items))
            let model = makeViewModel(spotify: StubSpotifyPlaylistService(authorized: false), socket: socket)
            model.maFavorites = items(testCase.loaded)
            await model.refreshFavorites()
            XCTAssertEqual(model.maFavorites.map(\.name), testCase.expected, testCase.description)
        }
    }

    func testReadStartedBeforeATapDoesNotOverwriteTheStar() async {
        let socket = StubMusicAssistantQueueSocket()
        await socket.setFavorites([])
        let model = makeViewModel(spotify: StubSpotifyPlaylistService(authorized: false), socket: socket)
        let playlist = spotifyPlaylist()
        await socket.setDuringFavoritesRead {
            // The tap lands mid-read, and its own reload can't reach the socket.
            await socket.setDuringFavoritesRead(nil)
            await socket.setFavorites(nil)
            await model.toggleFavorite(playlist)
        }
        await model.refreshFavorites()
        XCTAssertTrue(model.isSaved(playlist))
    }

    func testUnstarringTheLastFavouriteIsNotRefilledByHomeAssistant() async {
        stubHomeAssistantLibrary(names: ["Lugnt"])
        let model = makeViewModel(spotify: StubSpotifyPlaylistService(authorized: false), socket: StubMusicAssistantQueueSocket())
        let playlist = playlistItem(uri: "library://playlist/42", name: "Lugnt")
        model.maFavorites = [playlist]
        await model.toggleFavorite(playlist)
        XCTAssertFalse(model.isSaved(playlist))
    }

    func testUnstarLooksUpTheLibraryIDWhenOnlyTheSpotifyItemIsHeld() async {
        let socket = StubMusicAssistantQueueSocket()
        let model = makeViewModel(spotify: StubSpotifyPlaylistService(authorized: false), socket: socket)
        let playlist = spotifyPlaylist()
        model.maFavorites = [playlist]
        await socket.setFavorites([playlistItem(uri: "library://playlist/22", name: playlist.name)])
        await model.toggleFavorite(playlist)
        let removed = await socket.removedFavorites
        XCTAssertEqual(removed, ["playlist:22"])
        XCTAssertTrue(bannerTitles.isEmpty)
    }

    func testParseSocketPlaylists() {
        // Trimmed from a real `music/playlists/library_items` reply.
        let json = """
        [{"item_id":"37","uri":"library://playlist/37","name":"Trolle & Trolla","favorite":true,
          "metadata":{"images":[{"path":"https://mosaic.scdn.co/640/cover","remotely_accessible":true}]}},
         {"name":"No uri"}]
        """
        let expected = MusicSearchItem(uri: "library://playlist/37", name: "Trolle & Trolla", mediaType: .playlist,
                                       imageURL: "https://mosaic.scdn.co/640/cover", artist: nil)
        let cases: [(json: String, expected: [MusicSearchItem]?)] = [(json, [expected]), ("[]", []), ("{}", nil), ("", nil)]
        for testCase in cases {
            XCTAssertEqual(MusicSearchItem.parseSocketPlaylists(Data(testCase.json.utf8)), testCase.expected, testCase.json)
        }
    }

    func testReadStartedWhileTheStarIsBeingSavedDoesNotOverwriteIt() async {
        let socket = StubMusicAssistantQueueSocket()
        await socket.setFavorites([])
        let model = makeViewModel(spotify: StubSpotifyPlaylistService(authorized: false), socket: socket)
        let playlist = spotifyPlaylist()
        let saving = AsyncStream.makeStream(of: Void.self)
        let readStarted = AsyncStream.makeStream(of: Void.self)
        let toggled = AsyncStream.makeStream(of: Void.self)
        await socket.setDuringAddFavorite {
            saving.continuation.finish()
            for await _ in readStarted.stream {}
        }
        await socket.setDuringFavoritesRead {
            // This read holds the old list until the tap and its own reload are done.
            await socket.setDuringFavoritesRead(nil)
            await socket.setFavorites(nil)
            readStarted.continuation.finish()
            for await _ in toggled.stream {}
        }
        let staleRead = Task {
            for await _ in saving.stream {}
            await model.refreshFavorites()
        }
        await model.toggleFavorite(playlist)
        toggled.continuation.finish()
        await staleRead.value
        XCTAssertTrue(model.isSaved(playlist))
    }
}
