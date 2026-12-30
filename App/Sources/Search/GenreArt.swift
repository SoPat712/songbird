import Foundation
import SongbirdModels

/// The instruments and music machines on the genre tiles, by the names of their pictures in the asset catalog.
enum GenreInstrument: String, CaseIterable, Sendable {
    case accordion, balalaika, banjo, boombox, concertina, drum, gramophone, harmonica, harp, harpsichord, horn, lute
    case maracas, pedals, piano, pipa, sampler, saxophone, shamisen, sitar, synthesizer, tabla, tambourine, trumpet
    case turntable, ukulele, violin
    case acousticGuitar = "acoustic-guitar"
    case bassGuitar = "bass-guitar"
    case doubleBass = "double-bass"
    case drumMachine = "drum-machine"
    case electricGuitar = "electric-guitar"
    case stageMicrophone = "stage-microphone"
    case starBass = "star-bass"
    case steelGuitar = "steel-guitar"
    case studioMicrophone = "studio-microphone"
    case tapeRecorder = "tape-recorder"
    case thumbPianos = "thumb-pianos"
}

/// The colors of the Browse tiles. White text on `start` reaches a contrast of 5.3.
enum BrowseTileColor: Int, CaseIterable, Sendable {
    case red, blue, orange, teal, pink, violet, green, slate, crimson, emerald, plum, gold, purple, indigo

    /// Where the title stands.
    var start: UInt32 {
        switch self {
        case .red: 0xC23A1E
        case .blue: 0x2F64DA
        case .orange: 0xAC5111
        case .teal: 0x0D7487
        case .pink: 0xC92269
        case .violet: 0x824AD8
        case .green: 0x497724
        case .slate: 0x4067BF
        case .crimson: 0xCC2933
        case .emerald: 0x0C785E
        case .plum: 0xB43C81
        case .gold: 0x8E6320
        case .purple: 0x9941C8
        case .indigo: 0x5A45E8
        }
    }

    /// The lighter corner behind the picture.
    var end: UInt32 {
        switch self {
        case .red: 0xE64726
        case .blue: 0x4E7DE6
        case .orange: 0xDA620E
        case .teal: 0x0B9BB4
        case .pink: 0xE4327E
        case .violet: 0x9969E5
        case .green: 0x5C9E28
        case .slate: 0x5A7ED0
        case .crimson: 0xE0404A
        case .emerald: 0x0BA57F
        case .plum: 0xCD4E97
        case .gold: 0xB87D21
        case .purple: 0xAD5DD8
        case .indigo: 0x7B69F0
        }
    }
}

/// What a genre's tile looks like. Without an instrument it shows a cover from the library.
struct GenreTileLook: Hashable, Sendable {
    let instrument: GenreInstrument?
    let color: BrowseTileColor
}

/// One of the library's genres with the look it has on every page.
struct LibraryGenre: Hashable, Sendable {
    /// As the server spells it, which is what its songs are asked for by.
    let name: String
    let title: String
    let look: GenreTileLook

    /// The name to show, with capitals.
    static func title(of name: String) -> String {
        MediaTitleFormatting.capitalizedGenre(MediaTitleFormatting.genre(name))
    }
}

/// Finds an instrument for a genre by the words in its name. Servers send whatever the files are tagged with, so there
/// is no fixed list of genres to draw pictures for: "Melodic Death Metal" and "Metalcore" are both metal.
enum GenreArt {
    /// How many tiles have to lie between two with the same picture or color, where there is a choice. As many as
    /// Search shows at a time.
    static let spread = 8

    /// A look for each genre, in the order they stand on the page, with neighbors that differ.
    static func looks(for titles: [String]) -> [GenreTileLook] {
        var lastInstruments: [GenreInstrument: Int] = [:]
        var lastColors: [BrowseTileColor: Int] = [:]
        return titles.enumerated().map { index, title in
            let instrument = leastRecent(instruments(for: title), last: lastInstruments, index: index)
            if let instrument { lastInstruments[instrument] = index }
            let color =
                leastRecent(colors(for: title, instrument: instrument), last: lastColors, index: index) ?? .indigo
            lastColors[color] = index
            return GenreTileLook(instrument: instrument, color: color)
        }
    }

