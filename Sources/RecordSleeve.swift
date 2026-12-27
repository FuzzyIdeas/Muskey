import Foundation

/// A tradition of record sleeves, for the painted covers of presets (`PresetPainter`): what the sleeves of a kind of music in
/// some years looked like. Each one brings its own medium, subjects, layout and colours, so two covers side by side have
/// little in common. They describe a kind of sleeve and name no designer, label or artist.
struct RecordSleeve: Sendable {
    /// What a sleeve is made with. Two presets with the same medium look related, so it is spread over them.
    enum Medium: String, Sendable, CaseIterable {
        case photo, painting, print, collage, graphic, craft

        /// What keeps a picture of this kind from looking generated.
        var rule: String {
            switch self {
            case .photo:
                "It is a real photograph on film, taken once with the light that was there: grain, a slightly wrong focus or exposure, and nothing too perfect or symmetrical. No render, no retouching, no cinematic haze. People are seen from behind, from far away, cropped or in shadow."
            case .painting:
                "It is painted by hand with real paint: visible brush marks, uneven edges, a few clumsy places. No photo, no render, no smooth digital shading."
            case .print:
                "It is printed by hand with a few inks: flat areas, uneven ink, edges that don't quite meet. No photo, no render, no smooth digital shading."
            case .collage:
                "It is cut and glued from real paper and old printed pictures: rough cuts, printed dots, wrong scales next to each other. No render, no clean digital layers."
            case .graphic:
                "It is drawn with ruler, compass and flat ink by a graphic designer, and printed on card. Shapes only: no shading, no texture effects, no scene in depth, no render."
            case .craft:
                "It is a real thing made by hand and then photographed straight on in plain light: the material shows its stitches, dents and fingerprints. No render."
            }
        }
    }

    /// The colours that a cover is remembered by.
    enum Family: String, Sendable, CaseIterable {
        case blackAndWhite, white, cream, brown, red, orange, yellow, green, turquoise, blue, night, pink, neon, rainbow
    }

    struct Palette: Sendable {
        let family: Family
        let text: String

        init(_ family: Family, _ text: String) { (self.family, self.text) = (family, text) }
    }

    let id: String
    let era: String
    let medium: Medium
    let look: String
    let shows: String
    let layout: String
    let palettes: [Palette]
    /// The music that it goes with, from 0 to 1.
    let energy: Double
    let happiness: Double
    /// The sounds that it belongs to, and the words of a preset's name.
    var sounds: [SongTrait] = []
    var words: Set<String> = []

