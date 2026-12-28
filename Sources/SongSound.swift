import CryptoKit
import Foundation

/// What Analyze measures of how a song sounds, kept in the song's tags beside its key, tempo and loudness, so every
/// device that has the file knows it and no song is ever measured twice. Only measures are kept. What they mean, such as
/// how happy or acoustic a song sounds (`SongTrait`), is worked out when they are read, so a better formula needs no new
/// listen and no new write.
struct SongSound: Equatable, Sendable {
    /// Grows when a measure changes, and Analyze then measures the songs of an older version again.
    static let version = 1

    /// The features that PupuJEPA Small hears, averaged over three parts of the song, as 8-bit numbers of `scale` each.
    /// Songs that sound alike have fingerprints that point the same way.
    var fingerprint: Data
    var scale: Float
    /// How sure the system's sound classifier is of each of `labels` over the song, one byte each (`confidence`).
    var sounds: Data
    /// Essentia's danceability, 0 to about 3: how steadily the song's beat goes on.
    var danceability: Double
    /// Notes and hits that start in a second.
    var onsets: Double
    /// The middle of the spectrum in Hz.
    var brightness: Double
    /// Integrated loudness in LUFS, and the loudness range in LU between the song's quiet and loud parts.
    var loudness: Double
    var range: Double
    /// How much of the song each stem has (`SoundHeads.Amount`), one byte each, once the separation model heard it. A Mac
    /// with that model measures it, and the amounts are estimated from the other measures for the rest.
    var stems: Data?

    static let size = 384

    // MARK: Text

    private struct Wire: Codable {
        var version: Int
        var danceability, onsets, brightness, loudness, range: Double
        var sounds: Data
        var stems: Data?
        var scale: Float
        var fingerprint: Data
    }