    /// The library's genres from A to Z, each once and with its look, as the Genres page lists them. Search takes its
    /// tiles from here too, so a genre has one picture and one color wherever it stands.
    static func tiles(for names: [String]) -> [LibraryGenre] {
        // The server's libraries can spell one genre in two ways.
        var seen: Set<String> = []
        let genres = names.map { (name: $0, title: LibraryGenre.title(of: $0)) }
            .filter { seen.insert($0.title.lowercased()).inserted }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return zip(genres, looks(for: genres.map(\.title))).map {
            LibraryGenre(name: $0.name, title: $0.title, look: $1)
        }
    }

    /// How many `tiles` there are for these names, without making them.
    static func count(of names: [String]) -> Int {
        Set(names.map { LibraryGenre.title(of: $0).lowercased() }).count
    }

    /// Up to `count` of the library's `tiles` for Search's page: mostly the big genres people look for, a few of the
    /// library's special ones, and as many different pictures and colors as there are.
    static func picks(
        from tiles: [LibraryGenre], count: Int, using generator: inout some RandomNumberGenerator
    ) -> [LibraryGenre] {
        let all = tiles.filter { MediaTitleFormatting.knownGenre($0.name) != nil }.shuffled(using: &generator)
        let main = all.filter { isMain($0.title) }
        // A tag that lists several genres ("Rap, US Rap, Alternative") is too long for a tile. It takes one only when
        // the page would have a gap without it.
        let lists = all.filter { $0.title.contains(where: { ",;".contains($0) }) }
        let special = all.filter { !isMain($0.title) && !lists.contains($0) }
        let mostMain = max(count - special.count, count * 5 / 8)
        var picked: [LibraryGenre] = []
        func add(_ tiles: [LibraryGenre], upTo limit: Int, where fits: (LibraryGenre) -> Bool) {
            for tile in tiles where picked.count < limit && !picked.contains(tile) && fits(tile) { picked.append(tile) }
        }
        func hasNewPicture(_ tile: LibraryGenre) -> Bool {
            tile.look.instrument != nil && !picked.contains { $0.look.instrument == tile.look.instrument }
        }
        func hasNewColor(_ tile: LibraryGenre) -> Bool { !picked.contains { $0.look.color == tile.look.color } }
        add(main, upTo: mostMain) { hasNewPicture($0) && hasNewColor($0) }
        add(special, upTo: count) { hasNewPicture($0) && hasNewColor($0) }
        // A library of one kind of music has more genres than pictures for them.
        let others = main + special + lists
        add(others, upTo: count) { hasNewPicture($0) && !lists.contains($0) }
        add(others, upTo: count) { hasNewColor($0) && !lists.contains($0) }
        add(others, upTo: count) { _ in true }
        return picked
    }

    /// The instruments that suit a genre, best first; empty for one whose name says nothing about its music.
    static func instruments(for title: String) -> [GenreInstrument] {
        let words = words(in: title)
        // The last word says what the music is and the ones before it what kind ("Country Rock" is rock), except for
        // the music of a place, which is known by its own instruments.
        let ranked = families.enumerated().compactMap { index, family -> (family: Family, rank: [Int])? in
            guard let position = words.lastIndex(where: family.matches) else { return nil }
            // A word named by itself ("frenchcore", a dance style) counts before the ending of one ("core").
            return (family, [family.isPlace ? 1 : 0, position, family.words.contains(words[position]) ? 1 : 0, -index])
        }
        .sorted { $1.rank.lexicographicallyPrecedes($0.rank) }
        var seen: Set<GenreInstrument> = []
        return ranked.flatMap(\.family.instruments).filter { seen.insert($0).inserted }
    }

    /// One of the genres a record shop has a shelf for, and not a style within one.
    private static func isMain(_ title: String) -> Bool {
        mainGenres.contains(words(in: title).joined(separator: " "))
    }

