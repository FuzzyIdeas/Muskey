import CryptoKit
import Foundation
import Network
import os

/// `--tv-selftest`: the Companion protocol's encodings and cryptography against values that pyatv 0.18 and srptools
/// 2.0 computed for the same inputs. Offline: nothing is sent to a TV.
enum AppleTVSelfTest {
    static func run() -> Int32 {
        var failed = 0
        run { ok, line in
            print("\(ok ? "ok  " : "FAIL") \(line)")
            if !ok { failed += 1 }
        }
        var finished = false
        Task { @MainActor in
            await musicChecks { ok, line in
                print("\(ok ? "ok  " : "FAIL") \(line)")
                if !ok { failed += 1 }
            }
            finished = true
        }
        let deadline = Date().addingTimeInterval(30)
        while !finished, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        if !finished {
            print("FAIL the checks of the speaker for music took longer than 30 seconds")
            failed += 1
        }
        return failed == 0 ? 0 : 1
    }

    /// The speaker for music and the volume of a made-up TV, through a new name and through picks during a song. The pairing
    /// and the picks are kept apart from the real ones, and nothing reaches the network.
    @MainActor private static func musicChecks(_ check: (Bool, String) -> Void) async {
        let id = "5E1F7E57-0000-4000-8000-000000000001", key = Data(repeating: 1, count: 32)
        let credentials = HAPCredentials(tvPublicKey: key, secretKey: key, tvID: Data(id.utf8), clientID: Data("selftest".utf8))
        func device(_ name: String) -> AppleTVDevice {
            AppleTVDevice(id: id.lowercased(), name: name, model: "AppleTV14,1", endpoint: .hostPort(host: "127.0.0.1", port: 1))
        }
        defer {
            AppleTVKeychain.delete(id)
            UserDefaults.standard.removePersistentDomain(forName: TVSpeaker.testStore)
        }
        AppleTVKeychain.delete(id)
        UserDefaults.standard.removePersistentDomain(forName: TVSpeaker.testStore)
        guard AppleTVKeychain.save(credentials, name: "Den") else { return check(false, "a made-up pairing is kept") }

        // The made-up TV: what it plays on, its name, and whether it answers.
        var playing = ["tv"], network = "Den", answers = true, linked: [String] = [], switched: [[String]] = []
        let tvs = AppleTVs(select: { speakers, only, name, _ in
            guard answers, name == network else { throw AppleTVError.timeout }
            let before = playing
            if let only, !TVSpeaker.same(before, only) { return before }
            playing = speakers
            switched.append(speakers)
            return before
        }, volumeLink: { name, credentials in
            linked.append(name)
            return TVVolumeLink(name: name, credentials: credentials, endpoint: .hostPort(host: "127.0.0.1", port: 1))
        }, browses: false)
        let pod = TVSpeaker(id: "pod", name: "Pod"), shelf = TVSpeaker(id: "shelf", name: "Shelf")

        TVSpeaker.choose(pod, for: id)
        await tvs.music(playing: true, on: "Den")
        check(playing == ["pod"] && tvs.musicOn == [id], "music switches the TV to its speaker")
        await tvs.music(playing: false, on: "Den")
        check(playing == ["tv"] && tvs.musicOn.isEmpty && TVSpeaker.before(on: id) == nil, "the TV goes back after the music")

        await tvs.music(playing: true, on: "Den")
        TVSpeaker.choose(shelf, for: id)
        await tvs.music(playing: false, on: "Den")
        check(playing == ["tv"], "the TV goes back after another speaker was picked during the song")
        await tvs.music(playing: true, on: "Den")
        check(playing == ["shelf"], "the next song plays on the speaker that was picked")
        TVSpeaker.choose(nil, for: id)
        await tvs.music(playing: false, on: "Den")
        check(playing == ["tv"], "the TV goes back after Set on the TV was picked during the song")

        TVSpeaker.choose(pod, for: id)
        await tvs.music(playing: true, on: "Den")
        _ = await tvs.choose(shelf, for: id, now: false)
        await tvs.music(playing: true, on: "Den")
        await tvs.music(playing: false, on: "Den")
        check(playing == ["tv"], "the TV goes back to the speaker from before both")

        TVSpeaker.choose(pod, for: id)
        await tvs.music(playing: true, on: "Den")
        playing = ["headphones"]
        await tvs.music(playing: false, on: "Den")
        check(playing == ["headphones"], "a speaker that was picked on the TV during the song stays")

        playing = ["tv"]
        await tvs.music(playing: true, on: "Den")
        answers = false
        await tvs.music(playing: false, on: "Den")
        answers = true
        await tvs.music(playing: true, on: "Den")
        await tvs.music(playing: false, on: "Den")
        check(playing == ["tv"], "the TV goes back after a time when it didn't answer")

        // The TV gets another name, which the network gives only after a moment.
        let volume = { (try? await tvs.volume(of: id)) ?? nil }
        tvs.take([device("Den")])
        _ = await volume()
        check(linked == ["Den"] && tvs.volumeLinks.isEmpty, "a connection for the volume that failed is opened anew")
        tvs.take([])
        network = "Attic"
        let started = Task { @MainActor in await tvs.music(playing: true, on: "Attic") }
        try? await Task.sleep(for: .milliseconds(300))
        tvs.take([device("Attic")])
        await started.value
        check(playing == ["pod"] && tvs.musicOn == [id], "a renamed TV switches to its speaker")
        let item = AppleTVKeychain.list().first { $0.id == id }
        check(item?.name == "Attic" && AppleTVKeychain.credentials(id) == credentials, "a renamed TV keeps its pairing under the new name")
        await tvs.music(playing: false, on: "Attic")
        check(playing == ["tv"], "a renamed TV goes back after the music")
        tvs.take([device("Attic")])
        _ = await volume()
        check(linked == ["Den", "Attic"], "the volume of a renamed TV is asked for under its new name")

        // Renamed again, with a stop that comes while the TV is still looked for.
        tvs.take([])
        network = "Loft"
        switched = []
        let start = Task { @MainActor in await tvs.music(playing: true, on: "Loft") }
        let stop = Task { @MainActor in await tvs.music(playing: false, on: "Loft") }
        try? await Task.sleep(for: .milliseconds(300))
        tvs.take([device("Loft")])
        await start.value
        await stop.value
        check(switched == [["pod"], ["tv"]] && tvs.musicOn.isEmpty, "a start and a stop right after it keep their order")
    }