    static let all: [RecordSleeve] = [
        // MARK: The fifties and sixties

        RecordSleeve(id: "modern jazz", era: "a modern jazz album from around 1960", medium: .photo,
                     look: "One hard black-and-white photograph printed in a single strong ink, next to large empty blocks of flat colour. The photograph is cropped brutally, so that only a part of the thing is left.",
                     shows: "a detail of a person or a street: hands, shoes on a stair, a hat, a parked car, a cigarette, a coat over a chair",
                     layout: "The photograph fills one side or one corner, and flat colour fills the rest.",
                     palettes: [Palette(.blue, "cobalt blue, black and paper white"), Palette(.red, "vermilion, black and paper white"), Palette(.yellow, "mustard yellow, black and paper white")],
                     energy: 0.5, happiness: 0.5, sounds: [.brass, .piano], words: ["jazz", "bop", "swing", "late", "night", "cool"]),
        RecordSleeve(id: "bossa nova", era: "a Brazilian bossa nova album from the early 1960s", medium: .graphic,
                     look: "Extreme economy: a silhouette without any grey, and one or two simple shapes on a huge white area.",
                     shows: "one figure, chair, bird, wave or window as a black silhouette, with a single red shape that changes its meaning",
                     layout: "Most of the square is empty white. Everything happens in one place, away from the centre.",
                     palettes: [Palette(.white, "white, black and one pure red"), Palette(.white, "white, black and one warm orange")],
                     energy: 0.3, happiness: 0.6, sounds: [.acousticGuitar], words: ["bossa", "latin", "summer", "beach", "easy", "morning", "danceable"]),
        RecordSleeve(id: "exotica", era: "an exotica and easy listening album from the late 1950s", medium: .photo,
                     look: "An oversaturated colour studio photograph with a painted backdrop, plastic plants and coloured lamps. It is proud of being fake.",
                     shows: "a tiny staged paradise, an absurd still life or a cocktail party for objects",
                     layout: "A crowded little stage seen straight from the front.",
                     palettes: [Palette(.turquoise, "turquoise, hot coral and lemon yellow"), Palette(.green, "emerald green, tangerine and magenta")],
                     energy: 0.4, happiness: 0.8, words: ["exotic", "lounge", "holiday", "island", "cocktail", "easy", "summer"]),
        RecordSleeve(id: "folk", era: "a folk singer's album from around 1963", medium: .photo,
                     look: "A plain colour snapshot outdoors on a cold day, a little faded and printed too warm. Nobody poses.",
                     shows: "an ordinary moment: two people walking away, a porch, a dog on a road, laundry in the wind, a bus stop",
                     layout: "A normal snapshot at eye level, with the subject not quite in the middle.",
                     palettes: [Palette(.brown, "faded browns, dull green and grey sky"), Palette(.cream, "washed-out cream, pale blue and rust")],
                     energy: 0.25, happiness: 0.45, sounds: [.acousticGuitar], words: ["folk", "acoustic", "campfire", "autumn", "walk", "road", "home", "contemplative"]),
        RecordSleeve(id: "psychedelic", era: "a psychedelic rock album from 1967", medium: .print,
                     look: "Swelling, liquid line art that fills everything, where hair, smoke, flowers and faces flow into each other. The colours next to each other vibrate.",
                     shows: "one thing that melts into ten others",
                     layout: "Dense from edge to edge and nearly symmetrical, without any empty place.",
                     palettes: [Palette(.rainbow, "hot orange against electric blue, with acid green"), Palette(.pink, "magenta against orange, with turquoise")],
                     energy: 0.7, happiness: 0.7, sounds: [.electricGuitar], words: ["psychedelic", "trip", "sixties", "60s", "dream", "acid"]),
        RecordSleeve(id: "classical", era: "a classical music album from the 1960s", medium: .painting,
                     look: "A detail of a large romantic oil painting from the 19th century, with cracked varnish and visible canvas.",
                     shows: "weather, ruins, a lone tree, a ship in trouble or a distant figure in front of something enormous",
                     layout: "A wide view with a huge sky.",
                     palettes: [Palette(.brown, "umber, old gold and storm grey"), Palette(.blue, "Prussian blue, ivory and a little gold")],
                     energy: 0.3, happiness: 0.25, sounds: [.strings, .piano], words: ["classical", "piano", "strings", "orchestra", "contemplative", "romantic"]),

        RecordSleeve(id: "storybook", era: "a children's record of bedtime songs from 1962", medium: .painting,
                     look: "A picture book page in thick gouache and crayon, simple and warm, with odd proportions.",
                     shows: "animals, houses or the moon with habits like people, in the middle of their evening",
                     layout: "A few big friendly shapes on one flat ground.",
                     palettes: [Palette(.orange, "apricot, dove grey and dark green"), Palette(.blue, "powder blue, brick red and cream"), Palette(.green, "olive, pink and butter yellow")],
                     energy: 0.15, happiness: 0.7, words: ["sleep", "lullaby", "kids", "bedtime", "dream", "calm", "cosy", "cozy"]),
        RecordSleeve(id: "chanson", era: "a French chanson album from 1961", medium: .photo,
                     look: "A tender black-and-white photograph taken in a café or a small flat with the light of the window, printed soft and tinted with one thin ink.",
                     shows: "a glass, a hand with a letter, a wet street behind a curtain, a coat on a hook",
                     layout: "Near and quiet, with a large dark or light area beside it.",
                     palettes: [Palette(.pink, "black and white tinted old rose"), Palette(.brown, "black and white tinted coffee brown"), Palette(.blackAndWhite, "soft black and white")],
                     energy: 0.2, happiness: 0.35, sounds: [.vocals, .strings], words: ["love", "romantic", "slow", "evening", "rainy", "contemplative", "sad", "paris"]),

        // MARK: The seventies

        RecordSleeve(id: "surreal photograph", era: "an art rock album from the mid 1970s", medium: .photo,
                     look: "A staged photograph in which something impossible was really built and put in an empty landscape. It is shot in hard daylight without any drama, as if it were normal.",
                     shows: "ordinary objects in the wrong number, size or place, in a desert, on a beach, in a field or in a car park",
                     layout: "A flat horizon, a lot of sky and one absurd thing.",
                     palettes: [Palette(.blue, "clear sky blue, sand and one red object"), Palette(.green, "grass green, pale sky and white")],
                     energy: 0.5, happiness: 0.5, sounds: [.electricGuitar], words: ["rock", "guitar", "progressive", "strange", "dream", "instrumental"]),
        RecordSleeve(id: "fantasy landscape", era: "a progressive rock album from 1973", medium: .painting,
                     look: "A painted world that doesn't exist, airbrush and gouache on board, with strange rocks, roots and arches in the distance.",
                     shows: "a place with its own nature, and one small sign of life in it",
                     layout: "A deep view from high up, with floating or leaning forms.",
                     palettes: [Palette(.green, "moss green, pale jade and rust"), Palette(.turquoise, "teal, lilac mist and coral")],
                     energy: 0.55, happiness: 0.5, sounds: [.electricGuitar, .synthesizer], words: ["progressive", "epic", "space", "journey", "instrumental", "fantasy"]),
        RecordSleeve(id: "soul painting", era: "a soul and funk album from the early 1970s", medium: .painting,
                     look: "A bold, warm painting in acrylic, with elongated bodies, big shapes and a whole neighbourhood in motion.",
                     shows: "a crowd, a dance floor, a street party or a kitchen full of people, all bodies and no portraits",
                     layout: "Bodies and limbs fill the square and are cut by its edges.",
                     palettes: [Palette(.orange, "burnt orange, chocolate brown, gold and cream"), Palette(.red, "deep red, ochre, black and cream")],
                     energy: 0.65, happiness: 0.75, sounds: [.brass, .danceability], words: ["soul", "funk", "groove", "dance", "danceable", "party"]),
        RecordSleeve(id: "disco", era: "a disco album from 1978", medium: .photo,
                     look: "A glossy studio photograph with a star filter, wet reflections and glitter, shot against pure darkness. It is shameless.",
                     shows: "one glamorous thing that is far too shiny: a roller skate, a satin sleeve, a peach, a lipstick, a leg stepping out of a car",
                     layout: "Close and low, with the thing much larger than life.",
                     palettes: [Palette(.pink, "hot pink, gold and black"), Palette(.night, "electric violet, silver and black")],
                     energy: 0.75, happiness: 0.85, sounds: [.danceability, .strings], words: ["disco", "dance", "danceable", "party", "upbeat", "seventies", "70s", "glitter"]),
        RecordSleeve(id: "machine music", era: "a German electronic album from the mid 1970s", medium: .graphic,
                     look: "Strict geometry like a road sign or a technical manual. It is cold, exact and a little funny.",
                     shows: "one machine, road, antenna, pylon or signal, reduced to a sign",
                     layout: "Centred or on a strict grid, with thick lines and even spaces.",
                     palettes: [Palette(.red, "signal red, black and white"), Palette(.green, "sign green, white and black"), Palette(.blue, "motorway blue and white")],
                     energy: 0.55, happiness: 0.5, sounds: [.synthesizer], words: ["electronic", "electro", "synth", "robot", "drive", "driving", "machine", "focus", "work"]),
        RecordSleeve(id: "ambient map", era: "an ambient album from the late 1970s", medium: .print,
                     look: "Something between a map, an aerial photograph and a stain, printed very pale. It could be land, skin or cloud.",
                     shows: "a surface seen from very far or from very near, without any object",
                     layout: "Even from edge to edge, with no centre.",
                     palettes: [Palette(.cream, "bone white, pale sage and faint pink"), Palette(.white, "chalk white, pale grey and the lightest blue"), Palette(.yellow, "pale straw, sand and a faint olive")],
                     energy: 0.05, happiness: 0.5, words: ["ambient", "sleep", "calm", "calming", "quiet", "meditation", "focus", "study", "relax"]),
        RecordSleeve(id: "punk", era: "a punk single from 1977", medium: .collage,
                     look: "Torn paper, tape and a photocopy of a photocopy on a fluorescent ground, finished in ten minutes with a lot of anger.",
                     shows: "something respectable that was defaced: a dinner table, a wedding, a poodle, a politician's suit without a head",
                     layout: "Crooked, too large and pushed against the edges.",
                     palettes: [Palette(.neon, "fluorescent yellow, black and shocking pink"), Palette(.neon, "fluorescent green, black and white")],
                     energy: 0.95, happiness: 0.45, sounds: [.electricGuitar], words: ["punk", "angry", "loud", "rage", "garage", "riot"]),
        RecordSleeve(id: "afrobeat", era: "a West African highlife and afrobeat album from the mid 1970s", medium: .painting,
                     look: "A hand-painted crowd scene in sign painter's enamel, with flat bright colours, black outlines and a joke in every corner.",
                     shows: "a market, a minibus, a barber shop or a yard full of people and animals who are all busy",
                     layout: "Many small scenes at once, stacked over each other without perspective.",
                     palettes: [Palette(.rainbow, "bright yellow, red, green and sky blue"), Palette(.orange, "orange, cobalt and white")],
                     energy: 0.75, happiness: 0.85, sounds: [.brass, .drums], words: ["afrobeat", "highlife", "african", "groove", "party", "happy", "summer"]),
        RecordSleeve(id: "country", era: "an outlaw country album from 1975", medium: .photo,
                     look: "A sepia photograph as if it were taken a hundred years earlier with a wooden camera, with burnt corners and scratches in the plate.",
                     shows: "a horse, a card table, boots by a door, a fence, a truck or a man seen from behind",
                     layout: "Straight and formal, with the subject standing still in the middle.",
                     palettes: [Palette(.brown, "sepia, tobacco brown and yellowed paper")],
                     energy: 0.4, happiness: 0.4, sounds: [.acousticGuitar], words: ["country", "blues", "western", "whiskey", "road", "highway"]),
        RecordSleeve(id: "dub", era: "a Jamaican dub album from around 1980", medium: .painting,
                     look: "A comic drawn with felt pens and poster paint, cheerful, cheap and full of details.",
                     shows: "a fight, a race or a party between monsters, machines and neighbours, all in good spirits",
                     layout: "One big action across the whole square, seen from a low place.",
                     palettes: [Palette(.green, "palm green, red, yellow and black"), Palette(.yellow, "sun yellow, purple and green")],
                     energy: 0.55, happiness: 0.85, sounds: [.drums, .danceability], words: ["dub", "reggae", "dancehall", "bass", "sunny", "slow", "danceable"]),

        RecordSleeve(id: "library music", era: "a library music album for film and television from 1972", medium: .graphic,
                     look: "A cheap two-colour design that a company used for a hundred albums, with one symbol cut out of flat colour.",
                     shows: "a sign for a mood or a job: a wave, an eye, a leaf, a cogwheel or a sunbeam",
                     layout: "One large symbol, cut by the edge, on flat colour.",
                     palettes: [Palette(.green, "bottle green and cream"), Palette(.brown, "chocolate brown and pale orange"), Palette(.turquoise, "petrol blue-green and cream")],
                     energy: 0.35, happiness: 0.5, words: ["focus", "work", "background", "study", "instrumental", "film", "calm"]),

        // MARK: The eighties

        RecordSleeve(id: "post-punk", era: "a post-punk album from 1980", medium: .graphic,
                     look: "One scientific or classical image, small and without any explanation, on a large plain ground. It is severe.",
                     shows: "a diagram, a measurement, a stone, a folded cloth or a plaster cast",
                     layout: "A small thing in the exact centre, with more than two thirds left empty.",
                     palettes: [Palette(.blackAndWhite, "black and white only"), Palette(.white, "off-white and grey only"), Palette(.night, "near-black with one silver ink")],
                     energy: 0.55, happiness: 0.2, sounds: [.electricGuitar], words: ["dark", "gloomy", "post-punk", "winter", "focus", "contemplative", "sad"]),
        RecordSleeve(id: "new wave", era: "a new wave pop album from 1984", medium: .graphic,
                     look: "Zigzags, dots, grids, triangles and squiggles scattered over flat colour, like the furniture and swimwear of that year.",
                     shows: "a face, a telephone, a palm or a sandwich built from a few of these shapes",
                     layout: "Tilted and playful, with nothing in line.",
                     palettes: [Palette(.pink, "bubblegum pink, mint, black and yellow"), Palette(.turquoise, "aqua, peach, black and violet")],
                     energy: 0.75, happiness: 0.85, sounds: [.synthesizer], words: ["pop", "eighties", "80s", "upbeat", "electronic", "synth", "wave", "happy", "fun"]),
        RecordSleeve(id: "city pop", era: "a Japanese city pop album from 1982", medium: .painting,
                     look: "A crisp, flat poster-colour illustration of leisure, with hard noon shadows and perfectly clean surfaces.",
                     shows: "a pool, a parked convertible, a balcony, a hotel or a drink by the sea, with nobody there",
                     layout: "Straight lines and large calm areas, with the horizon in the upper third.",
                     palettes: [Palette(.blue, "swimming pool blue, white and coral"), Palette(.pink, "sunset pink, peach and navy")],
                     energy: 0.55, happiness: 0.85, sounds: [.synthesizer, .danceability], words: ["city", "pop", "summer", "drive", "driving", "sunset", "beach", "evening"]),
        RecordSleeve(id: "northern jazz", era: "a quiet European jazz album from the 1980s", medium: .photo,
                     look: "A bare landscape photograph from the north, with weather in it and almost no contrast.",
                     shows: "sea and sky, a snowed-in road, a wire fence, fog over a lake or a window with rain",
                     layout: "One horizontal line and nothing else that asks for attention.",
                     palettes: [Palette(.white, "snow white and pale grey-blue"), Palette(.blackAndWhite, "soft black and white"), Palette(.green, "grey-green, slate and fog")],
                     energy: 0.12, happiness: 0.3, sounds: [.piano, .brass], words: ["quiet", "winter", "rain", "rainy", "calm", "sleep", "piano", "contemplative", "snow"]),
        RecordSleeve(id: "heavy metal", era: "a heavy metal album from 1984", medium: .painting,
                     look: "A detailed fantasy painting in oils, lit by lightning and fire, taken completely seriously.",
                     shows: "a beast, a storm, a cathedral, a machine of war or a knight without a face",
                     layout: "Something huge rises over the viewer.",
                     palettes: [Palette(.red, "blood red, black and molten orange"), Palette(.blue, "ice blue, steel and black")],
                     energy: 0.95, happiness: 0.3, sounds: [.electricGuitar], words: ["metal", "heavy", "gym", "workout", "epic", "loud"]),

        RecordSleeve(id: "new age", era: "a new age cassette from 1986", medium: .painting,
                     look: "Soft airbrush with perfect fades, sincere and slightly silly, like a poster in a massage room.",
                     shows: "a shell, a dolphin, a pyramid, a feather or a drop that floats where it can't be",
                     layout: "One floating thing in the middle of a wide gradient.",
                     palettes: [Palette(.turquoise, "aqua, peach and pearl white"), Palette(.pink, "rose, cream and pale gold")],
                     energy: 0.08, happiness: 0.65, sounds: [.synthesizer], words: ["relax", "meditation", "sleep", "yoga", "spa", "calm", "calming", "healing"]),
        RecordSleeve(id: "environmental music", era: "a Japanese environmental music album from 1983", medium: .graphic,
                     look: "A thin, exact line drawing with one flat colour, like a page from the manual of a building.",
                     shows: "a chair, a stair, a pond, a water tap, a stone or a window, drawn from an unusual side",
                     layout: "A small drawing with a lot of paper around it.",
                     palettes: [Palette(.cream, "warm paper, thin grey line and one pale green"), Palette(.yellow, "pale yellow, thin black line and white"), Palette(.white, "white, thin blue line and light grey")],
                     energy: 0.08, happiness: 0.55, sounds: [.synthesizer, .piano], words: ["ambient", "calm", "sleep", "quiet", "focus", "study", "morning", "work"]),

        // MARK: The nineties

        RecordSleeve(id: "hip hop photograph", era: "a New York hip hop album from 1993", medium: .photo,
                     look: "A gritty street photograph with a very wide lens, pushed film and deep shadows, taken from the pavement.",
                     shows: "a corner, a staircase, a basketball hoop, a corner shop, sneakers or an elevated train",
                     layout: "Looking up from the ground, with the lines of the street bent at the edges.",
                     palettes: [Palette(.brown, "dirty amber, brick and black"), Palette(.blackAndWhite, "grainy black and white"), Palette(.green, "sick green street light and black")],
                     energy: 0.7, happiness: 0.45, sounds: [.rap, .drums], words: ["hip", "hop", "rap", "beats", "street", "boom", "bap"]),
        RecordSleeve(id: "shoegaze", era: "a shoegaze album from 1991", medium: .photo,
                     look: "A colour photograph so blurred and overexposed that it is hardly more than colour, with the grain as big as sand.",
                     shows: "petals, a mouth, a cat, strings or light through hair, too near to be sure",
                     layout: "One soft form that fills everything.",
                     palettes: [Palette(.pink, "burning pink and red"), Palette(.orange, "melted orange and cream"), Palette(.turquoise, "bleached turquoise and white")],
                     energy: 0.55, happiness: 0.5, sounds: [.electricGuitar], words: ["dream", "dreamy", "shoegaze", "haze", "love", "guitar", "sleep"]),
        RecordSleeve(id: "grunge", era: "an alternative rock album from 1992", medium: .photo,
                     look: "A cheap flash photograph of something that is slightly wrong, with a green cast and red eyes.",
                     shows: "a pet, a toy, a birthday cake, a carpet, a motel pool or a doll in the wrong situation",
                     layout: "A careless snapshot from above, too close, with a hard flash shadow.",
                     palettes: [Palette(.green, "swampy green, skin and brown"), Palette(.yellow, "nicotine yellow, brown and dull blue")],
                     energy: 0.8, happiness: 0.35, sounds: [.electricGuitar], words: ["grunge", "rock", "alternative", "nineties", "90s", "guitar", "indie"]),
        RecordSleeve(id: "trip hop", era: "a trip hop album from 1994", medium: .photo,
                     look: "A frame of a security camera or an old video tape, photographed from the screen, with lines and smeared colour.",
                     shows: "an empty corridor, a petrol station, a lift, a car seen through rain or a moth on a lamp",
                     layout: "A flat view from a high corner.",
                     palettes: [Palette(.blue, "video blue and grey"), Palette(.night, "black, sodium orange and nothing else")],
                     energy: 0.35, happiness: 0.25, sounds: [.synthesizer, .drums], words: ["trip", "hop", "night", "late", "slow", "midnight", "rain", "rainy"]),
        RecordSleeve(id: "rave", era: "a techno and rave twelve-inch from 1995", medium: .graphic,
                     look: "Vector graphics like the logo of a company that makes nothing: chrome curves, targets, arrows and warning colours, overprinted and precise.",
                     shows: "a creature, a pill, a flower or an engine as an industrial sign",
                     layout: "One dense emblem that nearly touches the edges, on flat colour.",
                     palettes: [Palette(.neon, "acid yellow, black and silver"), Palette(.neon, "fluorescent orange, white and cyan"), Palette(.green, "toxic green, black and white")],
                     energy: 0.92, happiness: 0.65, sounds: [.synthesizer, .danceability], words: ["techno", "rave", "house", "electronic", "dance", "upbeat", "gym", "workout", "running", "energy"]),

        // MARK: Since 2000

        RecordSleeve(id: "stitched", era: "an indie folk album from 2005", medium: .craft,
                     look: "Embroidery, felt and patchwork on an old piece of cloth, a little childish and made with a lot of patience.",
                     shows: "animals, a house, a boat or a small disaster, all in thread",
                     layout: "Small figures scattered over plain cloth, as on a sampler.",
                     palettes: [Palette(.cream, "unbleached linen with red and navy thread"), Palette(.red, "red felt with white and pink thread"), Palette(.blue, "worn denim with yellow and white thread")],
                     energy: 0.3, happiness: 0.7, sounds: [.acousticGuitar], words: ["indie", "folk", "cosy", "cozy", "home", "morning", "coffee", "calm", "kids"]),
        RecordSleeve(id: "paper stage", era: "an indie pop album from 2008", medium: .craft,
                     look: "A little stage built from painted cardboard, matchboxes, cotton wool and sand, lit by a desk lamp.",
                     shows: "a whole event in miniature: a flood, a concert, an expedition or a wedding",
                     layout: "Seen from the front at the height of a tiny visitor.",
                     palettes: [Palette(.turquoise, "mint, cardboard brown and red"), Palette(.yellow, "egg yellow, white and sky blue"), Palette(.night, "midnight blue card with small yellow lights")],
                     energy: 0.55, happiness: 0.8, words: ["indie", "pop", "happy", "fun", "kids", "party", "story"]),
        RecordSleeve(id: "minimal electronic", era: "a minimal electronic album from 2001", medium: .graphic,
                     look: "One rule repeated until it becomes a picture: lines, dots or bars that shift a little from row to row.",
                     shows: "a pattern that suggests a thing without showing it, such as rain, breath, traffic or a field",
                     layout: "Even over the whole square, with one place where the pattern breaks.",
                     palettes: [Palette(.white, "white with one thin black line"), Palette(.orange, "flat orange and white"), Palette(.blue, "one saturated blue and pale grey")],
                     energy: 0.4, happiness: 0.5, sounds: [.synthesizer, .pace], words: ["minimal", "electronic", "focus", "work", "study", "coding", "code", "deep"]),
        RecordSleeve(id: "pop object", era: "a pop album from 2017", medium: .photo,
                     look: "One real object on seamless coloured paper with a hard flash, very clean and very silly.",
                     shows: "food, a balloon, a shoe, a plant or a toy that does something it can't do",
                     layout: "One object in the middle with a sharp shadow and flat colour all around.",
                     palettes: [Palette(.pink, "candy pink with one tomato red object"), Palette(.yellow, "lemon yellow with one blue object"), Palette(.blue, "baby blue with one orange object")],
                     energy: 0.7, happiness: 0.9, sounds: [.danceability, .vocals], words: ["pop", "happy", "fun", "upbeat", "party", "summer", "electronic", "cheerful"]),
        RecordSleeve(id: "bedroom", era: "a bedroom pop album from 2019", medium: .collage,
                     look: "A bad phone photo printed at home, drawn over with marker pens and correction fluid, with stickers and a thumbprint.",
                     shows: "a messy bed, a cat, a window or a cup, with new parts drawn onto it by hand",
                     layout: "The photo sits crooked on coloured paper, with drawings that spill over its edges.",
                     palettes: [Palette(.cream, "warm white, pencil grey and one crayon green"), Palette(.pink, "dusty pink, brown and white")],
                     energy: 0.3, happiness: 0.55, sounds: [.vocals], words: ["bedroom", "lofi", "lo-fi", "study", "chill", "sleep", "lazy", "sunday", "calm", "rainy"]),
        RecordSleeve(id: "modern print", era: "a modern jazz and soul album from 2016", medium: .print,
                     look: "A loose screen print of big hand-cut shapes, like a poster made for one evening in a small theatre.",
                     shows: "bodies, plants, fruit or birds as simple overlapping shapes, where two inks make a third",
                     layout: "Large shapes that lean on each other and are cut by the edges.",
                     palettes: [Palette(.orange, "coral, ultramarine and cream"), Palette(.green, "leaf green, pink and cream"), Palette(.yellow, "ochre, black and lilac")],
                     energy: 0.45, happiness: 0.7, sounds: [.brass, .danceability, .piano], words: ["soul", "jazz", "groove", "slow", "danceable", "dinner", "cooking", "sunday"]),
        RecordSleeve(id: "modern classical", era: "a modern classical album from 2013", medium: .craft,
                     look: "White or raw materials, folded, burnt, pinned or soaked, and photographed in flat daylight: paper, thread, wax, plaster, dried plants.",
                     shows: "one small thing that was done to a material and can't be undone",
                     layout: "Seen straight from above, with much empty material around it.",
                     palettes: [Palette(.white, "white on white with grey shadows"), Palette(.brown, "raw cardboard, wax yellow and black thread"), Palette(.green, "dried green on pale grey")],
                     energy: 0.15, happiness: 0.35, sounds: [.piano, .strings], words: ["piano", "classical", "contemplative", "calm", "sleep", "quiet", "focus", "sad"]),
    ]
}