    private static func leastRecent<Item: Hashable>(_ items: [Item], last: [Item: Int], index: Int) -> Item? {
        items.first { index - (last[$0] ?? -spread - 1) > spread } ?? items.min { (last[$0] ?? -1) < (last[$1] ?? -1) }
    }

    private static func colors(for title: String, instrument: GenreInstrument?) -> [BrowseTileColor] {
        let all = BrowseTileColor.allCases
        let own = instrument?.colors ?? []
        // The same place in the row of colors on every launch; Swift's own hashes differ between launches.
        let start = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % all.count
        return own + (all[start...] + all[..<start]).filter { !own.contains($0) }
    }

    /// The words of a genre's name in small letters without accents, with the genres that are written in several ways
    /// ("Hip Hop", "Hip-Hop") in one of them.
    static func words(in title: String) -> [String] {
        let folded = title.folding(
            options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en")
        )
        .lowercased()
        let spaced = String(
            String.UnicodeScalarView(
                folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "&" ? $0 : " " }))
        var text = " " + spaced.split(separator: " ").joined(separator: " ") + " "
        for (spelling, name) in spellings {
            text = text.replacingOccurrences(of: " \(spelling) ", with: " \(name) ")
        }
        return text.split { $0 == " " || $0 == "&" }.map(String.init)
    }

    private static let spellings: [(String, String)] = [
        ("r&b", "rnb"), ("r & b", "rnb"), ("r n b", "rnb"), ("rhythm and blues", "rnb"), ("rhythm & blues", "rnb"),
        ("rap r&b", "rap rnb"), ("hip hop", "hiphop"), ("trip hop", "triphop"), ("lo fi", "lofi"),
        ("drum and bass", "dnb"), ("drum & bass", "dnb"), ("drum n bass", "dnb"), ("d&b", "dnb"),
        ("drum bass", "dnb"), ("rock and roll", "rock"), ("rock & roll", "rock"), ("rock n roll", "rock"),
        ("new age", "newage"), ("new wave", "newwave"), ("big band", "bigband"), ("a cappella", "acappella"),
        ("a capella", "acappella"), ("doo wop", "doowop"), ("hi nrg", "hinrg"), ("old time", "bluegrass"),
        ("spoken word", "spoken"), ("easy listening", "easylistening"), ("middle eastern", "arabic"),
        ("video game", "game"), ("8 bit", "chiptune"), ("16 bit", "chiptune"), ("beat music", "rock"),
        ("merseybeat", "rock"),
        ("honky tonk", "honkytonk"), ("tin pan alley", "standards"), ("music hall", "standards"),
        ("sound effects", "sounds"), ("native american", "tribal"), ("boom bap", "hiphop"), ("top 40", "charts"),
        ("coupe decale", "afro"), ("uk garage", "bassline"), ("speed garage", "bassline"),
        ("future garage", "bassline"), ("tex mex", "tejano"), ("deutsche welle", "newwave"), ("two step", "garage"),
        ("2 step", "garage"), ("2 tone", "ska"),
        ("motion picture", "film"), ("bande originale", "film"), ("sea shanty", "shanty"),
    ]

    private static let mainGenres: Set<String> = [
        "rock", "pop", "hiphop", "rap", "hiphop rap", "rap hiphop", "rnb", "rnb soul", "soul", "jazz", "electronic",
        "dance", "classical", "folk", "country", "blues", "funk", "latin", "reggae", "metal", "punk", "indie",
        "alternative", "soundtrack", "ambient", "house", "techno", "singer songwriter", "bollywood", "gospel", "disco",
        "world", "christmas", "hard rock", "classic rock", "heavy metal", "alternative rock", "indie rock",
        "indie pop", "punk rock", "synthpop", "kpop", "jpop", "afrobeats", "reggaeton", "newage", "newwave", "ska",
        "trance", "celtic", "bluegrass", "acoustic", "opera", "flamenco", "tango", "salsa", "chanson", "indian",
        "african", "piano",
    ]
}

extension GenreArt {
    /// Genres that share their instruments, found by whole words or by how a word ends ("synthpop", "metalcore").
    struct Family: Sendable {
        let instruments: [GenreInstrument]
        let words: Set<String>
        var endings: [String] = []
        var beginnings: [String] = []
        /// The music of a country or a people.
        var isPlace = false