    /// `--tv-probe`: connects to a TV that pyatv paired with, proves the pairing, sends the system info, lists the apps
    /// that the TV can open and quits. Nothing changes on the TV, and nothing is written to the Keychain or the app's
    /// settings. The credentials come from the file that `MUSKEY_TV_CREDENTIALS` names, in pyatv's format, and never
    /// show in the output. `MUSKEY_TV_HOST` (`host` or `host:port`) skips the browse.
    static func probe() -> Never {
        Task { @MainActor in exit(await probeRun()) }
        RunLoop.main.run(until: Date().addingTimeInterval(90))
        print("FAIL the probe took longer than 90 seconds")
        exit(2)
    }

    /// `--tv-speaker`: sets the first paired TV to the one speaker that it plays on already, so nothing changes for a
    /// person, and prints the speakers on the network. A TV that plays on more than one is left alone.
    static func speaker() -> Never {
        Task { @MainActor in
            do {
                for speaker in await TVSpeaker.scan() { print("speaker \(speaker.name) \(speaker.id)") }
                guard let item = AppleTVKeychain.list().first, let credentials = AppleTVKeychain.credentials(item.id) else {
                    print("FAIL no paired TV")
                    exit(1)
                }
                let playing = try await TVSpeaker.select([], only: [], on: item.name, credentials: credentials, identity: .current)
                print("ok   \(item.name) plays on \(playing)")
                guard playing.count == 1 else { exit(0) }
                let started = Date()
                _ = try await TVSpeaker.select(playing, force: true, on: item.name, credentials: credentials, identity: .current)
                print(String(format: "ok   the TV took the change in %.2f s", Date().timeIntervalSince(started)))
                exit(0)
            } catch {
                print("FAIL \((error as? AppleTVError)?.detail ?? "\(error)")")
                exit(1)
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(60))
        print("FAIL the check took longer than 60 seconds")
        exit(2)
    }

    /// The messages and the blocks of the session that sets a speaker, read back.
    /// `--tv-volume`: sets the volume of the first paired TV to the level that it has already, so nothing changes for a person.
    static func volume() -> Never {
        Task { @MainActor in
            do {
                guard let item = AppleTVKeychain.list().first else {
                    print("FAIL no paired TV")
                    exit(1)
                }
                let started = Date()
                guard let level = try await AppleTVs.shared.volume(of: item.id) else {
                    print("ok   only the remote of \(item.name) changes its volume")
                    exit(0)
                }
                print(String(format: "ok   \(item.name) is at %.3f after %.2f s", level, Date().timeIntervalSince(started)))
                let asked = Date()
                let set = try await AppleTVs.shared.volume(of: item.id, setting: level)
                print(String(format: "ok   set to the same in %.3f s", Date().timeIntervalSince(asked)))
                try await Task.sleep(for: .seconds(1))
                let after = try await AppleTVs.shared.volume(of: item.id)
                let same = after.map { abs($0 - level) < 0.01 } == true && set != nil
                print("\(same ? "ok  " : "FAIL") still at the same level")
                exit(same ? 0 : 1)
            } catch {
                print("FAIL \((error as? AppleTVError)?.detail ?? "\(error)")")
                exit(1)
            }
        }
        RunLoop.main.run()
        exit(1)
    }

    private static func volumeChecks(_ check: (Bool, String) -> Void) {
        let sent = ProtoFields(TVSpeakerMessage.volume(0.35, of: "a", id: "set"))?.message(55)
        check(sent?.floats[1] == 0.35 && sent?.text(2) == "a", "a volume reads back")
        var levels = TVVolumeLink.Levels()
        func take(_ field: Int, _ fill: (inout ProtoWriter) -> Void) {
            var body = ProtoWriter(), message = ProtoWriter()
            fill(&body)
            message.bytes(field, body.data)
            if let read = ProtoFields(message.data) { _ = levels.take(read) }
        }
        func can(_ speaker: String, _ capability: Int) {
            var ability = ProtoWriter()
            ability.flag(1, true)
            ability.number(2, capability)
            take(68) { $0.bytes(1, ability.data); $0.text(4, speaker) }
        }
        func at(_ speaker: String, _ level: Float) { take(56) { $0.float(1, level); $0.text(3, speaker) } }
        take(20) { info in
            for speaker in ["a", "b"] {
                var grouped = ProtoWriter()
                grouped.text(19, speaker)
                info.bytes(28, grouped.data)
            }
        }
        can("a", 1)
        at("a", 0.5)
        check(levels.level == nil, "a speaker that only takes steps has no level")
        can("a", 2)
        can("b", 3)
        at("b", 0.25)
        at("c", 0.9)
        check(levels.level == 0.5, "the level of the first speaker that plays")
        let changes = levels.set(0.75)
        check(changes.map(\.speaker) == ["A", "B"] && changes.map(\.level) == [0.75, 0.5], "speakers that play together keep their distance")
    }

    private static func speakerChecks(_ check: (Bool, String) -> Void) {
        let ids = ["5C21A730-0000-4B8F-AB26-E849EF2079B5"]
        let message = TVSpeakerMessage.speakers(ids, id: "change")
        let read = ProtoFields(message)
        check(read?.numbers[1] == 48 && read?.text(2) == "change" && read?.message(52)?.text(4) == ids[0] && read?.message(52)?.text(7) == ids[0],
              "the change of speaker reads back")
        let frame = try? TVSpeakerMessage.frame(message, sequence: 7)
        check(frame.map { TVSpeakerMessage.messages(in: Data($0.dropFirst(32))).first?.text(2) } == "change", "a frame's message reads back")
        check(frame.map { Int($0[2]) << 8 | Int($0[3]) } == frame?.count, "the frame says its size")
        func playing(proxy: Bool) -> [String]? {
            var pod = ProtoWriter(), info = ProtoWriter(), message = ProtoWriter()
            pod.text(19, ids[0])
            info.text(1, "tv")
            info.flag(24, proxy)
            info.bytes(28, pod.data)
            info.flag(29, true)
            message.bytes(20, info.data)
            return ProtoFields(message.data).flatMap(TVSpeakerMessage.playing)
        }
        check(playing(proxy: true) == ids && playing(proxy: false) == ["tv"] + ids, "a TV that plays through a speaker isn't a speaker too")
        volumeChecks(check)
        let shared = Data(repeating: 7, count: 32), long = Data((0 ..< 3000).map { UInt8(truncatingIfNeeded: $0) })
        var ours = HAPBlocks(shared: shared, salt: "s", out: "a", in: "b"), theirs = HAPBlocks(shared: shared, salt: "s", out: "b", in: "a")
        let sealed = (try? ours.seal(long)) ?? Data()
        let first = (try? theirs.open(Data(sealed.prefix(1500)))) ?? Data(), rest = (try? theirs.open(Data(sealed.dropFirst(1500)))) ?? Data()
        check(first.count == 1024 && first + rest == long, "blocks that arrive in pieces open")
        let found = TVSpeaker.speakers(in: [("Pod", ["model": "AudioAccessory5,1", "psi": ids[0]]), ("TV", ["model": "AppleTV14,1", "psi": "x"]),
                                            ("desk", ["model": "Mac17,8", "psi": "y"])])
        check(found == [TVSpeaker(id: ids[0], name: "Pod")], "only speakers are offered")
    }

    @MainActor private static func probeRun() async -> Int32 {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MUSKEY_TV_CREDENTIALS"], let text = try? String(contentsOfFile: path, encoding: .utf8),
              let credentials = HAPCredentials(string: text)
        else {
            print("FAIL set MUSKEY_TV_CREDENTIALS to a file that holds Companion credentials in pyatv's format")
            return 2
        }
        let ms = { (start: Date) in String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000) }
        print("credentials for the TV \(credentials.tvIdentifier)")

        let endpoint: NWEndpoint
        let label: String
        if let host = environment["MUSKEY_TV_HOST"] {
            let parts = host.split(separator: ":")
            let port = parts.count > 1 ? UInt16(parts[1]) ?? 49153 : 49153
            endpoint = .hostPort(host: NWEndpoint.Host(String(parts[0])), port: NWEndpoint.Port(rawValue: port)!)
            label = String(parts[0])
        } else {
            let started = Date()
            let devices = OSAllocatedUnfairLock<[AppleTVDevice]>(initialState: [])
            let browser = AppleTVBrowser { found in devices.withLock { $0 = found } }
            browser.start()
            var match: AppleTVDevice?
            while Date().timeIntervalSince(started) < 8, match == nil {
                try? await Task.sleep(for: .milliseconds(100))
                match = devices.withLock { $0 }.first { $0.matches(credentials.tvIdentifier) }
            }
            browser.stop()
            for device in devices.withLock({ $0 }) { print("found \(device.name) (\(device.model)) \(device.id)") }
            guard let match else {
                print("FAIL no Apple TV with that identifier on the network after \(ms(started))")
                return 1
            }
            print("ok   browse found \(match.name) in \(ms(started))")
            endpoint = match.endpoint
            label = match.name
        }

        let connection = CompanionConnection(endpoint: endpoint, label: label)
        if environment["MUSKEY_TV_TRACE"] != nil { await connection.setTrace { print("     \($0)") } }
        let total = Date()
        var step = Date()
        do {
            try await connection.open()
            print("ok   connect \(ms(step))")
            step = Date()
            try await connection.verify(credentials)
            print("ok   pair verify \(ms(step))")
            step = Date()
            try await connection.sendSystemInfo(clientID: credentials.clientID, identity: .ephemeral)
            print("ok   system info \(ms(step))")
            // The TV left the app list unanswered after only the system info. pyatv starts a session of the TV's remote
            // service on every connection before any command, and the probe sends it only when asked to.
            let session = environment["MUSKEY_TV_SESSION"] != nil
            var sessionID: Int?
            if session {
                step = Date()
                sessionID = try await connection.startSession()
                print("ok   session start \(ms(step))")
            }
            step = Date()
            let apps: [(bundleID: String, name: String)]
            do {
                apps = try await connection.apps()
            } catch AppleTVError.timeout where !session {
                print("FAIL no app list after \(ms(step)) without a session (MUSKEY_TV_SESSION=1 sends _sessionStart first, as pyatv does)")
                await connection.close()
                return 1
            }
            print("ok   \(apps.count) apps listed in \(ms(step)): \(apps.prefix(8).map(\.name).joined(separator: ", "))")
            print("     \(apps.contains { $0.bundleID == AppleTVs.muskeyBundle } ? "Muskey is installed" : "Muskey isn't installed")")
            if let sessionID { try? await connection.stopSession(sessionID) }
            print("ok   everything in \(ms(total))")
            await connection.close()
            return 0
        } catch {
            await connection.close()
            let failure = error as? AppleTVError
            print("FAIL after \(ms(step)): \(failure?.detail ?? String(describing: error))")
            return 1
        }
    }

    private static func hex(_ name: String) -> Data { Data(hexString: vectors[name]!)! }

    static func run(report: (Bool, String) -> Void) {
        speakerChecks(report)
        opack(report)
        tlv(report)
        bigNumbers(report)
        srp(report)
        crypto(report)
        pairVerify(report)
        pairSetup(report)
    }

    // MARK: OPACK

    static let launchMessage = OPACK.dict([
        .init("_i", .string("_launchApp")), .init("_t", .int(2)),
        .init("_c", .dict([.init("_bundleID", .string("com.lowtechguys.Muskey"))])), .init("_x", .int(12345)),
    ])

    private static func opack(_ report: (Bool, String) -> Void) {
        let systemInfo = OPACK.dict([
            .init("_i", .string("_systemInfo")), .init("_t", .int(2)),
            .init("_c", .dict([
                .init("_bf", .int(0)), .init("_cf", .int(512)), .init("_clFl", .int(128)), .init("_i", .string("a1b2c3d4e5f6")),
                .init("_idsID", .data(Data("0123456789abcdef0123456789abcdef0123".utf8))), .init("_pubID", .string("AA:BB:CC:DD:EE:FF")),
                .init("_sf", .int(256)), .init("_sv", .string("170.18")), .init("model", .string("Mac16,8")), .init("name", .string("Muskey")),
            ])),
            .init("_x", .int(40000)),
        ])
        let fetch = OPACK.dict([
            .init("_i", .string("FetchLaunchableApplicationsEvent")), .init("_t", .int(2)), .init("_c", .dict([])), .init("_x", .int(0x1234)),
        ])
        let mixed = OPACK.dict([
            .init("none", .null), .init("yes", .bool(true)), .init("no", .bool(false)), .init("small", .int(39)), .init("byte", .int(40)),
            .init("short", .int(0x1234)), .init("word", .int(0x1234_5678)), .init("long", .int(0x1234_5678_9ABC_DEF0)), .init("float", .float(1.5)),
            .init("uuid", .uuid(UUID(uuidString: "12345678-1234-5678-1234-567812345678")!)),
            .init("longstr", .string(String(repeating: "x", count: 40))), .init("longerstr", .string(String(repeating: "y", count: 300))),
            .init("data", .data(Data(0 ..< 33))), .init("bigdata", .data(Data((0 ..< 300).map { UInt8($0 % 256) }))),
            .init("repeat", .array([.string("same"), .string("same"), .string("other"), .string("same"), .string(String(repeating: "x", count: 40))])),
            .init("list", .array((0 ..< 16).map { .int($0) })),
        ])
        let many = OPACK.dict((0 ..< 16).map { .init("k\($0)", .int($0)) })
        let apps = OPACK.dict([
            .init("_c", .dict([
                .init("com.apple.TVMusic", .string("Music")), .init("com.apple.TVWatchList", .string("TV")),
                .init("com.netflix.Netflix", .string("Netflix")),
            ])),
            .init("_t", .int(3)), .init("_x", .int(7)),
        ])
        for (name, value) in [("sysinfo", systemInfo), ("launch", launchMessage), ("fetch", fetch), ("mixed", mixed), ("many", many), ("apps", apps)] {
            let expected = hex("opack.\(name)")
            let encoded = value.encoded()
            report(encoded == expected, "opack \(name) encodes as pyatv does (\(encoded.count) bytes)")
            let decoded = try? OPACK.decode(expected)
            report(decoded == value, "opack \(name) decodes from pyatv's bytes")
        }
        let decodedApps = try? OPACK.decode(hex("opack.apps"))
        report(decodedApps?["_c"]?.entries?.compactMap(\.value.string) == ["Music", "TV", "Netflix"], "opack app list reads names by bundle")
        // References: the second "_i" of the system info is written as a reference to the first.
        report(systemInfo.encoded().contains(0xA0), "opack repeated key is a reference")
        // pyatv's writer also counts lists and dictionaries in the table of references, which its reader doesn't, so
        // that pyatv reads back a different value for this one. Only strings, data and numbers count here.
        let afterList = OPACK.dict([.init("list", .array([.int(1), .int(2)])), .init("x", .string("same")), .init("y", .string("same"))])
        report((try? OPACK.decode(afterList.encoded())) == afterList, "opack reference after a list reads back")
        report((try? OPACK.decode(Data([0xE1, 0x41, 0x61]))) == nil, "opack truncated message fails")
        report((try? OPACK.decode(Data([0xA3]))) == nil, "opack reference to nothing fails")
    }

    // MARK: TLV8

    private static func tlv(_ report: (Bool, String) -> Void) {
        report(TLV8.encode([(.method, Data([0])), (.seqNo, Data([1]))]) == hex("tlv.m1"), "tlv8 M1 as pyatv writes it")
        let key = Data((0 ..< 384).map { UInt8($0 % 251) })
        let long = TLV8.encode([(.seqNo, Data([3])), (.publicKey, key), (.proof, Data(0 ..< 64))])
        report(long == hex("tlv.long"), "tlv8 384-byte value in 255-byte pieces")
        let read = TLV8.decode(hex("tlv.long"))
        report(read[TLV8.Tag.publicKey.rawValue] == key && read[TLV8.Tag.proof.rawValue] == Data(0 ..< 64) && read[TLV8.Tag.seqNo.rawValue] == Data([3]),
               "tlv8 pieces joined again")
    }

    // MARK: Big numbers

    private static func bigNumbers(_ report: (Bool, String) -> Void) {
        // Small cases against plain arithmetic.
        var ok = true
        for (base, exponent, modulus) in [(4, 13, 497), (7, 560, 561), (123_456, 65537, 1_000_003), (2, 0, 9), (0, 5, 7)] as [(UInt64, UInt64, UInt64)] {
            var expected: UInt64 = 1 % modulus
            for _ in 0 ..< exponent { expected = expected * base % modulus }
            if ATVBigUInt(base).power(ATVBigUInt(exponent), modulus: ATVBigUInt(modulus)) != ATVBigUInt(expected) { ok = false }
        }
        report(ok, "bigint small powers")
        // Fermat: a^(p-1) = 1 mod p for the 3072-bit prime.
        let a = ATVBigUInt(bytes: Data(repeating: 0xAB, count: 200))
        let started = Date()
        let one = a.power(HAPSRP.prime - ATVBigUInt(1), modulus: HAPSRP.prime)
        report(one == ATVBigUInt(1), String(format: "bigint 3072-bit Fermat check (%.0f ms)", Date().timeIntervalSince(started) * 1000))
        let x = ATVBigUInt(bytes: Data((0 ..< 70).map { UInt8($0 * 7 % 256) }))
        let y = ATVBigUInt(bytes: Data((0 ..< 40).map { UInt8($0 * 13 % 256) }))
        report((x * y) % y == ATVBigUInt(words: []) && (x * y + ATVBigUInt(5)) % y == ATVBigUInt(5) && x + y - y == x, "bigint multiply, add, subtract, remainder")
    }

    // MARK: SRP

    private static func srp(_ report: (Bool, String) -> Void) {
        let started = Date()
        guard let answer = try? HAPSRP.answer(pin: vectors["srp.pin"]!, salt: hex("srp.salt"), serverPublic: hex("srp.B"), privateKey: hex("srp.a")) else {
            return report(false, "srp answer")
        }
        let ms = Date().timeIntervalSince(started) * 1000
        report(answer.publicKey == hex("srp.A"), "srp public value A as srptools")
        report(answer.sessionKey == hex("srp.K"), "srp session key K as srptools")
        report(answer.proof == hex("srp.M1"), String(format: "srp proof M1 as srptools (%.0f ms)", ms))
        report(answer.serverProof == hex("srp.M2"), "srp server proof M2 as srptools")
        let wrong = try? HAPSRP.answer(pin: "1235", salt: hex("srp.salt"), serverPublic: hex("srp.B"), privateKey: hex("srp.a"))
        report(wrong != nil && wrong?.proof != answer.proof, "srp another PIN gives another proof")
        let random = try? HAPSRP.answer(pin: "1234", salt: hex("srp.salt"), serverPublic: hex("srp.B"))
        report(random?.publicKey.count == 384 && random?.proof.count == 64, "srp random private value fills 384 bytes")
        report((try? HAPSRP.answer(pin: "1234", salt: hex("srp.salt"), serverPublic: HAPSRP.prime.bytes())) == nil, "srp server value of N is refused")
    }

    // MARK: HKDF, ChaCha20-Poly1305, Ed25519

    private static func crypto(_ report: (Bool, String) -> Void) {
        let shared = hex("hkdf.shared")
        report(HAPCrypto.hkdf(shared, salt: "Pair-Verify-Encrypt-Salt", info: "Pair-Verify-Encrypt-Info") == hex("hkdf.verify"), "hkdf pair verify key")
        report(HAPCrypto.hkdf(shared, salt: "", info: "ClientEncrypt-main") == hex("hkdf.client")
            && HAPCrypto.hkdf(shared, salt: "", info: "ServerEncrypt-main") == hex("hkdf.server"), "hkdf session keys with an empty salt")

        let key = hex("chacha.key")
        let sealed = try? HAPCrypto.seal(hex("chacha.plain"), key: key, nonce: HAPCrypto.nonce("PV-Msg02"))
        report(sealed == hex("chacha.pv2"), "chacha message nonce PV-Msg02")
        report(sealed.flatMap { try? HAPCrypto.open($0, key: key, nonce: HAPCrypto.nonce("PV-Msg02")) } == hex("chacha.plain"), "chacha message opens")

        // Frames: the counter nonce and the header as authenticated data, round trip with a TV's cipher.
        var ours = CompanionCipher(outKey: key, inKey: key)
        let payload = launchMessage.encoded()
        let header = Data([8, 0, 0, UInt8(payload.count + 16)])
        let first = try? ours.encrypt(payload, header: header)
        let second = try? ours.encrypt(payload, header: header)
        report(first.map { header + $0 } == hex("chacha.frame0") && second.map { header + $0 } == hex("chacha.frame1"), "chacha frames 0 and 1 as pyatv")
        var theirs = CompanionCipher(outKey: key, inKey: key)
        let back = [first, second].compactMap { $0 }.compactMap { try? theirs.decrypt($0, header: header) }
        report(back == [payload, payload], "chacha frames decrypt in order")
        var wrongHeader = CompanionCipher(outKey: key, inKey: key)
        report(first.flatMap { try? wrongHeader.decrypt($0, header: Data([8, 0, 0, 0])) } == nil, "chacha frame with another header fails")

        let client = try? Curve25519.Signing.PrivateKey(rawRepresentation: hex("verify.clientSeed"))
        report(client?.publicKey.rawRepresentation == hex("verify.clientLTPK"), "ed25519 public key from seed")
        report(client?.publicKey.isValidSignature(hex("verify.edSig"), for: Data("muskey".utf8)) == true, "ed25519 pyatv signature checks")
        let tvX = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: hex("verify.tvX"))
        report(tvX?.publicKey.rawRepresentation == hex("verify.tvXPub"), "x25519 public key")
    }