    /// The measures as the tag keeps them: JSON with its keys in order, about 1.1 KB.
    var text: String {
        func number(_ value: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value) }
        return "{\"version\":\(Self.version),\"danceability\":\(number(danceability, 3)),\"onsets\":\(number(onsets, 2)),"
            + "\"brightness\":\(number(brightness, 0)),\"loudness\":\(number(loudness, 2)),\"range\":\(number(range, 1)),"
            + "\"sounds\":\"\(sounds.base64EncodedString())\"," + (stems.map { "\"stems\":\"\($0.base64EncodedString())\"," } ?? "") + "\"scale\":\(number(Double(scale), 7)),"
            + "\"fingerprint\":\"\(fingerprint.base64EncodedString())\"}"
    }

    /// Nil for a text that isn't one of this version, whose song is measured again.
    init?(text: String?) {
        guard let text, let wire = try? JSONDecoder().decode(Wire.self, from: Data(text.utf8)), wire.version == Self.version,
              wire.fingerprint.count == Self.size, wire.sounds.count == Self.labels.count, wire.scale > 0, wire.scale.isFinite else { return nil }
        self.init(fingerprint: wire.fingerprint, scale: wire.scale, sounds: wire.sounds, danceability: wire.danceability, onsets: wire.onsets,
                  brightness: wire.brightness, loudness: wire.loudness, range: wire.range)
        stems = wire.stems.flatMap { $0.count == SoundHeads.Amount.allCases.count ? $0 : nil }
    }

    /// What two texts of one song have in common, also when only one of them has the stems: its fingerprint, which comes last.
    static func mark(_ text: String) -> Substring {
        text.range(of: "\"fingerprint\":", options: .backwards).map { text[$0.upperBound...] } ?? text[...]
    }

    /// A short name for the song with this text, the same on every device that has its fingerprint.
    static func id(_ text: String) -> String {
        SHA256.hash(data: Data(mark(text).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The text of the song's tags, or the one kept here when it says the same and has the stems too.
    static func fuller(_ written: String?, _ kept: String?) -> String? {
        guard let written else { return kept }
        guard let kept, !hasStems(written), hasStems(kept), mark(written) == mark(kept) else { return written }
        return kept
    }

    /// The separation model heard the instruments of the song with this text.
    static func hasStems(_ text: String) -> Bool { text.contains("\"stems\":") }

    mutating func keep(stems amounts: [Float]) { stems = Data(amounts.map { UInt8(clamping: Int(($0 * 255).rounded())) }) }

    init(fingerprint: Data, scale: Float, sounds: Data, danceability: Double, onsets: Double, brightness: Double, loudness: Double, range: Double) {
        self.fingerprint = fingerprint
        self.scale = scale
        self.sounds = sounds
        self.danceability = danceability
        self.onsets = onsets
        self.brightness = brightness
        self.loudness = loudness
        self.range = range
    }

    /// The measures of a listen. Nil when a number isn't finite.
    init?(features: [Float], confidences: [String: Double], danceability: Double, onsets: Double, brightness: Double, loudness: Double, range: Double) {
        guard features.count == Self.size, features.allSatisfy(\.isFinite), let top = features.map(abs).max(), top > 0,
              [danceability, onsets, brightness, loudness, range].allSatisfy(\.isFinite) else { return nil }
        // The tag keeps the scale with seven decimals, so the numbers are rounded with the scale that is read back.
        let scale = max(Float((Double(top) / 127 * 1e7).rounded(.up) / 1e7), 1e-7)
        fingerprint = Data(features.map { UInt8(bitPattern: Int8(clamping: Int(($0 / scale).rounded()))) })
        self.scale = scale
        sounds = Data(Self.labels.map { Self.byte(confidences[$0] ?? 0) })
        self.danceability = danceability
        self.onsets = onsets
        self.brightness = brightness
        self.loudness = loudness
        self.range = range
    }

    var features: [Float] { fingerprint.map { Float(Int8(bitPattern: $0)) * scale } }

    // MARK: Sounds

    /// Confidences differ most by their order of size: a guitar in the background gets 0.02 and one in front 0.5. So a
    /// byte counts even steps of the logarithm.
    private static let floor = 0.004
    private static let span = log((1 + floor) / floor)

    private static func byte(_ confidence: Double) -> UInt8 {
        UInt8(clamping: Int((log((min(max(confidence, 0), 1) + floor) / floor) / span * 255).rounded()))
    }

    /// The logarithm of the confidence of a sound, from 0 for none to 1 for certain.
    func level(_ label: String) -> Double {
        guard let i = Self.places[label] else { return 0 }
        return Double(sounds[sounds.startIndex + i]) / 255
    }

    func confidence(_ label: String) -> Double { exp(level(label) * Self.span) * Self.floor - Self.floor }

    private static let places = Dictionary(uniqueKeysWithValues: labels.enumerated().map { ($1, $0) })

    /// The sounds of the first version of the system's classifier, in the order that `sounds` keeps them.
    static let labels: [String] = """
        accordion acoustic_guitar air_conditioner air_horn aircraft airplane alarm_clock ambulance_siren applause
        artillery_fire babble baby_crying baby_laughter bagpipes banjo basketball_bounce bass_drum bass_guitar bassoon
        bathtub_filling_washing battle_cry bee_buzz beep bell belly_laugh bicycle bicycle_bell bird bird_chirp_tweet
        bird_flapping bird_squawk bird_vocalization biting blender boat_water_vehicle boiling booing boom
        bowed_string_instrument bowling_impact brass_instrument breathing burp bus camera car_horn car_passing_by cat
        cat_meow cat_purr cello chainsaw chatter cheering chewing chicken chicken_cluck children_shouting chime
        choir_singing chopping_food chopping_wood chuckle_chortle church_bell civil_defense_siren clapping clarinet
        click clock coin_dropping cough cow_moo cowbell coyote_howl cricket_chirp crow_caw crowd crumpling_crinkling
        crushing crying_sobbing cutlery_silverware cymbal didgeridoo disc_scratching dishes_pots_pans dog dog_bark
        dog_bow_wow dog_growl dog_howl dog_whimper door door_bell door_slam door_sliding double_bass drawer_open_close
        drill drum drum_kit duck_quack electric_guitar electric_piano electric_shaver electronic_organ elk_bugle
        emergency_vehicle engine engine_accelerating_revving engine_idling engine_knocking engine_starting eruption
        finger_snapping fire fire_crackle fire_engine_siren firecracker fireworks flute fly_buzz foghorn fowl
        french_horn frog frog_croak frying_food gargling gasp giggling glass_breaking glass_clink glockenspiel gong
        goose_honk guitar guitar_strum guitar_tapping gunshot_gunfire gurgling hair_dryer hammer hammond_organ
        harmonica harp harpsichord hedge_trimmer helicopter hi_hat hiccup horse_clip_clop horse_neigh humming insect
        keyboard_musical keys_jangling knock laughter lawn_mower lion_roar liquid_dripping liquid_filling_container
        liquid_pouring liquid_sloshing liquid_splashing liquid_spraying liquid_squishing liquid_trickle_dribble
        mallet_percussion mandolin marimba_xylophone mechanical_fan microwave_oven mosquito_buzz motorboat_speedboat
        motorcycle music nose_blowing oboe ocean orchestra organ owl_hoot percussion person_running person_shuffling
        person_walking piano pig_oink pigeon_dove_coo playing_badminton playing_hockey playing_squash
        playing_table_tennis playing_tennis playing_volleyball plucked_string_instrument police_siren power_tool
        power_windows printer race_car rail_transport railroad_car rain raindrop rapping ratchet_and_pawl
        rattle_instrument reverse_beeps ringtone rooster_crow rope_skipping rowboat_canoe_kayak sailing saw saxophone
        scissors screaming scuba_diving sea_waves sewing_machine sheep_bleat shofar shout sigh silence singing
        singing_bowl sink_filling_washing siren sitar skateboard skiing slap_smack slurp smoke_detector snake_hiss
        snake_rattle snare_drum sneeze snicker snoring speech squeak steel_guitar_slide_guitar steelpan stream_burbling
        subway_metro synthesizer tabla tambourine tap tearing telephone telephone_bell_ringing theremin thump_thud
        thunder thunderstorm tick tick_tock timpani toilet_flush toothbrush traffic_noise train train_horn
        train_wheels_squealing train_whistle trombone truck trumpet tuning_fork turkey_gobble typewriter typing
        typing_computer_keyboard ukulele underwater_bubbling vacuum_cleaner vehicle_skidding vibraphone violin_fiddle
        water water_pump water_tap_faucet waterfall whale_vocalization whispering whistling whoosh_swoosh_swish wind
        wind_chime wind_instrument wind_noise_microphone wind_rustling_leaves wood_cracking writing yell yodeling
        zipper zither
        """.split(whereSeparator: \.isWhitespace).map(String.init)
}