        func matches(_ word: String) -> Bool {
            words.contains(word) || endings.contains { word.count > $0.count && word.hasSuffix($0) }
                || beginnings.contains { word.hasPrefix($0) }
        }
    }

    static let families: [Family] = places + songs + played + machines

    private static func names(_ list: String) -> Set<String> { Set(list.split(separator: " ").map(String.init)) }

    private static let places: [Family] = [
        Family(
            instruments: [.sitar, .tabla, .tambourine],
            words: names(
                """
                indian hindi bollywood kollywood tollywood desi hindustani carnatic raga raag bhangra punjabi qawwali \
                ghazal filmi filmigit kirtan bhajan mantra tamil telugu malayalam marathi gujarati urdu pakistani sufi \
                nepali bangla bengali baul dhrupad khyal thumri indipop
                """), isPlace: true),
        Family(
            instruments: [.shamisen, .drum],
            words: names(
                """
                japanese enka minyo kayokyoku gagaku shamisen okinawan nagauta jiuta rokyoku taiko joruri ryukoka \
                heikyoku koto
                """), isPlace: true),
        Family(
            instruments: [.pipa, .violin],
            words: names("chinese guqin guzheng jiangnan peking beijing cantonese taiwanese pipa vietnamese"),
            isPlace: true),
        Family(instruments: [.balalaika, .accordion], words: names("russian balalaika chastushka"), isPlace: true),
        Family(
            instruments: [.ukulele, .steelGuitar],
            words: names("hawaiian ukulele polynesian tahitian maori hula hapa kiho exotica islands"), isPlace: true),
        Family(
            instruments: [.thumbPianos, .drum, .drumMachine],
            words: names(
                """
                african afro highlife juju mbalax soukous mbira amapiano kwaito gqom chimurenga kizomba semba kuduro \
                marrabenta benga gnawa tuareg makossa bikutsi zouglou fuji apala sakara mbaqanga marabi maskanda \
                isicathamiya ethio kora griot malagasy taarab bongo palmwine afrobeat afrobeats
                """), beginnings: ["afro"], isPlace: true),
        Family(
            instruments: [.accordion, .maracas, .acousticGuitar],
            words: names("norteno nortena vallenato forro sertanejo conjunto tejano baiao chamame arrocha"),
            isPlace: true),
        Family(
            instruments: [.trumpet, .acousticGuitar, .maracas],
            words: names("mariachi ranchera ranchero banda corrido corridos mexican mexicana mexicano sinaloa pasillo"),
            isPlace: true),
        Family(
            instruments: [.acousticGuitar, .tambourine, .maracas],
            words: names(
                "flamenco spanish fado portuguese bossa mpb trova bolero choro cancion copla musica nueva milonga"),
            isPlace: true),
        Family(
            instruments: [.maracas, .trumpet, .drum, .acousticGuitar],
            words: names(
                """
                latin latina latino salsa merengue bachata cumbia reggaeton samba mambo cubano cubana cuban son \
                tropical tropicalia urbano dembow pagode axe pachanga cha charanga guaracha boogaloo perreo champeta rumba \
                huayno andean andina chicha punta timba plena bomba joropo brazilian brasileira brasileiro frevo brega \
                lambada peruana peruano chilena chileno colombiana argentino guajira danzon maracatu gaita marimba fandango cueca \
                zamba tonada carimbo piseiro murga merecumbe venezolano venezolana caribena
                """), beginnings: ["samba", "cumbia"], isPlace: true),
        Family(
            instruments: [.concertina, .accordion, .violin], words: names("tango nuevo tanguera shanty shanties"),
            isPlace: true),
        Family(
            instruments: [.harp, .concertina, .violin],
            words: names("celtic irish scottish gaelic breton welsh ceili ceilidh sean manx harp jig reel"),
            isPlace: true),
        Family(
            instruments: [.lute, .tambourine],
            words: names(
                """
                arabic arab turkish persian iranian oud rai khaleeji dabke chaabi anatolian arabesk greek rebetiko \
                laiko israeli mizrahi hebrew egyptian mahraganat maqam azerbaijani armenian kurdish andalusian halk
                """), isPlace: true),
        Family(
            instruments: [.accordion, .violin, .trumpet],
            words: names("klezmer balkan sevdalinka turbofolk manele yiddish bulgarian slavic"),
            isPlace: true),
        Family(
            instruments: [.acousticGuitar, .violin, .accordion], words: names("gypsy romani manouche"), isPlace: true),
        Family(
            instruments: [.accordion, .studioMicrophone],
            words: names(
                """
                chanson chansons francaise musette french polka oberkrainer alpine zydeco cajun volksmusik \
                volkstumliche landlermusik canzone italiana
                """),
            isPlace: true),
        Family(instruments: [.drum, .thumbPianos, .maracas], words: names("tribal pow gamelan"), isPlace: true),
    ]