    // MARK: Pair verify

    private static func pairVerify(_ report: (Bool, String) -> Void) {
        guard let credentials = HAPCredentials(string: vectors["verify.credentials"]!),
              let ephemeral = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: hex("verify.clientX"))
        else { return report(false, "pair verify credentials parse") }
        report(credentials.string == vectors["verify.credentials"]! && credentials.tvIdentifier == "0A1B2C3D-0000-4000-8000-000000000001",
               "credentials in pyatv's format")
        report(HAPCredentials(string: "00:11") == nil && HAPCredentials(string: "zz:zz:zz:zz") == nil, "credentials of another shape fail")

        var verify = HAPPairVerify(credentials: credentials, ephemeral: ephemeral)
        report(verify.publicKey == hex("verify.clientXPub"), "pair verify public key")
        guard let m3 = try? verify.respond(tvPublic: hex("verify.tvXPub"), encrypted: hex("verify.m2")) else {
            return report(false, "pair verify accepts the TV's M2")
        }
        report(true, "pair verify accepts the TV's M2")
        let keys = verify.sessionKeys()
        report(keys?.output == hex("verify.outKey") && keys?.input == hex("verify.inKey"), "pair verify session keys")

        // The TV's side of M3: decrypt and check our signature.
        let key = HAPCrypto.hkdf(hex("verify.shared"), salt: "Pair-Verify-Encrypt-Salt", info: "Pair-Verify-Encrypt-Info")
        let tlv = (try? HAPCrypto.open(m3, key: key, nonce: HAPCrypto.nonce("PV-Msg03"))).map(TLV8.decode)
        let signed = hex("verify.clientXPub") + hex("verify.clientID") + hex("verify.tvXPub")
        let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: hex("verify.clientLTPK"))
        report(tlv?[TLV8.Tag.identifier.rawValue] == hex("verify.clientID")
            && tlv?[TLV8.Tag.signature.rawValue].map { publicKey?.isValidSignature($0, for: signed) == true } == true,
            "pair verify M3 carries our identifier and signature")

        // Another TV's key, or a changed message, is refused.
        var other = HAPPairVerify(credentials: HAPCredentials(tvPublicKey: hex("verify.clientLTPK"), secretKey: credentials.secretKey,
                                                              tvID: credentials.tvID, clientID: credentials.clientID), ephemeral: ephemeral)
        report((try? other.respond(tvPublic: hex("verify.tvXPub"), encrypted: hex("verify.m2"))) == nil, "pair verify another TV key fails")
        var changed = hex("verify.m2")
        changed[changed.startIndex] ^= 1
        var tampered = HAPPairVerify(credentials: credentials, ephemeral: ephemeral)
        report((try? tampered.respond(tvPublic: hex("verify.tvXPub"), encrypted: changed)) == nil, "pair verify changed M2 fails")
    }

    // MARK: Pair setup

    private static func pairSetup(_ report: (Bool, String) -> Void) {
        guard let signing = try? Curve25519.Signing.PrivateKey(rawRepresentation: hex("verify.clientSeed")) else { return report(false, "pair setup key") }
        var setup = HAPPairSetup(pairingID: hex("verify.clientID"), signing: signing)
        guard let m3 = try? setup.proof(pin: "1234", salt: hex("srp.salt"), tvPublic: hex("srp.B"), privateKey: hex("srp.a")) else {
            return report(false, "pair setup M3")
        }
        report(m3.publicKey == hex("srp.A") && m3.proof == hex("srp.M1"), "pair setup M3 public value and proof")
        report((try? setup.check(tvProof: hex("srp.M2"))) != nil && (try? setup.check(tvProof: hex("srp.M1"))) == nil, "pair setup M4 proof checked")

        // M5, decrypted as the TV would.
        let psKey = hex("setup.psKey")
        let m5 = (try? setup.exchange(name: "Muskey")).flatMap { try? HAPCrypto.open($0, key: psKey, nonce: HAPCrypto.nonce("PS-Msg05")) }.map(TLV8.decode)
        let signed = hex("setup.controllerX") + hex("verify.clientID") + hex("verify.clientLTPK")
        report(m5?[TLV8.Tag.identifier.rawValue] == hex("verify.clientID") && m5?[TLV8.Tag.publicKey.rawValue] == hex("verify.clientLTPK")
            && m5?[TLV8.Tag.signature.rawValue].map { signing.publicKey.isValidSignature($0, for: signed) } == true
            && m5?[TLV8.Tag.name.rawValue].flatMap { try? OPACK.decode($0) }?["name"] == .string("Muskey"),
            "pair setup M5 identifier, key, signature and name")

        // M6 from pyatv's stand-in for the TV.
        let result = try? setup.credentials(from: hex("setup.m6"))
        report(result?.credentials.string == vectors["verify.credentials"]! && result?.signatureValid == true, "pair setup M6 gives the credentials")
    }

    // MARK: Vectors

    /// Computed on a Mac with pyatv 0.18.0, srptools 2.0.0 and cryptography 46, from fixed inputs: none of it belongs to a
    /// real TV.
    private static let vectors: [String: String] = [
        "opack.sysinfo": """
e4425f694b5f73797374656d496e666f425f740a425f63ea435f626608435f6366310002455f636c466c3080a04c61316232633364346535\
6636465f69647349449124303132333435363738396162636465663031323334353637383961626364656630313233465f70756249445141\
413a42423a43433a44443a45453a4646435f7366310001435f7376463137302e3138456d6f64656c474d616331362c38446e616d65464d75\
736b6579425f7831409c
""",
        "opack.launch": """
e4425f694a5f6c61756e6368417070425f740a425f63e1495f62756e646c65494456636f6d2e6c6f7774656368677579732e4d75736b6579\
425f78313930
""",
        "opack.fetch": """
e4425f696046657463684c61756e636861626c654170706c69636174696f6e734576656e74425f740a425f63e0425f78313412
""",
        "opack.mixed": """
ef446e6f6e65044379657301426e6f0245736d616c6c2f446279746530284573686f727431341244776f72643278563412446c6f6e6733f0\
debc9a7856341245666c6f617436000000000000f83f44757569640512345678123456781234567812345678476c6f6e6773747261287878\
7878787878787878787878787878787878787878787878787878787878787878787878787878496c6f6e676572737472622c017979797979\
7979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979\
7979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979\
7979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979\
7979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979\
7979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979797979\
79797979797979797979797979797944646174619121000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f2047\
62696764617461922c01000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d\
2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f606162636465\
666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d\
9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5\
d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff000102030405060708090a0b0c0d\
0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b46726570656174d54473616d65b9456f74686572b9b1446c6973\
74df08090a0b0c0d0e0f10111213141516170303
""",
        "opack.many": """
ef426b3008426b3109426b320a426b330b426b340c426b350d426b360e426b370f426b3810426b3911436b313012436b313113436b313214\
436b313315436b313416436b31351703
""",
        "opack.apps": """
e3425f63e351636f6d2e6170706c652e54564d75736963454d7573696355636f6d2e6170706c652e545657617463684c6973744254565363\
6f6d2e6e6574666c69782e4e6574666c6978474e6574666c6978425f740b425f780f
""",
        "tlv.m1": "000100060101",
        "tlv.long": """
06010303ff000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132\
333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a\
6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9fa0a1a2\
a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9da\
dbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fa0001020303810405060708090a0b0c0d0e0f101112131415\
161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d\
4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182838404\
40000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f30313233343536\
3738393a3b3c3d3e3f
""",
        "srp.pin": "1234",
        "srp.salt": "0102030405060708090a0b0c0d0e0f10",
        "srp.a": "1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f",
        "srp.B": """
1a15ae0bac0e02d0482b0a9c0ea77d21084624e03e59f9cf60574c259f1bde9705bb5978d85028970ffe1a15320c1cc7616430705413eb9a\
8cfba11278a10788f29dc49d28bb9bc8eb199f9b06aa7d9acdb01382f8c1c7c045626a39032014b8fcfb509aa2b22acaa5f963f2db321725\
4d32d7406571b6c3180f8fdb975664bcfc1b47f949ed5f17a36f158cd37c079ee6448112cda7209e29c71e6d394d215b71c7425a9d1a7b25\
e5e0280b4540224634b56caba252091fca6d6d9b1f2f64534690197d08d2131433138334b30511a0c40e58b021a05036cba8fa271368ca4d\
b83df47a31787709c4b3655d4ec72e2357ba2d102d7dd8cbf21ba8fe284f8baf043989a1d177822fbebe06cd87e2cdcfe02df8359df85277\
8f416b22fe2fa9aeaae36fba38589bb20e76bc79c5188d2316450381a1ee9354b5ccf51082251667b1bf5b7320a4ce782c5c675b40cfd13f\
fdf473be59b1117262b6c1c39f74aa5e187c2fbe687801039ab0cf9db5156e3623c3855ca92f0faa64a57b31a292a68a
""",
        "srp.A": """
86c32d0620a6f919061d4d01e4d1b75b774076c648674f2ecdee61eecec11241de2f3f5e13ebe5b52cfa9b1deb7e92a926227c12287208ca\
7a3fc6cce5663e5b3ffe47d1f3efb593ec6a431b553e55b5c35b802b0895802865b853c1df786de430f28cd84c4191bfb9b7498706829ec0\
861c3834bce90f4b332c09d623dcac458bbcda40a8616966857f51ed67ad524df488fcd57983a164f710117cea42a38dd40cb95473fc67bb\
8f3c7ecfa11ccd743e8bc03f99c751fb8eea2567665e3a13b27081c6e49e7f20aa0737447fb60cf20d7b385be6bdabd69c542f2026838245\
7339a64b30a4358a63fdb7d2cdee58dbf1f6707c98cd6256d8eb9ef71cd20df58caf7ae652310792ff0de4df5ba565851f394fc1e9488955\
430a1b80e4eb45e3eed17da90e3dc3fb06689aba2eb3d1f57afed71773cd0d4014fe4a3513128c1f600db3bc2ad7abcd6bc3c4731d882269\
a9db06cebf23f60ca78cdad816750b823ba739b35691a487fbd108f4424615113af895629a2a822528385e76591491bd
""",
        "srp.K": """
683c0b0650480bd36c328d9e721dd1ef6e8b40c236a39416f7b0b5234549604fccce308adb330c0b70532b60d12d498d1f07371703553a1c\
72dee8c2260620f7
""",
        "srp.M1": """
7f317fbe14b284980757966bdb443ad11a8cc1756cf720439199efc574189486c5137b589bdedff5a55aa1a4e63df82eae4141c63fcbae5c\
61bd75dcd28dede8
""",
        "srp.M2": """
f41992a2ef05e460599889996ab7f8f9fde3df4bb5ea9602d4f3ebc659f339df961c734beaec364dbd79048560213ba9b9e7e30d8fa534d4\
a732d20d25ad9336
""",
        "hkdf.shared": "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
        "hkdf.verify": "faf9f3558a8ed1e45219bd94fb6d27e5b43a1bc861157fc2a0d291d8e3df410a",
        "hkdf.client": "9f8aa265911271e6d6e90daf564d82b5913d4b760373afbd6c03e675af681f8d",
        "hkdf.server": "df91c3c41e8d3901f7c525e250cb59237271d5a0202cdd8dd8bd3a4ade77bfe8",
        "chacha.key": "6465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f80818283",
        "chacha.plain": "68656c6c6f206170706c65207476",
        "chacha.pv2": "2bd1ffff9573b9a97268ebf1c06c05de9312ea6d548d842640083f7b213e",
        "chacha.frame0": """
0800004efc11343e39b767231b1281fa6de8a527c7c561a127cba397e7c484ee70116f15dc4a2abdd0a39f73324c04240f3c11be3924bd8a\
c5774d1abaa8e1bd18355d54f45f02dea1e07bd4c64f3874fc26
""",
        "chacha.frame1": """
0800004e2c171abb5dc532c3007e079d236a1b26bfb0a1a23436c68dc4145a94911b43ed16c17bde769fbad94e24f51b94f1c6fa8b8b0a93\
516c1f6afa1b1ba9d767c842d9f064c9993f211a7d1243aac70b
""",
        "verify.tvSeed": "0707070707070707070707070707070707070707070707070707070707070707",
        "verify.tvLTPK": "ea4a6c63e29c520abef5507b132ec5f9954776aebebe7b92421eea691446d22c",
        "verify.clientSeed": "0909090909090909090909090909090909090909090909090909090909090909",
        "verify.clientLTPK": "fd1724385aa0c75b64fb78cd602fa1d991fdebf76b13c58ed702eac835e9f618",
        "verify.tvX": "0303030303030303030303030303030303030303030303030303030303030303",
        "verify.tvXPub": "5dfedd3b6bd47f6fa28ee15d969d5bb0ea53774d488bdaf9df1c6e0124b3ef22",
        "verify.clientX": "0505050505050505050505050505050505050505050505050505050505050505",
        "verify.clientXPub": "50a61409b1ddd0325e9b16b700e719e9772c07000b1bd7786e907c653d20495d",
        "verify.shared": "8a7eddf1d2e69d6c895a5e969092dd6be0caa725d435c0244fe33fc2259aa847",
        "verify.atvID": "30413142324333442d303030302d343030302d383030302d303030303030303030303031",
        "verify.clientID": "30423143324433452d303030302d343030302d383030302d303030303030303030303032",
        "verify.m2": """
e43b63e842d0144f6ea46905fdb20cc7f15cf7f5093149e1df6f09354e6161ba3530b8252c43ea1d16ffec0354b4fff910d662bab218fd0d\
aaaff8b016c5c92e66e8f5ca8268fe7731d966c781ffb4d348de962390a20ed9bf68167ad4e63578aceaf4737f0835365e7e9a286a2113cd\
132cb9e8f4246710
""",
        "verify.outKey": "8177b6db0f7b4994f2d13ef8463ff155bd12fd637e943835728631e09339b50e",
        "verify.inKey": "fac81d33708e437be599a62c636bbd53b894b929f87038ae58eb3ee3cdc26da9",
        "verify.credentials": """
ea4a6c63e29c520abef5507b132ec5f9954776aebebe7b92421eea691446d22c:09090909090909090909090909090909090909090909090\
90909090909090909:30413142324333442d303030302d343030302d383030302d303030303030303030303031:30423143324433452d303\
030302d343030302d383030302d303030303030303030303032
""",
        "verify.edSig": """
49f978015dae83af6332e30d56b5dcde142bca19ebf44e592104c28e6a8e8bf3a1bd3f996a7418c0ef0ecfb22badb5af22125692c8177f1a\
2647cffe61513a00
""",
        "setup.psKey": "b627e9d7e4b218f1512c463444fa050048fece3761636d7384861861a4b74ba6",
        "setup.controllerX": "1a93deda47c12b9283df22ea3abbba6b157144fa91a924f66ebefc993c1397b2",
        "setup.m6": """
533ff7353b08b37bc3c09fd9f8602005143e3ef46404534f2c07d0f94bdf69a1f713f2a3549bc9018e11b8bdb159916154ba8bad6ee0b913\
10af028f3e03cabb595affa4c4fda7be73ce6b5673f551cb5f0232383a3e5c204f55eb1d7f27715e49a6667c9bf24151ef9b7d019d3a0f14\
d28a222ccfe012c0d3c51b0b9c44f81e2f79721e3cbea395b4e3c9150abff73a6a73c96434ac6b7d4ab8
""",
    ]
}
