//
//  MusicSearchResult.swift
//  IntelliNest
//
//  Created by Tobias on 2026-06-09.
//

import Foundation

/// The four media types Music Assistant search returns, in display order.
enum MusicMediaType: String, CaseIterable, Codable {
    case track
    case album
    case artist
    case playlist

    /// Swedish section heading for grouped search results.
    var swedishTitle: String {
        switch self {
        case .track:
            "Låtar"
        case .album:
            "Album"
        case .artist:
            "Artister"
        case .playlist:
            "Spellistor"
        }
    }

    /// Swedish name for one item of this type, shown in front of the artist on a
    /// search hit ("Låt · Victor Leksell") so a mixed list says what each row is.
    var swedishSingular: String {
        switch self {
        case .track:
            "Låt"
        case .album:
            "Album"
        case .artist:
            "Artist"
        case .playlist:
            "Spellista"
        }
    }
}

/// A single Music Assistant search result item. `uri` is the playable media id
/// (e.g. `spotify://track/3SjXx3rbNGk8nCho8YEoz5`).
struct MusicSearchItem: Identifiable, Equatable, Hashable, Codable {
    let uri: String
    let name: String
    let mediaType: MusicMediaType
    let imageURL: String?
    let artist: String?
    /// The Spotify user id of the playlist's owner, when known (set for account
    /// library playlists). Used to split the huset library into per-person
    /// sections; nil for search results and non-playlist items.
    let ownerID: String?

    init(uri: String,
         name: String,
         mediaType: MusicMediaType,
         imageURL: String?,
         artist: String?,
         ownerID: String? = nil) {
        self.uri = uri
        self.name = name
        self.mediaType = mediaType
        self.imageURL = imageURL
        // Spotify's own editorial playlists are owned by "Spotify", which is
        // true of every row on the screen and so says nothing under the title.
        self.artist = artist?.caseInsensitiveCompare("Spotify") == .orderedSame ? nil : artist
        self.ownerID = ownerID
    }

    var id: String { uri }
}

/// One row of the search screen's mixed results list. `isInLibrary` marks the
/// house's own playlists, which carry a badge so they stand out from Spotify's.
struct MusicSearchHit: Identifiable, Equatable {
    let item: MusicSearchItem
    let isInLibrary: Bool

    var id: String { item.uri }
}

/// Results for one media type, used to render grouped sections.
struct MusicSearchSection: Identifiable, Equatable {
    let mediaType: MusicMediaType
    let items: [MusicSearchItem]

    var id: String { mediaType.rawValue }
}

/// Decodes the `music_assistant.search` `return_response` body. The response
/// is a JSON object whose top-level keys are pluralised media types
/// (`tracks`, `albums`, `artists`, `playlists`), each an array of items. Each
/// item carries a `uri`, `name`, optional `image`, and `artists` metadata.
/// A raw Music Assistant media item as returned by both `search` and
/// `get_library`. Carries the playable `uri`, display `name`, an optional cover
/// `image` (under either `image` or `media_image`), and `artists` metadata.
private struct MusicRawMediaItem: Decodable {
    let uri: String?
    let name: String?
    let image: String?
    let artists: [MusicRawArtist]?

    private enum CodingKeys: String, CodingKey {
        case uri
        case name
        case image
        case mediaImage = "media_image"
        case artists
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        uri = try container.decodeIfPresent(String.self, forKey: .uri)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        image = try container.decodeIfPresent(String.self, forKey: .image)
            ?? container.decodeIfPresent(String.self, forKey: .mediaImage)
        artists = try container.decodeIfPresent([MusicRawArtist].self, forKey: .artists)
    }

    /// Builds a `MusicSearchItem` of `mediaType`, or nil when the playable
    /// fields (`uri`, `name`) are missing.
    func searchItem(mediaType: MusicMediaType) -> MusicSearchItem? {
        guard let uri, let name else {
            return nil
        }
        return MusicSearchItem(uri: uri,
                               name: name,
                               mediaType: mediaType,
                               imageURL: image,
                               artist: artists?.first?.name)
    }
}

private struct MusicRawArtist: Decodable {
    let name: String?
}