    private static let songs: [Family] = [
        Family(
            instruments: [.stageMicrophone, .synthesizer, .studioMicrophone, .boombox, .piano],
            words: names(
                "pop hits charts teen idol idols bubblegum schlager karaoke variete varietes europop trot kei anime"),
            endings: ["pop"]),
        Family(
            instruments: [.studioMicrophone, .bassGuitar, .stageMicrophone, .trumpet],
            words: names("rnb soul motown urban quiet slow")),
        Family(
            instruments: [.studioMicrophone, .stageMicrophone, .piano],
            words: names(
                """
                vocal vocals vocalist choir choral chorus chant chants gregorian plainsong acappella barbershop doowop \
                duet crooner beatboxing yodeling singing song songs lied lieder kunstlied
                """)),
        Family(
            instruments: [.tambourine, .piano, .studioMicrophone],
            words: names(
                """
                gospel christian worship praise spiritual spirituals hymn hymns ccm church religious devotional \
                liturgical jubilee sacred psalms psalm catholic byzantine
                """)),
        Family(
            instruments: [.acousticGuitar, .piano, .harmonica],
            words: names(
                "singer songwriter cantautor cantautori liedermacher acoustic unplugged guitar ballad ballads campfire bard"
            )),
        Family(
            instruments: [.gramophone, .studioMicrophone],
            words: names(
                """
                spoken audiobook audiobooks podcast podcasts comedy humour humor satire poetry speech story stories \
                storytelling interview radio news lecture horspiel horbuch oldies vintage retro standards traditional \
                vaudeville nostalgia parody sketch prank pranks
                """)),
        Family(
            instruments: [.ukulele, .tambourine, .drum],
            words: names("children childrens kids kinder kindermusik lullaby lullabies nursery family infantil toddler")
        ),
        Family(
            instruments: [.horn, .harp, .tambourine],
            words: names("christmas xmas holiday holidays weihnachten noel navidad carols advent hanukkah")),
    ]

