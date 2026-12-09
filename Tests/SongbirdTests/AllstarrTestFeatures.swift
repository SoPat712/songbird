import SongbirdModels

/// v2 features whose calls don't go through the generated client: each has a reader of its own that sends the
/// request itself, and a suite of its own (AllstarrTrackFactsTests, AllstarrMixesTests, AllstarrDiscoveryTests,
/// AllstarrLyricsSearchV2Tests). Suites that answer through the generated client's test transport leave these off, so
/// those reads aren't made: they would go past that transport.
let allstarrOwnReaderFeatures: Set<AllstarrCapabilities.Feature> = [
    .tracksFacts, .mixes, .mixRows, .releases, .artistFollow, .appearances, .albumAppearances, .similarAlbums,
    .historyRows, .lyricsSearch,
]