struct MusicSearchResponse: Decodable {
    let sections: [MusicSearchSection]

    private enum CodingKeys: String, CodingKey {
        case tracks
        case albums
        case artists
        case playlists
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawByType: [(MusicMediaType, CodingKeys)] = [
            (.track, .tracks),
            (.album, .albums),
            (.artist, .artists),
            (.playlist, .playlists)
        ]

        var builtSections: [MusicSearchSection] = []
        for (mediaType, key) in rawByType {
            let rawItems = try container.decodeIfPresent([MusicRawMediaItem].self, forKey: key) ?? []
            let items = rawItems.compactMap { $0.searchItem(mediaType: mediaType) }
            if items.isNotEmpty {
                builtSections.append(MusicSearchSection(mediaType: mediaType, items: items))
            }
        }
        sections = builtSections
    }
}

/// Decodes a `music_assistant.get_library` `return_response` body for playlists.
/// Music Assistant returns the items under an `items` array; some versions
/// return a bare array instead, so both shapes are accepted.
struct MusicLibraryResponse: Decodable {
    let playlists: [MusicSearchItem]

    private enum CodingKeys: String, CodingKey {
        case items
    }

    init(from decoder: Decoder) throws {
        let rawItems: [MusicRawMediaItem] = if let container = try? decoder.container(keyedBy: CodingKeys.self),
                                               let items = try? container.decodeIfPresent([MusicRawMediaItem].self, forKey: .items) {
            items
        } else {
            try decoder.singleValueContainer().decode([MusicRawMediaItem].self)
        }
        playlists = rawItems.compactMap { $0.searchItem(mediaType: .playlist) }
    }
}

/// The two places a track's context menu can jump to.
enum MusicTrackLinkKind {
    case artist
    case album
}

/// A track's first artist and its album as browse items `MusicArtistView` can open.
/// A track row only carries names, so these come from Music Assistant's
/// `music/item_by_uri`, which returns the full track with its artist and album uris.
struct MusicTrackLinks: Equatable {
    let artist: MusicSearchItem?
    let album: MusicSearchItem?

    func item(for kind: MusicTrackLinkKind) -> MusicSearchItem? {
        switch kind {
        case .artist:
            artist
        case .album:
            album
        }
    }

    /// Parses the `result` of `music/item_by_uri`. Nil when the reply holds neither
    /// an artist nor an album with a uri.
    static func parse(_ data: Data) -> MusicTrackLinks? {
        guard let track = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let artist = (track["artists"] as? [[String: Any]])?.first
            .flatMap { MusicSearchItem(socketObject: $0, mediaType: .artist) }
        let album = (track["album"] as? [String: Any])
            .flatMap { MusicSearchItem(socketObject: $0, mediaType: .album) }
        guard artist != nil || album != nil else {
            return nil
        }
        return MusicTrackLinks(artist: artist, album: album)
    }
}

extension MusicSearchItem {
    /// Builds an item from a full media object as Music Assistant's socket sends it,
    /// where covers sit under `metadata.images`. Nil without a uri or name.
    init?(socketObject object: [String: Any], mediaType: MusicMediaType) {
        guard let uri = object["uri"] as? String, let name = object["name"] as? String else {
            return nil
        }
        // An image the server can't hand out (a local file path) would only render as
        // a broken cover, so only a remotely accessible one is kept.
        let images = (object["metadata"] as? [String: Any])?["images"] as? [[String: Any]]
        let image = images?.first { $0["remotely_accessible"] as? Bool != false }
        let artist = (object["artists"] as? [[String: Any]])?.first?["name"] as? String
        self.init(uri: uri, name: name, mediaType: mediaType, imageURL: image?["path"] as? String, artist: artist)
    }

    /// Parses the `result` of `music/playlists/library_items`. Nil when it isn't a
    /// list, so a malformed reply can't pass for "no favourites".
    static func parseSocketPlaylists(_ data: Data) -> [MusicSearchItem]? {
        guard let objects = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        return objects.compactMap { MusicSearchItem(socketObject: $0, mediaType: .playlist) }
    }
}