    private static let played: [Family] = [
        Family(
            instruments: [.violin, .piano, .harp, .horn],
            words: names(
                """
                classical classic classique klassik klassiek clasica orchestra orchestral symphony symphonic symphonies \
                concerto concertos concerti chamber sonata sonatas string strings quartet philharmonic neoclassical \
                romantic impressionism modernism serialism ballet waltz cello violin suite serenade nocturne etude \
                overture fugue lyrical bagatelle fantasia divertimento
                """)),
        Family(
            instruments: [.harpsichord, .violin, .lute],
            words: names("baroque harpsichord rococo cantata cantatas toccata organ partita")),
        Family(
            instruments: [.lute, .harpsichord, .harp],
            words: names("medieval renaissance early lute madrigal madrigals troubadour minstrel antiqua mass motet")),
        Family(
            instruments: [.horn, .harp, .violin], words: names("opera operas operetta oratorio aria arias zarzuela")),
        Family(
            instruments: [.horn, .piano, .violin, .stageMicrophone],
            words: names(
                """
                soundtrack soundtracks score scores ost bso film filmmusik movie movies cinematic trailer tv television \
                stage screen musical musicals theatre theater broadway showtunes show cabaret disney epic cinema documentary
                """)),
        Family(
            instruments: [.piano, .doubleBass, .gramophone],
            words: names(
                """
                piano instrumental instrumentals ragtime cakewalk stride lounge easylistening cocktail minimalism minimalist \
                background elevator keyboard mood
                """)),
        Family(
            instruments: [.saxophone, .doubleBass, .trumpet, .piano],
            words: names("jazz bop fusion dixieland cool smooth sax saxophone improvisation"),
            endings: ["bop", "jazz"],
            beginnings: ["jazz"]),
        Family(
            instruments: [.trumpet, .saxophone, .doubleBass, .gramophone],
            words: names("bigband swing trumpet jive jitterbug charleston hot")),
        Family(
            instruments: [.harmonica, .acousticGuitar, .steelGuitar, .electricGuitar],
            words: names("blues delta harmonica"), endings: ["blues"]),
        Family(
            instruments: [.starBass, .bassGuitar, .trumpet], words: names("funk boogie funky groove grooves gogo"),
            endings: ["funk"]),
        Family(
            instruments: [.steelGuitar, .acousticGuitar, .banjo, .harmonica],
            words: names("country americana honkytonk western nashville outlaw cowboy bakersfield texas southern")),
        Family(
            instruments: [.banjo, .violin, .acousticGuitar],
            words: names("bluegrass appalachian newgrass hillbilly jug skiffle fiddle fiddling banjo")),
        Family(
            instruments: [.banjo, .acousticGuitar, .violin, .harmonica],
            words: names("folk folklore folklorique roots folksong folkmusik neofolk"), endings: ["folk"],
            beginnings: ["folk"]),
        Family(
            instruments: [.bassGuitar, .drum, .trumpet],
            words: names("reggae dub dancehall rocksteady ragga lovers rastafari riddim nyabinghi skinhead"),
            beginnings: ["ragga"]),
        Family(instruments: [.trumpet, .saxophone, .bassGuitar], words: names("ska"), beginnings: ["skacore"]),
        Family(
            instruments: [.maracas, .drum, .trumpet],
            words: names("soca calypso caribbean zouk kompa compas mento chutney parang steelpan carnival junkanoo")),
        Family(
            instruments: [.electricGuitar, .bassGuitar, .pedals, .starBass],
            words: names(
                "rock garage surf aor arena jam kraut krautrock beat rockabilly psychobilly boogie glam mod freakbeat"),
            endings: ["rock", "billy"], beginnings: ["rock"]),
        Family(
            instruments: [.starBass, .electricGuitar, .pedals, .bassGuitar],
            words: names(
                """
                metal thrash death doom sludge stoner djent grindcore goregrind deathgrind mathcore crossover nwobhm \
                viking black speed heavy
                """), endings: ["metal", "grind"], beginnings: ["metal"]),
        Family(
            instruments: [.electricGuitar, .starBass, .pedals, .bassGuitar],
            words: names("punk hardcore emo screamo oi riot riotgrrrl straight crust skate core"),
            endings: ["punk", "core"]),
        Family(
            instruments: [.pedals, .electricGuitar, .acousticGuitar, .drum],
            words: names(
                """
                indie alternative alt grunge shoegaze psychedelic psychadelic psychedelia psych progressive prog math \
                post goth gothic dream slowcore sadcore emocore britpop underground college neo experimental
                """)),
        Family(
            instruments: [.drum, .horn, .trumpet],
            words: names(
                "march marches military marching brass anthem anthems national patriotic parade fanfare drum drums percussion"
            )),
        Family(
            instruments: [.thumbPianos, .tabla, .sitar, .maracas],
            words: names("world ethnic international worldbeat ethno global")),
        Family(
            instruments: [.harp, .synthesizer, .piano],
            words: names(
                """
                newage meditation meditative relaxation relaxing sleep healing nature yoga zen spa mindfulness calm \
                wellness
                """)),
    ]

    private static let machines: [Family] = [
        Family(
            instruments: [.boombox, .sampler, .turntable, .stageMicrophone],
            words: names(
                """
                hiphop rap rapper grime drill crunk phonk hyphy bounce gangsta gangster snap plugg pluggnb conscious \
                cypher trap dirty rage jerk
                """), endings: ["rap", "phonk", "trap"], beginnings: ["trap"]),
        Family(
            instruments: [.turntable, .sampler, .boombox],
            words: names("triphop turntablism dj freestyle breakdance scratch mixtape downtempo chillout chill nujazz")),
        Family(
            instruments: [.sampler, .turntable, .drumMachine, .tapeRecorder],
            words: names(
                """
                beats lofi dnb jungle breaks breakbeat breakcore dubstep bass neurofunk footwork juke halftime wonky \
                bassline riddim brostep illbient mashup sampledelia
                """), endings: ["step", "beat", "bass"]),
        Family(
            instruments: [.turntable, .starBass, .drumMachine], words: names("disco italo hustle"), endings: ["disco"]),
        Family(
            instruments: [.drumMachine, .turntable, .synthesizer, .sampler],
            words: names(
                """
                house techno trance dance club rave edm eurodance eurobeat hardstyle hinrg gabber goa psy acid \
                ballroom vogue tech donk makina jumpstyle bigroom schranz tekno disko nrg \
                euro moombahton terror terrorcore speedcore frenchcore rawstyle funkot tribe
                """), endings: ["house", "techno", "trance", "dance", "tek"], beginnings: ["techno", "tecno"]),
        Family(
            instruments: [.synthesizer, .drumMachine, .sampler, .tapeRecorder],
            words: names(
                """
                electronic electronica electronique electro electronics synth synths synthesizer newwave wave retrowave \
                chiptune game games vgm idm ebm space moog hyperpop minimal digital future cyber bitpop nintendocore \
                leftfield berlin
                """), endings: ["wave", "tronica", "tronic", "synth"], beginnings: ["electro", "synth"]),
        Family(
            instruments: [.tapeRecorder, .synthesizer, .harp, .pedals],
            words: names(
                """
                ambient psybient drone noise avant avantgarde abstract eclectic concrete electroacoustic acousmatic sound sounds collage field recording \
                recordings industrial glitch soundscape atmospheric tape reductionism onkyo microsound
                """), endings: ["noise", "ambient"]),
    ]
}

extension GenreInstrument {
    /// The colors its picture stands out on, best first.
    var colors: [BrowseTileColor] {
        switch self {
        case .accordion: [.emerald, .slate]
        case .acousticGuitar: [.emerald, .plum]
        case .balalaika: [.crimson, .blue]
        case .banjo: [.green, .violet]
        case .bassGuitar: [.teal, .purple]
        case .boombox: [.orange, .indigo]
        case .concertina: [.plum, .orange]
        case .doubleBass: [.indigo, .green]
        case .drum: [.blue, .emerald]
        case .drumMachine: [.crimson, .violet]
        case .electricGuitar: [.red, .blue]
        case .gramophone: [.teal, .gold]
        case .harmonica: [.blue, .red]
        case .harp: [.emerald, .purple]
        case .harpsichord: [.green, .slate]
        case .horn: [.crimson, .teal]
        case .lute: [.slate, .emerald]
        case .maracas: [.orange, .teal]
        case .pedals: [.plum, .green]
        case .piano: [.teal, .crimson]
        case .pipa: [.red, .emerald]
        case .sampler: [.violet, .orange]
        case .saxophone: [.teal, .crimson]
        case .shamisen: [.pink, .indigo]
        case .sitar: [.pink, .orange]
        case .stageMicrophone: [.pink, .indigo]
        case .starBass: [.purple, .crimson]
        case .steelGuitar: [.gold, .red]
        case .studioMicrophone: [.violet, .orange]
        case .synthesizer: [.blue, .plum]
        case .tabla: [.emerald, .violet]
        case .tambourine: [.purple, .teal]
        case .tapeRecorder: [.indigo, .plum]
        case .thumbPianos: [.orange, .green]
        case .trumpet: [.crimson, .indigo]
        case .turntable: [.indigo, .red]
        case .ukulele: [.teal, .pink]
        case .violin: [.slate, .green]
        }
    }
}
