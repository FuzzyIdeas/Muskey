# Developing Muskey

## How it works

### Listening

Muskey listens through a Core Audio process tap on the whole system mix. The tap needs the **System Audio Recording** permission, and no loopback driver.

#### Without System Audio Recording

Muskey works with files and links without the permission. Muskey Player plays them, the key and the tempo are read from the file, and Muskey Player changes the key and plays the stems itself. A `pitch <cents>` line on its stdin puts Apple's time-pitch unit in the song's audio mix (an `MTAudioProcessingTap`, after AVPlayer's rate change), which also keeps the song in its key at another tempo. The tap goes on a song only once its pitch has to change. Saving a file renders it from the file, as it does with the permission.

Muskey never asks for the permission at launch, for a file or for a link. Every tap checks it first (`AudioCapturePermission.require()`), since a tap made without it makes macOS ask. Muskey asks only when a feature that hears other apps is used: Live system sound or the hotkey over another app's song, a key or tempo change or the stems of another app's song, a phone that listens through the web remote, and Always listening when it is turned on. A refusal shows on the control that was used, as a red pill with an ✕ that dismisses it and **Open System Settings** beside it. Always listening shows a red *Not allowed* pill in Settings > Listening. Muskey reads the permission every 2 seconds for 5 minutes after a reminder shows, and the reminders go once it is allowed. The first launch shows the sources instead of a listen. The lyrics of another app's song aren't timed or written by ear, and its waveform shows only what was drawn before.

##### Stems in Muskey Player

A `stems <json>` line (`StemsRequest`) names the file that keeps the stems of the song, how loud each one plays and which parts of the song it holds so far. `StemsMixer` (`Shared/StemsMix.swift`) reads them in the tap and plays their sum in place of the song, with a crossfade of 20 ms. With every stem at full volume, the song itself plays. The tap sits before AVPlayer's rate change, where AVPlayer gives the exact place in the song of each buffer. After the rate change, that place is off by up to 50 ms and more, by another amount after each seek. AVPlayer reads that far ahead, so a mute is heard about 0.3 seconds after the click. Without the permission, the songs open with AVFoundation's precise timing (`prepare places`), or a seek in a FLAC or in an MP3 with a variable bit rate would land beside its place.

A song gets this tap the first time its stems play, and falls silent for half a second as it does. With Lock Instruments on, the next songs open with it (`prepare stems`). Not every song has it, because two songs with taps no longer join without a gap. A slowed song that is shifted up to its key before the rate change would lose its treble, so AVPlayer keeps the key of a song with this tap, and the tap shifts it only by a key change.

The first time, `StemsCacheBuilder` separates the song from the place that plays to its end, and then what is before it (`StemsPlan`). Muskey Player reads the file while it is written, so the stems play as soon as the first window is done, and the song plays as it is where they are missing. A seek to such a place moves the separation there. Two parts of a song fade into each other over 50 ms, since two separations of the same moment differ a little. Karaoke starts the song over once the stems of its start are there. When the permission arrives in the middle of a song, the pitch change takes the stems over.

A phone that listens through the web remote hears the songs of Muskey Player without the permission too. A `phone <rate> <pipe>` line names a pipe (`PhonePipe`), which Muskey Player fills with the sound of its songs as 16-bit stereo at that rate, while it plays them at volume 0 on the Mac (`PhoneFeed`). A muted AVPlayer gives its tap silence after a few seconds, so it is never muted. The tap gets each buffer about 0.3 seconds before it is heard. Every 20 ms, the feed sends the samples that reached the place that plays, at the volume of the fades and of loudness normalization. The early tap comes before the rate change, so the feed changes the tempo of its samples itself. While a phone listens, each song has a tap from its start, and two songs join with a short gap. A new rate just as a seek ends can stop AVPlayer's clock while the sound plays on, so Muskey Player sets the rate once the clock runs again. `App.syncPhone` picks what the phone hears. A phone picks itself a moment before it opens a song, so Muskey waits 2 seconds before it asks for the permission over another app's song. A song change on the Mac never asks: the phone goes back to the Mac with an error.

`--selftest` checks the mixer and the plan, and `--stems-parts` a real song.

### Finding the key

Muskey finds the key with [Essentia](https://essentia.upf.edu)'s KeyExtractor and the `shaath` profile. It runs the KeyExtractor once a second over everything that it heard so far.

### Changing the key

A second process tap mutes every app except Muskey. Muskey sends that audio through [Rubber Band](https://breakfastquay.com/rubberband/)'s R3 engine and a limiter, then plays the result on the default output.

While Muskey Player plays the song, the tap hears and mutes only Muskey Player, so other sounds play as they are. Muskey builds the tap again when the song moves between Muskey Player and another player, which starts the stems over. A tap of Muskey Player that is made while its song starts stalls its sound for 5 to 15 seconds, so when the pitch change already runs, the tap of every app stays until the new song has been heard for a second.

The tap is private to Muskey. When Muskey quits or crashes, the Mac plays its audio unchanged again.

### Now Playing

macOS has no public API for Now Playing. Muskey reads it from the private MediaRemote framework, through a small helper.

Since macOS 15.4, only code signed with an Apple identifier can read MediaRemote. For that reason, the helper is signed as `com.apple.controlcenter.Muskey`.

The helper also sends two commands to the player: play or pause, for Space over the HUD, and a move to another place in the song, for karaoke and the seek keys.

With the lyrics showing, the keys `←` and `→` seek 5 seconds back or ahead, and in karaoke the keys `0` to `9` move the song to its start or to a tenth of its length. While karaoke's stems show, the number keys stay with the stems. `N` and `P` play the next and the previous song in every layout.

The seek keys and their hints exist only while a seek is instant. While the stems are separated live, a seek would start their countdown again, and while the lyrics play behind the song, it would start the lyrics delay over. In both cases the arrows and the keys `1` to `9` do nothing. The key `0` in karaoke still starts the song over, the same way as Start song from beginning does while the stems play. A song in Muskey Player whose stems are in the cache (see Stems) keeps the seek keys with the stems on, since the stems of every moment of it are there already.

Players differ in the move they take, so Muskey tries three in turn:

1. The elapsed time that Now Playing shows, which Spotify, Music and Safari take.
2. The seek command, sent to the player's process the way Control Center's scrubber sends it, when the song hasn't moved 2.5 seconds after the first.
3. The player's AppleScript, for Spotify, Music, TV, Swinsian and VLC. macOS asks for the Automation permission the first time Muskey scripts a player, so a player that takes an earlier move never asks.

The move that worked is kept for the player's next seeks until Muskey quits. A player that took none of them, or that Muskey isn't allowed to script, is left alone by the seek keys until Muskey quits. Karaoke's start in Muskey Player always takes the elapsed time, since Now Playing reports that move at once and karaoke waits for the report.

### Playing files and links

Muskey plays the songs that are opened in it: dropped on the HUD, pasted with Command-V over it, picked with **Open File…** or **Open URL…** in the menu, or opened with Muskey in Finder. A small app inside Muskey, Muskey Player, plays them and tells Now Playing about them. Muskey's taps leave out the audio that the Muskey app plays, so the player is a separate app. The key, the pitch change, the stems and the lyrics then work as they do with any other player. Before a song plays, Muskey pauses the song that another app plays.

A link to an audio or video file is downloaded directly. Muskey downloads any other link with [yt-dlp](https://github.com/yt-dlp/yt-dlp), from Homebrew, pipx or Muskey's folder. Without yt-dlp, the HUD offers **Install yt-dlp**, which downloads the official build for macOS from yt-dlp's GitHub releases and checks it against the SHA-256 sums published with it. When a download with that copy fails, Muskey updates it once with `yt-dlp -U` and tries again.

yt-dlp takes only the audio. With ffmpeg, it converts any audio to M4A. Without ffmpeg, it takes M4A, MP3 or MP4, and Muskey copies the audio into a new M4A, since AVFoundation reads the DASH M4A of YouTube as twice as long as it is. Muskey keeps up to 2 GB of downloaded songs in `~/Library/Caches/Muskey/Links`, so a link opened again plays at once.

The HUD opens at once on a link, and on a file on a network volume, and shows the step that runs until the song plays:

| Step | What runs |
|---|---|
| Reading | yt-dlp reads the page until it names the song. For a file on a network volume, Muskey Player reads the file until it can play it |
| Downloading | The download, with the part done as a percent while the size is known |
| Converting | yt-dlp's post-processing (ffmpeg takes the audio out), then Muskey's copy into an M4A and the download of the cover |
| Installing yt-dlp | The download of yt-dlp, then its checks |
| Updating yt-dlp | `yt-dlp -U`, after a download with Muskey's copy failed |

Under the step, the HUD names the song as the record shows it once it plays. Before a download, yt-dlp prints the page's title, track, artist and channel as JSON, and Muskey cleans them the way it cleans them for Now Playing: `Artist - Song (Official Video)` shows as the song with its artist under it. A link to a file shows the name of the file.

While nothing plays, the step shows beside an empty platter, and a ring around the platter fills with the part done. While a song plays, in Muskey Player or in another app, its record stays and keeps turning: the step takes the side of the key in the wide layout and the part under the record on the card. Muskey doesn't draw a ring around that record, since a ring would read as the progress of the song that plays, and a bar under the name fills instead. The glass keeps the size that it had with the record, so the record doesn't move.

**Cancel**, and Escape, stop the step that runs: they end yt-dlp, the download or the install, and tell Muskey Player to drop a file that it still reads (`cancel` on its stdin). The song that plays goes on. **Continue in Background** and Backspace leave the song to open in the pill at the top right of the screen, and the HUD opens again when it plays. Over a song that plays with changes (a pitch or tempo change, stems, a loop, karaoke or the key picker), the HUD goes back to that song. Otherwise it closes, as the ✕ of the HUD does. On the card, a small line under the record of the playing song names it. A failure shows in the place of the step as a red pill with **Retry** or **Install yt-dlp**, and Escape dismisses it. A song of the queue that starts to download when the one before it ends doesn't open a closed HUD.

### Names of songs

A song is named by its title tag. A file without one is named by its file name, and `Artist - Title` gives both. A link to a file without a title tag is named by the file in the link, with the percent escapes decoded and without the extension (`SongName.link`), never by the file in Muskey's cache: Muskey hands that name to Muskey Player with the song.

Browsers and video players often report the name of a file as the title, like `concert.mp4`. A title from Now Playing loses the extension of a media file where the helper's report is decoded (`NowPlaying.Track.decode`), so the record, the lyrics search and the key lookup all get `concert`. A title that ends in anything else stays whole.

**Open URL…** shows a field for a link or the path of a file, in a glass bar like the HUD's, with the songs downloaded from links before listed under it. Several files opened together play one after another. **Stop Playing**, in the menu bar menu and in the File menu while a song plays in Muskey Player, quits the player.

### Controls on the record

A click on the record plays or pauses the song, as Space does. With the pointer over the record, its cover shrinks a little, the previous and next glyphs show on the rim, at its sides, and a white play or pause glyph with a shadow shows in the middle of the cover, which is dimmed and blurred a little under it. The pointer over the cover dims and blurs it more, and a click on the cover plays or pauses the song. A two-finger swipe across the HUD skips too: fingers moving right play the next song, and fingers moving left play the previous one. **Natural swiping** in Settings > General turns that round. Only a trackpad swipe that is mostly sideways counts. Scrolling the lyrics or turning the wheel of a mouse doesn't change the song. These controls send the commands of the media keys to the app that plays the song, so they work with any player.

### Buttons that act on the press

On the iPhone, the iPad and in the web remote, a button whose tap means one thing only acts as the finger lands, not when it lifts: Key down and Key up, Play and Pause, the round glass buttons at the top of a screen, and Play, Record, Stop and Mark in the recording studio. On the iPhone and the iPad they are `PressButton`s (`iOS/App/UI/Common/PressButton.swift`), and in the web remote they use `onPress`. A hold that only adds to the tap acts on the press too: Key up steps a semitone as the finger lands, and holding it turns that semitone into an octave from where the press found the key.

A button keeps acting on the lift when something that happens after the finger lands can still change what the tap does: a double tap (the key between Key down and Key up), a hold that does something else (Loop, Vocals), a swipe of its own (Back 5 seconds and Forward 5 seconds, which a swipe turns into Previous song and Next song), or a scroll view around it (the open dock, lists and sheets). The key's double tap acts as the second finger lands.

### Scratch to shuffle

A song that is changed while it plays fades out over half a second, starting as soon as it is asked to change, and the next one fades in as slowly. The fade is worked out sample by sample in the core (`me_fade`), and it waits for the sound of a new song, so it never starts halfway. A song that ended or is paused doesn't fade, and songs that follow each other without being asked keep playing with no gap. A pause fades out over a quarter of a second while the button already shows it, and the play after it fades in (`me_play_fading`). A song that plays from its start keeps its first note. The Apple TV does the same with the iPhone's settings, which come with each play, over 0.6 seconds for a pause and a second between songs. On the Mac, Muskey Player fades its volume, and tells Muskey, which fades the instruments that it plays itself (`ps_dip`, `ps_set_pause_fade`). Fade between songs and Fade on pause in Settings turn them off. `FadeTests` renders each case.

Siri plays music with the words "Play … on Muskey". `PlayAudioIntent` adopts the system's schema for audio, and `MuskeyAudioQuery` gets the words that were said. `VoiceRequest` reads them, and the search of Jump to finds the song, the album, the playlist or the artist (`AppModel.voiceMatch`). A song goes on with its album, an artist's songs are shuffled, and "something" plays a random album or playlist. An app that iOS had to start waits a few seconds for its songs. The Play Something shortcut does the same as "something" in Shortcuts and on the Action button.

One finger rubbed quickly back and forth on a diagonal, the way that a thumb moves when one hand holds the phone, plays a random album or playlist from its start. It works on the backdrop of Now Playing, on the vinyl cabinet and on the grid of the iPhone and the iPad, and on the Siri Remote's touch surface in the TV's library and on the record of its Now Playing. `ScratchCounter` counts four strokes in a row without a lift, each long enough, on a slope of 15 to 75 degrees and at most 0.16 seconds after the turn before it, and `ScratchRecognizer` watches the touch from the window beside every other gesture. When it recognizes a scratch, it cancels the swipe under way and the button under the finger. On the iPhone and the iPad, only touches that start on a view with `scratchZone()` or `scratchBackdrop()` count, so rubbing the waveform or a slider never starts another album. The backdrop goes on past the disc to the sides of the screen, the rail or an open card on an iPad, and leaves out the last 24 points along each side of the screen, where a swipe turns the page. On the backdrop, the disc, the names of the song and the key buttons are marked with `scratchHole()` and keep their touches, so a rub that isn't quite a scratch never skips a song, and nothing happens under a sheet or while the microphone records. Hidden albums, recordings and the album that plays are never picked. Scratch to shuffle in the iPhone's Settings turns it off there.

### Blends

A blend plays a queue of 30 songs that match it, a new one each time that it is played, shuffled or scratched. The code, the saved lists and the web API call it a preset, which was its first name. Eight parts make it work:

- **Measures:** `SongListener` listens to a song once. It takes the danceability, the notes per second, the brightness and the loudness from Essentia, 303 confidences from Apple's sound classifier, and a fingerprint of 384 numbers from PupuJEPA Small, which `Scripts/traits-model/convert.py` converts to Core ML. `SongSound` packs all of it in about 1 KB of text, and Analyze writes it to the song's tags. The tag never holds a place within a library, since that place changes with every song that is added.
- **Traits:** `SoundLibrary` turns the measures into energy, happiness, danceability, tempo, instruments and the like. Each trait is a place from 0 to 1 among the measured songs of the library.
- **Matches:** `PresetMixer` compares songs with the ranges of a blend and with the fingerprints of its example songs. The blends that come with Muskey have ranges and no examples, and songs added to one move its ranges. A blend also keeps the instruments that somebody set by hand, from 0 to 1.5. An instrument at 0 keeps every song with it out of the queue, and one above 1 prefers the songs with a lot of it. When two are raised, a song with either of them is as good as a song with both.
- **Artists:** A queue has a few artists that belong together, with up to 7 songs each, the way that somebody puts a playlist together. `PresetMixer.cast` draws the first artist from the ones whose songs match, and then adds others that sound like all of the artists picked so far, by the mean of the fingerprints of their songs. For the artists it picks, the queue may also take songs that match less well than the best ones. Songs of the last queue and songs played lately are drawn less often, so the next queue starts from other artists.
- **Related artists:** The sound alone can put a rapper next to a pop band. With Noiseblend integration on, `ArtistTiesStore` asks Noiseblend's `/api/v1/artists/ties` which of the library's artists belong together, from the genres that they are filed under and the playlists that they share, and keeps the answer for a month in `artist-ties.json`. Two artists that Noiseblend knows and doesn't relate meet less often in a queue. Its genres are broad, so a rock band with many pop listeners still counts as related to pop acts. An artist that it doesn't know goes by the sound. The Apple TV gets the Mac's answer from `GET /api/presets/ties`.
- **Names:** Neither the sound nor the genres tell every artist apart. With a Gemini key as the language model and Blend matching on, `NameMatcher` asks Gemini Decision 2 which of the songs that match a blend would be kept in it. The question has the name of the blend, the titles and artists of the songs that were added, liked and excluded, and one line for each of up to a few hundred songs. It has no measures of the sound, because Gemini chose worse with them: they repeat what the songs were already picked by. `NameMatches` keeps the answers in `name-matches.json` under `SongSound.id`, which is the same on every device, and `PresetMixer.pool` moves a song up or down by one standard deviation at most. A blend is asked about in the background, 20 seconds after it changed and at most every five minutes, and a blend with nothing but a name never is. A queue never waits for an answer. The Mac's answers go to the iPhones, iPads and Apple TVs with `GET /api/presets/names`, where `asks` says that the Mac asks, so they don't.
- **Taste:** The likes and the exclusions of a blend also say which traits matter in it (`PresetMixer.taste`), such as Happiness once several sad songs were excluded. The songs that were judged are compared with the ones that the blend picks anyway. A blend that asks for synthesizers plays many of them, so many of its excluded songs have them too, and that says nothing. Several songs by one artist count as one, the songs that were judged alike have to agree, and a difference has to be well over what chance gives. What the example songs have a lot of is never held against a song.
- **Verdicts:** Like, Dislike and Exclude keep what somebody said about a song in one blend (`SongPreset.Verdict`). An excluded song never plays in that blend again, and neither does another file of the same song, which its fingerprint gives away. The songs that sound like the excluded ones lose some of their score (`PresetMixer.lessons`): every excluded song, liked song, example and good match votes, and a vote counts more for a song that sounds more like it. A liked song is drawn more often, and so are the other songs of its artist. One excluded song says nothing about its artist, and from the second one on, the artist plays less (`PresetMixer.favour`). Likes never change the ranges of a blend, because the liked songs are ones that it picked already.

Every verdict has its own time, and `SongPresetList.merge` compares them song by song, apart from the rest of the blend. So a like on one device and an exclusion on another both stay, and an editor that was open meanwhile doesn't undo them when it saves. Dislike excludes the song, goes on to the next one and makes the rest of the queue again. Previous goes back to the song, where a second press on Dislike takes the exclusion back. In the state of `GET /api/state`, `judges` says that Like and Dislike work for the song that plays, and `verdict` is `liked` or `excluded`. The web remote sends `POST /api/presets/judge` with `{"verdict": "liked"}` or `{"verdict": "excluded"}`, which takes the same verdict back when it was given before.

The amount of an instrument in a song says how much of the song it plays in and how loud it is there, from 0 to 1. A Mac with the separation model measures it during Analyze (`StemSampler`): it cuts 12 pieces of 1.5 seconds from the whole song, joins them into 4 windows of the model, and adds up the energy of each stem from the masks, without turning the stems back into sound. That takes a fraction of the time that a separation takes, and the amounts come close to the ones of the whole song. They are kept in the song's tag as `stems`. For every other song, and on a device that has no such measure, `SoundHeads` estimates the amounts from the rest of the tag. It was fitted to songs whose stems were measured. Apple's classifier then tells apart what one stem holds: the acoustic and the electric guitar, rap and singing, synthesizers and strings. Analyze new songs only adds the instruments to songs that were measured before once somebody has started Analyze library with the separation model, because that writes to every file.

`SmartShuffle` plans the order of a blend's queue and of every shuffled list as a DJ plans a set. Each step from one song to the next has a cost. It counts the distance of the two keys on the Camelot wheel, the gap between the tempos (where half or double the tempo keeps the beat), the jumps in energy, danceability, happiness, note density and acoustic sound, the instruments that only one of the two songs has, and how alike they sound. A value that a song doesn't have costs as much as chance would. The first order is drawn song by song, and then thousands of small changes to the whole order lower its cost, such as turning a part around or moving a song. For a blend, songs are also swapped for other songs of the same artists that fit between their neighbours better. Chance is part of every cost, so two shuffles of the same songs differ. On the iPhone, the key and the tempo are the ones that a song plays in, with its remembered shift and speed.

A cover has the grooves of a record on a colour (`PresetCover`), both drawn from how the blend sounds. New cover puts a painted picture under them (`PresetPainter`), with the Gemini key of Settings > Library > Language model. The prompt has the blend's name, its energy, mood, note density and instruments as things that can be seen, and one tradition of record sleeves (`RecordSleeve`), from modern jazz photographs of about 1960 to bedroom pop collages, with its own medium, subjects, layout and colours. How the music sounds only rules out the traditions that would be wrong, and the rest are drawn almost evenly. Two blends never share one, and they seldom share a medium or a family of colours. The prompt leaves out the songs and their artists. The ideas and traditions of the last covers are kept with the blend, so the next one is different. The tint, the shade behind the name and the ink of the grooves are taken from the picture. The blend holds the hash of its picture, and the JPEG is a file (`PresetArt`) that the devices exchange with the Mac through `/api/presets/art`. A device without a key, and the App Store version, ask the Mac to paint with `POST /api/presets/paint`. Muskey asks Gemini only when somebody presses New cover, since each picture costs a few cents.

`LibraryAnalyzer` measures the whole library on the Mac, then the songs that come later. When several Macs share a synced folder, the one named in the file `.muskey/analyzer` there writes the tags. An iPhone with a sync Mac doesn't write its measures to the tags, because two devices that change the same file leave two copies of it after a sync.

On the Mac, the Blends tab of the library (`PresetGrid`) shows the blends as the covers that `PresetCover` draws, and a click on one plays a new queue. `PresetSheet` makes and edits a blend in a sheet over the library, in the same kind of panel as `TagSheet`. Its instruments are the circles of the HUD, with the same click, Option-click and scroll, and the iPhone's blend screen has the circles of its player (`InstrumentSlide`). In a list, `CircleTouch` leaves a quick swipe that starts on a circle to the list, which scrolls. They show what the examples have in common until somebody sets one. A song without measures waits there until it is measured alone, and its measures stay on this Mac when another Mac writes the tags of the synced folder. `LibraryPresets` leaves the songs of the hidden albums out of the songs that blends pick from, but they can still be examples.

### Search

Jump to on the Mac and in the web remote, and Search on the iPhone and iPad, rank names with `JumpSearch`. The words about the sound of a song are read by `SoundQuery`: instruments ("piano", "no vocals", "only guitar"), how a song feels ("energetic", "not danceable", "slow"), a tempo ("120 bpm", "under 90 bpm", "100-110 bpm") and a key ("A minor", "F#m", "8A"). Every term has to fit, and the other words have to be in the names of the song, so "june harlow piano" lists the songs of June Harlow with a piano.

- The amounts, the places and the tempo are the ones that the blends use, read at the time of the search. Songs without measures are only found by their names.
- Songs that have the words in their names come first, then the ones that sound like that, the best fit first. Names with only a part of a word or a typo come last. A query that says nothing about the sound finds the same as before.
- Letters that start many names are read with care. A key without "minor" or "key" needs its capital letter, such as "Am", and then its songs come before the names.
- On the iPhone, a song is in the key that its row shows, with the shift that it plays with.
- Siri looks for names only.

### Hotkey

The hotkey is registered with Carbon's `RegisterEventHotKey`, which works without the Accessibility permission.

### Keys from Noiseblend

With **Noiseblend integration** turned on in Settings, Muskey asks [Noiseblend](https://www.noiseblend.com) for the key of a song that it hasn't heard before. Muskey sends the title, artist, album and length of the song, and Noiseblend answers with the key and the tempo that Spotify lists for it.

Muskey asks once for each song. The listen still runs, and when the listen finds another key, Muskey uses that key.

The setting is off by default, for people who want every key found on their own Mac.

### Tempo

At the end of a listen, Muskey finds the tempo of what it heard with Essentia's RhythmExtractor2013, and shows it in a pill under the key, as in `124 BPM`. The tempo is remembered with the key of the song.

Spotify measures the tempo over the whole song, while a listen hears 10 to 30 seconds of it. Essentia often counts the eighth notes of a slow song as its beats, and Spotify often does the same, so neither octave can be trusted. `PerceivedTempo` chooses the octave that people tap along to: the tempo, its half or its double, never slower than 58 BPM. It reads the whole song when Analyze has a file, and the listen otherwise. When Noiseblend knows the tempo of the song, and the listen found the same tempo or half, double, a third or three times of it, the pill shows Spotify's tempo moved to that octave.

Tempos that were stored before this choice are judged again once, in the background: the library's tags and the iPhone's `Analysis.json` keep a `tempoChecked` version, and the remembered tempos keep theirs in the defaults key `rememberedTempoCheck`. Raising those versions runs the check again. The command `Muskey --perceived-tempo <files>` prints the choice for each file.

A song that plays in Muskey Player can be played slower or faster. The keys `[` and `]` (or the keycaps at the ends of the tempo pill) change its speed by 5 %, from 50 % to 150 %, and `=` (or the pill of the speed) plays it at 100 % again. A scroll over the tempo pill changes the speed by 1 % for every 6 points that the fingers move, up for faster. Muskey Player changes the speed with AVPlayer's varispeed, which changes the pitch with it, and Muskey's pitch change moves the pitch back by `−12 × log2(speed)` semitones, on top of any key change. The tempo pill shows the tempo at the speed that the song plays.

The pitch change hears every app, so the correction applies only while macOS shows Muskey Player as the app that plays. The stems and the lyrics delay play the song seconds after the tap heard it, and after a step back they play some of it again, so the shifter keeps each correction with the frame of the captured song that it starts at (`ps_set_correction`, eight changes kept). The voices get the correction of the part that they are fed: the newest one for the song as it plays, and the one of the frame that the stems or the delay play otherwise, asked for as a step back starts to fade or spin so that the new voice is ready when the stems come in. A correction applied at once played the song at its old speed up to 25 % too high, for as long as the stems were behind. The self-test `tempo correction` checks it with the lyrics delay and with stems that start after the change. A listen during a speed change reads the audio at the tap's rate divided by the speed, which finds the key and the tempo of the song at 100 %. The lyrics aren't timed by ear while the speed isn't 100 %.

### Slowing down songs from other players

A song from another player, such as Music or Spotify, can be slowed down to 50 % with the same keys, pills and scroll, but it can't be sped up. The player keeps playing at its own speed, so Muskey's pitch change keeps the player's audio in a backlog of 80 seconds and plays it back slower. It reads the backlog the way a record played slower sounds, with a windowed-sinc resampler, which lowers the pitch too, and the same correction as for Muskey Player moves the pitch back. Everything after it (the stems, the lyrics delay, the pauses and the key change) hears the slowed song as if a player played it.

While the output plays slower, it gets further and further behind the player, so Muskey keeps the two in step:

1. When the output is 30 seconds behind, Muskey moves the player back to 6 seconds ahead of the moment that is heard. Muskey then looks for the old audio that the output is about to play in the audio that the player plays again, by correlation, first at an eighth of the rate and then at the full rate within 50 ms of the best match. When the output reaches that moment, it steps over to the same moment in the new audio with a 5 ms crossfade, so nothing is heard twice.
2. Players skip a moment of the song when they play again after a pause (Music skips about 160 ms), so after a pause Muskey moves the player back 2 seconds and steps over the audio played again in the same way.
3. A song that the player starts after the one that is heard plays once the output reaches it, and the HUD, the key, the lyrics and the time on the record stay with the song that is heard until then. A song that the player skips to, and a move made in the player, are heard at once.
4. The seek keys and karaoke's start move the player and jump the output to the move.
5. Back at 100 %, Muskey moves the player to 3.5 seconds ahead of the output, steps over to it, and plays 5 % faster until the output has caught up. Then the output plays the player's audio as it comes again.

The first move in a player that hasn't moved a song for Muskey yet comes once the output is 8 seconds behind. When the audio after a move isn't found twice in a row, the slowing stops and the song plays at 100 %. A save from another player records the song at 100 % and slows it down in the file, and the slowing comes back after the save.

### Lyrics

While the lyrics show, Muskey looks the song up once, on these services at the same time:

- [LRCLIB](https://lrclib.net), with the title, artist, album and length of the song
- [lrc.red](https://lrc.red) and [NetEase Cloud Music](https://music.163.com), with the artist and the title
- the [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db), for word-timed lyrics, once NetEase gives its number for the song

Synced lyrics of the version that plays come first: the same title, the same first artist and a length within two seconds. LRCLIB's lyrics are used as soon as they come, and the lyrics of another service wait a moment for a service that comes before it. The name of the service shows under the lyrics, with a link to it.

When no service has that version, Muskey takes the synced lyrics of the version with the closest length, such as the album version of a music video with an intro. Muskey then listens to the song, and the lines move to where it hears them sung.

### Stems

Muskey separates the song into six stems with [BS-RoFormer](https://arxiv.org/abs/2309.02612). It uses the BS-Roformer-SW checkpoint, converted to Core ML and run on the GPU.

Muskey separates the song in windows of 4.5 seconds that overlap by a second, and crossfades the windows. It plays the mix of the stems that are on, with the same pitch change as the song.

The first window is separated a few seconds after a stem is muted. Until then the song plays as it is, and then Muskey steps back to the moment of the mute, with a backspin or a fade (**Rewind effect** in Settings). Karaoke counts down to that step back. With **Start song from beginning** (in the Karaoke section of Settings > Lyrics), the player first moves the song to its start, and Muskey then steps back to the start of the song.

The Winds stem comes from a second model: the woodwind and brass heads of [MVSep](https://mvsep.com)'s 53-stem BS-RoFormer. Muskey runs it on the same windows, and takes the winds that it finds out of the Other stem.

Muskey downloads both models from lowtechguys.com into `~/Library/Application Support/Muskey/Models`. The commands `make stems-model` and `make winds-model` make them from the checkpoints.

#### Stems from the cache

The first time that the stems are used on a song that Muskey Player plays, Muskey also separates the whole song in the background and keeps its stems in `~/Library/Caches/Muskey/Stems`. The stems are kept as 16-bit samples, about 1.2 MB for each second of the song, and the folder keeps up to 2 GB, the songs played longest ago going first. While the stems also play live, the separation of the whole song waits as long as each window took, so that the live stems keep up.

From then on, the stems of that song come from the cache. Muskey finds where the song is in the cache by correlation: it compares the last 100 ms that the tap heard with the song as the cache has it, read at the speed that Muskey Player plays it, around the place that Muskey Player reports. The stems are then written a second ahead of the song, lined up with what the tap hears, and they take over at once with a short crossfade, with no step back and no countdown. Every half second, Muskey checks that the song is still where it expects, and follows a change of speed or a gap in the tap with a 10 ms crossfade.

A seek, karaoke's start over and a move during a pause are silent until the stems of the new place are written and play. The first of these moves after the cache is ready, while the stems are still separated as the song plays, starts the stems over from the cache. When the song can't be found where the cache has it for 3 seconds, the stems are separated as the song plays again.

Muskey Player tells Muskey of every move of its song, including the ones from Control Center's scrubber and from Previous, which starts the song over. Now Playing reports some of these moves seconds later, and the stems would look for the song in the wrong place until then.

### Notes

Muskey turns one stem of a song into notes with the transcriber of [Dettato](https://kobi.music/research/dettato) (Apache-2.0). Its network is converted to Core ML and cut at its three GRUs into four models, because Core ML runs those GRUs much slower than Accelerate does. The GRUs run with Accelerate between the four models. The spectrogram before the network and the peak picking after it are ported from Dettato's Python.

The network hears 8 seconds at 16 kHz at a time, and a window starts every 2 seconds. Each 20 ms frame of the song gets the mean of the windows over it, weighted by a Hann taper. Notes are then picked from the onset, frame and offset maps of two voices on each of the 88 keys.

Muskey downloads the model (33 MB) from lowtechguys.com into `~/Library/Application Support/Muskey/Models/Dettato`. The command `make dettato-model` makes it from Dettato's weights. Dettato's drum transcriber isn't part of Muskey, so the Drums stem has no notes.

**T** over the HUD shows the stems in place of the key column, for a song that plays in Muskey Player. Return separates the whole song into stems if the cache doesn't have them yet, transcribes the picked stem, and opens the notes window. The notes of each song and stem are kept in `~/Library/Caches/Muskey/Notes`, so they open at once the next time.

The notes are placed on the beats that Essentia finds in the song, which also place the chords over the lyrics. The iPhone and iPad find the chords over their lyrics in the song file in the same way, and keep them with the beats of the notes screen (`NotesGridStore`), so each song is read once. The Chords pill in the row of the lyrics hides or shows the chords for every song, and the capo beside it is the one that the notes screen keeps for the song. Dettato finds no metre and no downbeat, so every bar has four beats and the first beat starts the first bar. Each note is rounded to a sixteenth. Bass and guitar get a string and a fret on the lowest frets that keep the hand near one place, and the notes of a chord go on separate strings within reach of one hand, and their staff is written an octave above where they sound, as is usual for both.

The window holds the notes still, as pages of tab, sheet music or a piano roll, and a line moves through them as the song plays. The page is split into a top half and a bottom half: once the line reaches the bottom half, the top half turns to the next page, and the bottom half turns once the line reaches the top again. A click on the notes moves the song to that beat, and a drag across them sets the region loop. The notes follow the pitch change, and ← → in the window changes it. The window takes the shape of a portrait page when it is taller than wide, and of a landscape page otherwise, and its page button switches between the two.

### Whisper

Muskey uses [whisper.cpp](https://github.com/ggml-org/whisper.cpp) with the large-v3-turbo model on the GPU, or a server with a `POST /v1/audio/transcriptions` endpoint. Muskey sends one phrase of the vocals at a time, cut at the pauses in the singing.

A server receives the audio of the song. Use only a server that you trust.

### Timing lyrics by ear

Muskey transcribes the song on the Mac with Apple's speech model, through the Speech framework's `SpeechTranscriber`. macOS downloads the model from Apple the first time.

Some languages work only with `DictationTranscriber`. For those, Muskey times the lyrics with Whisper when it is set up in Settings, and with `DictationTranscriber` when it isn't.

When Whisper fails on three clips in a row, Muskey times the rest of the lyrics with Apple's model. Lyrics that Whisper was writing show a Retry button instead.

The lyrics of a song that Muskey Player plays are timed and written from its file (`SongFileTap`), and Muskey doesn't ask for System Audio Recording. The file is read up to 30 seconds ahead of the place that plays, as fast as the separation of the vocals takes it, so the lines are known before they are sung, at any tempo. The song isn't held back 30 seconds for Whisper, as another app's song is. A seek to a part that wasn't read yet moves the reading there.

Muskey matches the heard words to the lyrics in order, so a chorus that repeats is matched to the right verse. The heard words and the lyrics added by hand are kept in `~/Library/Application Support/Muskey/lyrics.json`.

### Timing lyrics from the vocals of the whole song

For a song that Muskey Player plays, Muskey can time the lyrics before they are sung. It needs the lyrics timing model from Settings > Instruments and vocals, and the stems of the whole song in the cache.

The model is the second version of Meta's [omniASR CTC model](https://github.com/facebookresearch/omnilingual-asr) of 300 million weights (Apache-2.0), converted to Core ML. It reads the vocals 30 seconds at a time and gives, for every 20 ms, how likely each character is. It writes the characters of over 1600 languages, so Muskey doesn't need a dictionary or the language of the lyrics.

Muskey lays the letters of the lyrics over those frames in order, along the path that the model finds most likely. A line that nobody sings can be left out, at a price for each of its letters. The lyrics are fitted twice, with a high and a lower price, and a line counts as found when both fits start it within 0.3 seconds of each other.

- Lyrics without times take the fit's time for every line that it found, when it found at least one line in five. The other lines are still timed by ear, and a heard line counts only when it falls between the found lines around it. Muskey stops listening when the fit found nine lines in ten. It separates the stems of the whole song for the fit when the cache doesn't have them, and times every line by ear until the fit is done.
- Lyrics with times are only checked for an offset. Muskey separates the stems of the whole song for the check when the cache doesn't have them. When the fit found at least half of the lines, and those agree that the lyrics are off as a whole by 0.8 seconds or more, the **Fix timing** pill beside the source of the lyrics turns honey amber with that offset. The lines move by it only after a click on the pill, and a second click restores their own times. Below 0.8 seconds, the fit can't tell an offset from the habit of starting a line a few tenths of a second before its first word.
- A click on **Fix timing** before the check is done shows the separation and the fit as they go, and moves the lines as soon as the offset is found. The pill then reads On time when the times were right, and No fix found when the fit found too few lines or lines that are off by different amounts.
- With the pointer over the pill, it shows the shift of the lines between two arrows, and each arrow moves the lines by half a second. That works for every song with lyrics with times, whether a check runs or not. An ✕ in the pill's corner removes what was saved for the song, and Settings > Lyrics > Saved timings removes it for every song.
- The checks that start without a click follow Settings > Lyrics > Timing detection conditions: always, not in Low Power Mode (the default), or only on the power adapter. A click on **Fix timing** checks in every case.

The times of the fit, the offset and the shift of the lines are kept in `lyrics.json`, apart for each file or player and for each text of the lyrics, so the next play has them from the start. The same song in another file or from another player keeps its own, since its audio can start earlier or later.

### Timing the lyrics of songs from other apps

Muskey can't read a song from Spotify, Music or a browser ahead, so it fits the lyrics onto the vocals of the part that has played. It needs the lyrics timing model and the model that separates the stems, and Settings > Lyrics > Run lyrics timing detection when live listening turned on (the default). The vocals come from the live separation, a few seconds behind the song, and Muskey keeps them in memory while the lyrics show.

- **Lyrics with times** are checked once for each song and player. Muskey hears the vocals without transcribing them. After 30 seconds, once 8 lines were sung, it fits the lines whose times are near the part that it heard. When the found lines agree that the lyrics are off as a whole by 0.8 seconds or more, the **Fix timing** pill turns honey amber with that offset, as it does for a song in Muskey Player, and the lines move only after a click on it. An offset also needs 8 found lines, and the earlier half and the later half of them within a quarter of a second of each other. When the found lines agree that the times hold, the pill reads On time. When they don't agree, Muskey checks again after 25 more seconds and 6 more lines, four times at most, and then the pill shows that no fix was found. Muskey stops hearing the song as soon as it has an answer. Until then the pill reads Timing, and its arrows still move the lines, since a click can't start this check.
- **Lyrics without times** are heard and timed by ear as before. When the play ends, Muskey fits the lyrics onto everything it heard in that play, and keeps the found lines when the fit found at least one line in five. In the next play those lines take the fit's time from the start, and the heard words time the other lines. Muskey doesn't fit while the song plays: the heard words come seconds before a fit of the same part could, so the fit wouldn't change which line is highlighted.

A part of a song can start and end at any line, and a chorus that repeats fits it in more than one place. Three things keep a part in its place:

- The fit knows where each line is expected: at its time, for lyrics with times, and otherwise where the heard words and the estimate have it. Starting or ending far from there costs a little for each second.
- A part that starts with the song holds the first line of the lyrics, and a part that ends with the song holds the last line.
- For lyrics without times, in a part that doesn't start with the song, a line found more than 3 seconds from where a heard word has it is left out. Nothing of the part is used when fewer than 3 of its lines are near their heard words, or when more lines are far from them than near them.

Muskey keeps the result of a fit in `lyrics.json` for the song, the lyrics and the player: the offset of lyrics with times, or the found lines with the parts of the song that were fitted. The next play of the song in that player starts with them. A play is fitted when it heard at least 45 seconds of the song that no earlier play had fitted.

The model is loaded for each fit and unloaded after it, and one fit runs at a time. A song that is slowed down isn't fitted, since Muskey plays it behind the player.

Muskey downloads the model (289 MB) from lowtechguys.com into `~/Library/Application Support/Muskey/Models/Aligner`. The command `make aligner-model` makes it from Meta's weights and checks it against PyTorch on the CPU, the GPU and the Neural Engine. Muskey runs it on the GPU, where it stays the closest to the original. A model that an earlier version of Muskey installed keeps working, and Settings offers Update for it, which downloads the current model and replaces it. Each install writes the name of the file it came from into `source.txt` next to the model, so an install without that file, or with another name in it, counts as an earlier one.

### Saving songs

**Save Song** writes the song with its changes to a file: the key, the tempo, and the stems with their volumes. It is in the menu bar menu, in the File menu, on the HUD, and on `⌘S` over the HUD, and it shows only while something is changed. The changes are taken at the press, so a change made while the save panel is open doesn't go in the file.

A song in Muskey Player is rendered from its file, faster than it plays:

1. The stems are separated from the whole song with the model of the live stems, and mixed by their levels. While the stems also play live, this separation waits as long as each window took, so that the live stems keep up. A song whose stems are in the cache is mixed from there.
2. [Rubber Band](https://breakfastquay.com/rubberband/)'s R3 engine changes the tempo and the key in its offline mode, which reads the whole song first. Muskey Player's speed changes the pitch too, which the live output undoes with an extra shift. A file at that speed needs only the time stretch.
3. The limiter of the live output holds the peaks under −1 dBFS.
4. M4A is AAC at 256 kbit/s, WAV is 16-bit, and MP3 is 320 kbit/s from [LAME](https://lame.sourceforge.io), with the LAME tag that tells players how much padding the encoder added.

A song from another player is recorded first, as it plays from its start to its end:

1. When Muskey doesn't know yet which move the player takes (see Now Playing), it moves the playing song to its start and checks it, since a paused player reports no time to check against.
2. The player pauses, a process tap starts recording, the song moves to its start, and the player plays it.
3. The tap hears the processes of the player and of its helpers, which Core Audio lists by bundle ID, so other sounds stay out of the recording. When Core Audio lists none, the tap hears every app but Muskey, and the save panel says that other sounds are recorded too.
4. The recording starts at the first sound and ends at the song's length. A pause, a seek or another song stops the save, with Retry in the pill.
5. The recording is kept in memory, 15 minutes at most, and goes away once the song is rendered from it as a file in Muskey Player would be. The original song is never written to a file.

Muskey writes the song to a temporary file, which replaces the chosen one once it is whole. The pill at the top right of the screen shows the progress, then the saved song with **Show in Finder**, or a red pill with **Retry**.

### Error reports

While **Send error reports** is on in Settings > General, Muskey sends its crashes, its uncaught exceptions and the hangs of its main thread that last longer than 30 seconds to [Sentry](https://sentry.io). It also sends one event the first time each version launches. A report carries an anonymous ID, a hash of the Mac's serial number, which Settings shows as Machine ID. The addresses of web requests stay out of the reports, since the lookups of lyrics and keys put song titles in them. Builds made with `make` send their events to a `dev` environment, without crashes or hangs.

`make build` keeps the dSYMs of the release in `build/dSYMs`, and `make upload` sends them to Sentry after a full release, so that the reports name Muskey's functions.

### Logs

Muskey writes its log to the unified log of macOS, under the subsystem `com.lowtechguys.Muskey`. Each line has a category named after the source file that wrote it, like `App`, `FilePlayer`, `LyricsSync` or `WebRemote`.

To follow the log while Muskey runs:

```sh
log stream --predicate 'subsystem == "com.lowtechguys.Muskey"' --level debug
```

To read the last 10 minutes of it:

```sh
log show --predicate 'subsystem == "com.lowtechguys.Muskey"' --info --debug --last 10m
```

Add `AND category == "SlowStream"` to the predicate to read a single file's lines. To see the lines in the terminal that runs `Muskey.app/Contents/MacOS/Muskey` with a flag for testing, set `OS_ACTIVITY_DT_MODE=YES` in its environment.

Each line has a level:

- **Debug** for lines that come often: the reports of every second or two, every request of the web remote, the timing of the stem windows, and the lines of `--log-keys` and the other flags for testing.
- **Info** for routine events, like a song that opens or the lyrics that show.
- **Notice** for changes that a bug report needs, like a song change, the key that a listen found, or the pitch change starting and stopping.
- **Error** for failures.

macOS writes the notice and error lines to disk, and keeps the debug and info lines in memory for a short while. There are three ways to have it keep them on disk as well:

- Builds made with `make` or `make install` keep them, through `OSLogPreferences` in their Info.plist.
- **Keep debug logs** in Settings > General keeps them for a chosen time, from 1 hour to Always. The first time, it asks for an administrator password and installs a LaunchDaemon, `/Library/LaunchDaemons/com.lowtechguys.Muskey.keep-debug-logs.plist`. The daemon runs `log config --subsystem com.lowtechguys.Muskey --mode level:debug,persist:debug`. It checks the time once a minute, and when the time is up, it resets the setting and removes itself. Its program is a root-owned copy of the `muskey` tool, which hands its arguments to `/bin/sh`, so that System Settings lists the daemon under Muskey.
- `muskey logs persist on` changes the same setting from a terminal through `sudo`, with no end time. `muskey logs persist off` puts it back, and `muskey logs persist status` prints it.

With `--log-keys`, each line of the app delegate ends with the host time in seconds (`@1234.567`, from `CACurrentMediaTime`), to line up a screen recording with the keys.

### Command line

The `muskey` tool lives in `Contents/Helpers`, and Settings > Remote links it into `~/.local/bin`. It reaches the app through a message port named `com.lowtechguys.Muskey.cli`, which only processes of the same user can open. Requests and answers are JSON, from `Shared/MuskeyIPC.swift`, which both are built with. When the port is missing, the tool opens Muskey in the background and waits up to 20 seconds for it.

- Without `-o`, a request plays its inputs in the HUD, or listens to the song that plays, and applies the changes once the song plays and its key is known.
- With `-o`, the app starts a job that writes into `~/Library/Caches/Muskey/CLI/<job>/`. Jobs run one at a time, with a stems separation of their own, so a job never takes over the separation of the song in the HUD. The tool asks how the job goes four times a second, prints its step, and moves the file into place. Ctrl-C stops the job.
- A job takes the key of the song from the HUD (a remembered key, a key heard since launch, or Noiseblend's), then from the notes kept for the song, and only then reads it from 30 seconds of the file. Notes that the notes window kept are cut to `--from` and `--to` without a new separation.
- A job needs an input, so the tool never records the song that another app plays.
- With `--add`, the app checks that every link is an album or a playlist, then starts an Add Album job for each one, the same as ⌘↩ in Open URL and `POST /api/album`. The jobs run one after another. The tool asks about each one with the `album` request, prints its step and then its folder, and exits with 1 when a song failed and 2 when a link can't be added. With `-o`, the tool makes the folder and the album goes there, checked only against the songs already in that folder. Ctrl-C stops the album: the songs that download finish, and nothing is written.

#### Spotify links

A Spotify link (`spotify:track:…` or `https://open.spotify.com/…/track/…`, and the same for albums, playlists, artists and episodes) is played by Spotify's AppleScript command `play track`, after Muskey opens Spotify when it isn't running. Muskey then listens to the song as the hotkey does and applies the changes. The first time, macOS shows a dialog to allow Muskey to control Spotify. Nobody may be at the Mac to click it, so the job fails at once with a message and the dialog stays on the Mac's screen.

A link sent by the tool over SSH (`SSH_CONNECTION` is set) mutes the Mac's sound output first: the device's mute, or its volume set to zero when it has no mute. The process tap still hears the song. The hotkey unmutes it, since it means that someone is at the Mac. The HUD closing doesn't, since nobody may be there to hear it. The web remote leaves the sound output to its **Output** control.

Spotify plays on the device that Spotify Connect has picked. When that is another device, the Mac plays nothing and Muskey doesn't find a key.

#### Links

`--link` copies the file into `~/Library/Caches/Muskey/Shared/<token>/`, where the token is 128 random bits, and prints `http://<address>:25471/l/<token>/<name>`, or `https://<MagicDNS name>:25471/…` while the Tailscale addresses serve HTTPS. The address is the one picked in Settings > Remote > Address. **Automatic** picks Tailscale's when it is up, or else the local network's, and so does a picked address that is gone for now.

The Address menu lists each private address with the name of its network (from System Settings > Network and > VPN), the DNS name that leads back to each one (Tailscale's MagicDNS name, or a router's), and the Mac's local hostname (`<name>.local`). A name is listed only when its forward lookup gives one of the Mac's addresses again.

The server in `WebServer.swift` listens on port 25471 of each private address of the Mac, and never on all of them: RFC 1918 and link-local IPv4, 100.64/10 on a tunnel interface only (on Wi-Fi it is a carrier's shared range), IPv6 unique-local, and 127.0.0.1. A request names only a token, so no path from the network reaches the disk. Files go out with byte ranges, which Safari needs to play audio. The links keep working after a restart, and the folder's date ends them after three days.

#### HTTPS on Tailscale

**HTTPS on Tailscale** in Settings > Remote serves the Tailscale addresses over HTTPS, which a page needs before Chrome offers to install it as an app and before it can run a service worker. The switch is off by default, and it shows only while Tailscale says that the tailnet issues certificates for this Mac. `TailscaleTLS.swift` asks Tailscale for the Mac's MagicDNS name and its Let's Encrypt certificate through the local API of the standalone app, or else through the CLI. The CLI runs with `TAILSCALE_BE_CLI=1`, because the App Store app's binary started by another app tries to reach the Tailscale app instead, and still exits with 0. openssl packs the chain and the key into a PKCS#12 archive, which is imported into memory only, never into a keychain. Once the certificate arrives, the Tailscale listeners start again with TLS, and the links and the pairing link for Tailscale carry `https://<MagicDNS name>:25471`. The Address menu then lists Tailscale once, as that name, and a pick of a Tailscale address gives that name too. Tailscale renews the certificate only when asked, so Muskey asks every 4 hours, and after a failure it tries again after a minute, then less often, up to every 10 minutes. The local network stays plain HTTP, since no public certificate can name a 192.168 address. A link printed before the switch changed stops working after it, and a device that paired at a Tailscale address pairs again at the name.

#### Web remote

While **Web remote** is on in Settings > Remote, the same server answers a page at `/` for paired devices. The pairing link (`/pair/<key>`, with 128 random bits) sets a cookie with `SameSite=Lax`, Settings shows the link as a QR code, and **Reset Link** makes a new key, which unpairs every device. Safari sends a Lax cookie after a QR code scan or a link from another app, and never with a request from another site. The cookie belongs to the host in the link, so a device pairs again after the address changes. The server also refuses a request when:

- its Host isn't one of the Mac's addresses, the DNS name picked in Settings (exactly that one) or the name that HTTPS is served for, which stops a web page elsewhere from reaching the remote through a DNS name that resolves to the Mac
- it changes something, and its Origin isn't the address of the remote, with `https://` when it arrived over TLS

The page (`Web/remote.html`, `remote.js` and `remote.css`) has the HUD's key row with both modes, tempo and instruments, drawn with the HUD's colours and with SF Symbols that the app renders as PNG masks (`/api/symbol/<name>`, from a fixed list). Under the title, Key down, the key and Key up work as on the iPhone: a press on Key down or Key up moves the key a semitone as the finger lands and a hold moves it an octave, a double tap on the key sets the song back to its key as the second finger lands, and a hold on the key turns Lock key on or off. The key's name stays in the middle of the circle, with the shift in a small badge on its top right edge, and the key turns red while Lock key is on. The row stays faint and a little smaller until a finger is on it, and fades back 3 seconds after the finger lifts. It asks for the HUD's state every 1.5 seconds: the song that plays, its position, its key, the change, the tempo and the muted instruments. A change to the song that plays is sent at once, as a play without an input. The buttons under the song send `/api/transport`, which plays, pauses and seeks the way Space, ← and → do over the HUD.

The Mac always plays. A tap on a song of Recents plays it there through `CLIService`, the way the tool does, and the song view shows the song that plays. The page lists Recents by an ID made from each song's URL, never by a path. The notes come from a write job in JSON, and `Web/sheet.js` draws them as the notes window does, with its line on the Mac's position.

The home view opens songs on the Mac in three more ways:

- A link of Spotify or of any site that yt-dlp reads is sent to `/api/open`. Its job follows the download in Muskey Player, so the phone shows its steps and its failure.
- A link pasted into the field is read first with `/api/link` (`LinkDetails.swift`), which answers with the song, or with a playlist or an album and its songs: titles, artists, lengths and covers. yt-dlp reads the pages of YouTube and other sites with `--dump-single-json --flat-playlist`, up to 200 songs and for at most 40 seconds. Spotify's songs come from the page of Spotify's embedded player (`open.spotify.com/embed/<kind>/<id>`), whose `__NEXT_DATA__` script lists up to 100 songs with their artists and lengths, with no account or key. Each Spotify song gets a YouTube search link (`youtube.com/results?search_query=<artist> <title>`), which yt-dlp downloads the first result of. Answers are kept for 15 minutes. The page loads the covers through `/api/linkcover`, which fetches only the covers that `/api/link` named, since the page may load pictures only from the Mac. The videos of a playlist that were taken down or made private are counted as unavailable, and their links come in `unavailableLinks`. A tap on the count of unavailable songs sends them to `/api/linkreasons`, which reads each one alone (the first 50, 8 at a time, for at most 20 seconds each) and groups them by the reason that the site gives in yt-dlp's error. On the iPhone without a Mac, the embedded yt-dlp reads them the same way. Play all sends the links of a list to `/api/open` as `links`, which Muskey Player plays one after the other; a Spotify list plays in Spotify.
- The iPhone app reads a link in its search bar the same way, and downloads a song with `/api/open` in `file` mode. A Spotify song's download is tagged with the title, artist, album and cover that Spotify gives it. Play all downloads the first song and plays it, and the iPhone downloads each next song while fewer than two of the list wait in the Queue.
- Muskey in the iPhone's Share sheet (the `MuskeyShare` extension) takes one web link, or text with a link in it, from Safari, YouTube, YouTube Music, Spotify or any other app. It keeps the link in the App Group `group.com.lowtechguys.Muskey` and opens `muskey://link?url=<the link>`, finding the application through the responder chain, since an extension can't use `UIApplication.shared`. The app turns to the songs face, closes its sheets and fills the search bar with the link, which is read as a paste is. When iOS doesn't open the app, the app takes the link from the App Group the next time it comes to the front, within a day. The app's scheme takes only `link`: a pairing link opened from another app is left alone, since any web page can open the scheme.
- A file from the phone is the body of `POST /api/upload`. The server checks the pairing and the origin on the headers alone, then writes the body straight into `~/Library/Caches/Muskey/Uploads/<token>/` as it arrives, up to 2 GB. Uploads are deleted after a week.
- `/api/folder` and `/api/files` read the songs in the folders that Settings > Remote names, from one walk off the main thread (`FolderIndex` in `WebFolders.swift`). The walk keeps each folder with its subfolders, its songs and a count of the songs inside it, so the Files screen browses folders the way the Files app does: `/api/folder?id=` gives a folder's subfolders and songs, sorted by name or by the date they were added, and at the top the 10 newest songs. `/api/files?q=` searches every name without case or accents. The walk leaves out the Music app's library, which would bring up a prompt for access, and stops at 100 000 songs. After a minute, the next request starts a new walk and gets the old index until that walk is done.

**Output** picks where the song is heard. With **Phone**, the page opens `/api/stream`, and the Mac mutes its sound output and keeps the pitch change running. (Without System Audio Recording, Muskey Player sends its songs itself, see above.) The pitch change copies its output into a ring (`ps_stream_*` in `pitch.cpp`), written on the audio thread without locks, and `WebStream` sends the frames to every listening phone every 20 ms, at the rate in the `X-Sample-Rate` header. A page that has WebCodecs' `AudioDecoder` asks for `/api/stream?format=aac`: `ADTSEncoder` encodes the frames into AAC-LC at 160 kbps with AudioToolbox, and each packet of 1024 frames is sent behind a 7-byte ADTS header, which the page uses to find the packets and decode them. That is about 70 MB an hour, and a pause costs about 5 kbps. Other browsers get 16-bit stereo PCM, about 1.5 Mbps, and so does a page whose decoder failed once. The encoder holds back about 60 ms of audio. The page plays the audio with Web Audio about a quarter of a second behind the Mac, so a change of key, tempo or instruments is heard on the phone as it is on the Mac. While the pitch change doesn't run, the stream carries silence at the same pace. A phone that falls 2 MB behind is sent away and connects again, and so is one that listens at another rate after the output device changed. Four seconds after the last phone leaves, the Mac's sound output is back as it was. For a player other than Muskey Player, the pitch change hears the whole Mac, so the phone hears every sound that the Mac plays.

The bar at the bottom draws the waveform from `/api/waveform`, the levels that the HUD keeps (50 a second, one byte each), and fetches it again when `wave` in the state changes. A tap or a slide on it seeks, with the playhead under the finger until it lifts. A hold of 400 ms and then a slide sets the region loop, and the A and B tabs move the ends (`/api/loop` with `set`, `move` or `press`, which works as R does). A tapped tab is picked, and the buttons beside play then move its end by 20 ms, again every 60 ms while the finger stays down; any release stops them, also one outside the button, and the page stops them after 15 seconds. The loop button works as R, and a long press on it loops the whole song. Save sits on the right of the title and shows only while the song has a change (a key, a tempo, an instrument turned off or a loop); it takes the loop once it has an end, and so does Transcribe, as write jobs with `from` and `to`. The output button on the right of the bar opens a menu with the Mac and this phone.

The page never zooms or selects text: the viewport sets `maximum-scale=1, user-scalable=no`, the CSS sets `touch-action: pan-x pan-y` on `html` and `user-select: none` on `body` (the fields still select), and the script cancels Safari's `gesturestart` and `gesturechange`. A hold on a control used to select the text around it, and iOS then kept the touch, so a nudge button never heard its release.

While the song view shows, the page asks for the state with `view=song`, and Muskey loads the stems model as it does for a pointer over the HUD, so a tap on an instrument doesn't wait for it. The position on the phone is the one that is heard, which runs behind the player while the stems play, as the lyrics do.

The page reports what goes wrong on the phone to `/api/log`, which writes it into Muskey's log as `remote page:` lines (at most 30 a minute), and every 10 seconds while it listens, the seconds of audio received, their peak level and how far ahead the phone plays.

#### Apple TV

Muskey for Apple TV plays the albums of a Mac without an iPhone, once an iPhone or iPad has shared that Mac with it. It also plays a song that an iPhone or iPad hands to it, from the Mac that has the song, and the iPhone stays its remote. The Output menu of the iPhone's Now Playing lists the Apple TVs that the current Mac is paired with (`GET /api/tv`), for a song of the Mac's folders and for a song of the iPhone's Muskey folder that the Mac lists too. The web remote has no TV in its Output menu, since a page can't reach a TV on the network.

When a TV is picked and isn't connected yet, the iPhone asks the Mac to open Muskey on it (`POST /api/tv/open`, through the Companion protocol), since no public API on an iPhone opens an app on a TV. While Muskey runs on the TV, it advertises `_muskey-tv._tcp` on the network. The iPhone looks for that service while the Mac opens the app, and gives up after 12 seconds with a red pill on Now Playing.

The iPhone and the TV send each other one JSON message on each line (`TVHandoff`):

- A play carries the Mac (its id, name, addresses, port, pairing key, and the address that the iPhone reached it at last), the Mac's id of the song with its tags, length and cover, and the moment and whether it plays. The TV keeps the Mac in its Keychain, asks the Mac's addresses for `/api/hello`, and downloads `/api/file` whole, with the pairing key in its header and the percentage on the status line. The last three songs stay in the TV's caches. The song plays through the iPhone's engine (`ios_engine.cpp` with Rubber Band, rendered by an AVAudioEngine), which the TV target compiles with `SongBuffer`, `StemsCacheFile` and `Stem`.
- Play, pause, seek and stop are sent from the iPhone to the TV. Stop is sent when the output moves back to the iPhone or the Mac, and the TV waits for an iPhone again.
- The changes of the song are sent from the iPhone after any of them changes, all at once: the key in semitones, the tempo, the region loop and the volume of each instrument, indexed by `Stem`. A play carries them too, from the song's memory on the iPhone. An instrument at another volume than 100% has the TV ask the song's Mac to separate it (`POST /api/separate`, then `/api/job/<id>`), and the TV downloads the stems packed as AAC (`?packed=aac`), unpacks them into the Caches and crosses over to them once they are there. The iPhone's Vocals button sends a retry after a separation failed.
- A report is sent from the TV to the iPhone every second and after each change: the song, whether it is heard, the position, whether it is loading, whether it ended, what failed, the changes that it plays, and how far the separation of the instruments got or whether it failed. The iPhone's player face reads it the same way as the state of a Mac that plays the song, and plays the next song when the report says that the song ended.
- The list is sent from the iPhone with each play and whenever it changes: the songs around the one that plays, and up to 200 songs after it with the Mac's ids (`TVHandoff.Following`). iOS stops Muskey soon after the iPhone locks, so the TV goes on with these songs when no iPhone is connected, or when a connected one hands over nothing within 3 seconds after the end of a song. This holds for albums, playlists, blends, artists and the Queue. The TV's reports then name the song that it went on to (`movedTo`) and the last play that it got (`turn`), and the iPhone's player takes that song when it is in front again (`TVOutput.follow`). A play that only follows a song that ended (`after`) is ignored by a TV that is further in the list by then.

On the TV, Now Playing is laid out as the iPhone's and iPad's player face, from the same views: the record in the middle with the cover as its label (`RecordDisc.swift`), the title and the artist under it (`SongNames.swift`), the two placed a little above the middle (`RaisedCenter.swift`), and the song's waveform along the bottom as the seek bar (`WaveBars.swift` and its shader in `Waveform.metal`). The record turns while the song is heard and keeps its angle through a pause. The TV asks the song's Mac for the waveform (`GET /api/waveform?song=<id>`), and works it out from the file once it is decoded when the Mac sends none. At a song change, the bars stay as they were until the new waveform comes, then morph into it over 0.7 seconds (`TVWaveMorph`), and they flatten when no waveform comes within 4 seconds. `TVBackdrop` fills the screen behind it. A play carries the song's original key (`MusicKey`) and BPM when the iPhone knows them, for `TVBackdrop` to read as `player.song?.key` and `player.song?.bpm`. `TVPlayer.levels` gives the backdrop the bass, the middle, the highs and the loudness of what is heard, each from 0 to 1, about 30 times a second while the song plays (`TVLevels.swift`). The audio thread copies every buffer that it renders into a ring of about 6 seconds, and the analysis reads the samples that are heard now, which on AirPlay speakers lag the render by the output latency. Each band is measured against the loudest it was lately, rises within a few hundredths of a second and falls over about a fifth of a second, and every value falls to 0 after a pause. The backdrop smooths the values again as its look needs. With `--mock-now-playing`, the TV plays a song named Night Ferry, made of chords, a bass line and drums, without an iPhone or a Mac, so the record turns and the levels move in the simulator. `--mock-now-playing=<path>` plays the audio file at that path instead. `--mock-cover=<path>` shows the image at that path as its cover. Now Playing shows from the start, also when the simulator remembers a Mac.

The backdrop behind the record is one of nine looks in `TVBackdrop.metal`, numbered 1 to 10 without a 7. Each is drawn into a drawable of 768 by 432 pixels that the screen scales up, since every look is blurry: about 330 000 pixels a frame instead of 8 million at 4K. One `TVBackdropRenderer` draws every song. A song with another look fades into it over 1.6 seconds in the shader, which draws both looks until the old one is gone, and the colours move to the new cover's. A new view for each look started from black with the fallback colours and no light, and the screen dimmed at each change. The shader that the TV shows (`backdropSmoothFragment`) eases every pixel toward its new colour through two stages of 0.12 seconds, kept in two `rgba16Float` textures, so no look can flash: light that changes 8 times a second keeps less than a thirtieth of its swing. The first frame, and every frame with Reduce Motion, starts from the look's colours instead of the stages: a new texture can hold NaN in some of its channels, which stayed in every later frame and left only the green of the looks on screen. Behind the enlarged lyrics, the same shader frosts the backdrop (`frost`, which the renderer eases in and out over half a second): each pixel takes in the eased colours around it from the frame before, so the look blurs a little more with every frame, and a grey veil over the picture on screen lowers its contrast. A system material over the live backdrop flickered while it faded. `backdropFragment` draws a frame with nothing smoothed, for measuring the looks. `TVBackdropLook` picks the look from the song's tempo and key: under 92 BPM Liquid colour, Silk or Aurora ribbon; up to 118 BPM Horizon, Waveform from the record, or Bass, mids and highs; faster, Ripples, Dot field or Glow strings. The key's place on the circle of fifths and major or minor choose one of the three, and a song without a key or a tempo gets one from its title. The looks move at the song's tempo over 100, between 0.75 and 1.3 times. `TVBackdropRenderer` reads `TVPlayer.levels` on every frame (never through SwiftUI). The looks take their light from `TVBackdropLevels`, two easing stages with a rise of 0.18 seconds and a fall of 0.35 each, so the light swells with the phrases of the music and doesn't flash with each note: read directly, the levels brightened most of the screen three to ten times a second with every pluck or strum, the most in quiet acoustic songs. The renderer also keeps 12.8 seconds of the levels, smoothed with a rise of 0.05 seconds and a fall of 0.25, for the looks that draw the waveform, and hands them to the shader with each frame's commands (256 entries of 4 bytes), so that the next frame's update never changes them while the GPU still draws. It takes its colours from the cover (`TVBackdropPalette`). The cover's pixels are clustered in OKLab, and the cluster that glows most gives the main hue: a cluster weighs its chroma squared over its lightness, and its area only by the square root, so a neon sign or a lamp on a tenth of the cover beats a big sky or a muted field. Two clusters start at the most glowing pixels, so a thin bright line keeps its own colour. The main hue stays as it is within 12° of the nearest of six moods (pink, sunset red, warm amber, forest green, dark blue and dark violet), and a hue further away is brought to 12° from it. A second hue sits within 35° of the main one, a deeper shade of the main colour follows, and a colour far from the main one only shows as an accent mixed halfway toward it, so a song's light stays in two or three hues. The shader gives the main colour and its neighbour most of each cycle and the accent a short stretch. A grey cover gets a muted tint of its warmth or coolness. Now Playing hands the backdrop the record's frame through `TVRecordFrame`, so the looks flow out of the record and around it. `--mock-backdrop=<number>` forces one look for screenshots. The song's cover lies under the light (`TVCoverBase`), bright, very blurred and with softened colours. A song without a cover, and `--cover-backdrop=none`, show the dark base. The whole cover is stretched to a picture of 96 by 96 pixels in OKLab, without the thin black bars that some covers have, and blurred in three strengths, which the shader picks between. A vivid colour weighs more than a grey one in the blur, and lightness and colour blur apart, so colours mix without turning grey or brown. Over a cover, the light has no colour of its own: it lights up the cover, and takes its tint from the cover's three most telling colours (`TVBackdropPalette.light`). The brightness of the room comes from the cover, so a white cover makes a bright room and a black one stays black. A colour that gets darker loses chroma, and a yellow turns a little toward amber, since a darker yellow of the same hue is olive (`atLightness`). One treatment of the cover doesn't suit every look, so `coverRoom` in the shader has one for each. The waveform is a window on a closer and clearer picture of the cover, the bands draw the cover out sideways into layers, Liquid colour lets it flow with blobs of its main colours, Silk bends it in the folds, Horizon stands it on the horizon with its reflection in the water below, the ripples bend it, each dot of the Dot field has the cover's colour at that place, and the ribbons and strings take the cover's main colours over a calm ground. Everything moves over half a minute and more. A new cover fades in over the one before for 1.2 seconds.

The record's label turns at half the iPhone's speed, and the other way through the loud parts of a song (`TVRecordMotion`, with the loud parts from `TVEnergyPlan`). Before a loud part, it winds a spring: it slows down from its even speed to a stop over a second and a half, never turning faster, and waits for the music. A loud part starts at the beat where the loudness steps up the most, near the moment where the song gets louder for a while. The spring is released a moment before that beat, so that the kick shows on the beat after the time that the release takes to show and the frame takes to reach the screen: the label snaps back the other way at about four times its even speed and slows to its even speed over one or two seconds, with no jump in its speed. The record is timed by the moment that is heard, which `TVEngine` works out from the output latency that the audio session reports, and it logs that latency with the kind of output whenever it changes. At a song change, the record that moves to the edge keeps the angle of its label (`TVPlayer.keepRecordAngle`), and the new song's record starts at rest from the angle that its record showed at the edge, reaching its even speed in about a second. A song that comes without a slide keeps the label's angle. The title, the artist line and the status line keep their room while they change or show nothing, so the record and the title never move at a song change, and the new song's key and tempo show in the row of controls without rolling digits. A song that the iPhone moves on to, beside the one that played in its list, slides in from its edge as after Next. While a song plays, the Apple TV's screensaver doesn't start.

While the iPhone shows the lyrics of the song that plays on the TV, it sends their lines to the TV (`TVHandoff.Lyrics`), again whenever they change, and lines with no words once it hides them. The lyrics take the record's place on the TV, in large lines that scroll with the song, with the iPhone's look (`LyricsLook.swift`): the line sung now in honey, and the others dimmer and softer the further they are from it. A play hides them until the iPhone sends the next song's lines. With `--mock-now-playing`, the flag `--mock-lyrics` shows made-up lyrics that scroll with the mock song.

The Siri Remote controls Now Playing without an iPhone. Its focus rests on the record, and moves down to a row of controls under the title (`TVControlStrip.swift`) and then to the waveform. The row has Previous song, Next song and Shuffle, then Lyrics, Vocals and Loop, then Key, Tempo and Instruments. Each control is the iPhone's, drawn twice as large from the same looks (`ControlFaces.swift`: `RoundGlyph`, `VocalsFace`, `LoopFace`, `KeyCircleFace`, `TempoValueFace`, `StemCircleFace`, `LockLabel` and the rest), and grows on a light plate with its name under it while it is focused (`TVControlStyle`). The clicks and the swipes on each part:

- Record: Play/Pause or a click in the middle plays or pauses, a click on the left or the right seeks 10 seconds back or forward, and a swipe to the left plays the next song and a swipe to the right the previous one, as a swipe on the iPhone's record does. The records of the songs before and after wait at the edges of the screen, smaller and out of focus from their far edge, as a camera's depth of field shows a farther plane (`TVDepthBlur.metal`), with their titles along the grooves from a little below the middle of the side that shows, up over the top, where the letters stand upright, to just past the edge of the screen, where the blur softens them, and their artist and album when they differ from the song that plays (`TVNeighbourDisc`). A swipe moves all three records and the titles under them, and the song whose record reaches the middle plays. The records slide as a weight on springs, frame by frame (`TVSlideMotion`): they have a place and a speed, and every change of what pulls them starts from both, so nothing jumps. The first part of a swipe, about a third of a record, moves them much less than the finger, and then they catch up with it. When the finger lifts, they keep their speed, and the stiff spring that brings a record to the middle, or back, takes hold over a tenth of a second, so a record that slowed down with the finger isn't pulled on all at once. The record arrives quickly and is damped enough that its overshoot can't be seen. While the records move fast, each of them smears sideways, as a camera with its shutter open for a 120th of a second would show it (`TVDepthBlur`, with `smear` from `TVSlideMotion.speed`), and a slow swipe stays sharp. Whether a swipe changes the song still depends on how far it went, or on how fast it was flicked at the end: the fastest speed of its last fifth of a second (`TVRemoteGestureView.flingSpeed`), since a thumb that flicks toward the edge of the small touch surface slows down there before it lifts. Next, Previous and the end of a song slide the records with a softer spring, as their record starts at rest (`TVPlayer.takeStep(from:)`), and any other song fades in. When another song plays, the motion counts from it, one record the other way, and until it does, Now Playing draws the records from the step that the player keeps (`TVPlayer.pendingStep(from:)`), so no frame shows them anywhere else. While an iPhone plays the songs, the iPhone sends up to 100 songs on each side of the one that plays with its queue message (`TVHandoff.Queue.songs`), and the records at the edges and the songs on the back of the record come from them. A song chosen on the back of the record is sent back to the iPhone (`TVHandoff.Message.pick`), which plays it in the same list, shuffled or not. `--mock-phone-list` sends a made-up list with `--mock-now-playing`. With that list, Next and Previous play the song after or before in it, as the iPhone would after `--mock-phone-delay` seconds (0.5 unless given). `--mock-swap=0.5` holds the records halfway, `--mock-swipe=left` swipes to the next song (`up` and `down` swipe where the focus is), with `--mock-swipe-shape=steady`, `slow`, `flick`, `stall`, `short`, `pause`, `back` or `full` for the way the finger moves and `--mock-swipe-repeat=2` for a second swipe a quarter of a second after the first, and `--mock-next` presses Next (`--mock-next=3` three times, 2 seconds apart). `--slide-log` prints the records' place and speed on every frame, and the place that each drawn frame uses. A swipe up turns the record over only when the record had the focus before the swipe started. A click or a swipe down moves to the row of controls. A swipe up turns the record over to the songs of the album or the list that plays, in the order that it plays (not while the lyrics show, and not for a single song).
- Songs on the back of the record: the album's title and artist are left out, since they show under the record, and their room holds more songs. a click up or down moves the highlight, and a held click keeps moving it. A click in the middle plays that song and turns the record back, and so do a swipe down and Back (Menu). Clicks to the side do nothing. The row of controls and the waveform take no focus while the songs show (`tvFocusLocked`), so no click or swipe also moves the focus. `--mock-focus=record --mock-tracks` turns the record over 2 seconds after launch, and `--mock-steps=down,down` then moves the highlight.
- Row of controls: a click on the left or the right moves along it, and a click in the middle acts. While Key or Tempo has the focus, the record and the waveform take no focus, so a click up or down only changes the value, and a swipe up or down moves the focus to the record or the waveform (`leaveRow(up:)`). Shuffle plays a smart-shuffled song of the album at once, as CarPlay's does, and lights for 3 seconds, then its glyph stays honey while the album plays shuffled. A hold or a double click on Shuffle puts the album's order back. Key moves the key a semitone up or down on a click up or down, and an octave on a hold, without moving the focus. It stops an octave from the song's key and shakes there (`TVKeyControl.swift`, which keeps the control in one piece so that it can move to another place). While a lock is on, its control in the row turns red with a stronger red edge: Key, Tempo and Instruments, as the key circle does on the iPhone. A click in the middle of Key, Tempo or Instruments opens its row in place of the row of controls, until Back (Menu) closes it.
- Key row: Key down, the key and Key up, as under the iPhone's title (a click steps a semitone and a hold an octave), and Lock key. A click on a changed key sets the song back to its key.
- Tempo row: the iPhone's Tempo capsule, with steps of 1% and 5% on each side of the BPM, and Lock tempo. A click up or down on the BPM steps it by 1%, a hold by 5%, and a swipe up or down slides it.
- Instruments row: the iPhone's instrument circles, then Play all instruments and Lock instruments once an instrument changed. A click in the middle mutes or plays an instrument, a click up or down changes its volume by 10%, a hold sets it to 100% or 0, and a swipe up or down slides it.
- Lyrics: while they show in the record's place, the focus that moves up to them from the row of controls enlarges them to most of the screen, with more lines at the same size that dim and blur half as fast. The backdrop behind them is frosted, the controls get smaller with the title and the artist in the middle of their row, and the waveform shrinks to a thin line without the times. The focus moving down to the waveform, Back (Menu), or turning the lyrics off brings the usual layout back. A swipe to the side on the lyrics doesn't change the song. `--mock-now-playing --mock-lyrics --mock-focus=record` shows them enlarged, and `--mock-wide=3` enlarges them and brings them back three times, 2 seconds apart.
- Waveform: the same clicks as on the record, and a swipe scrubs through the song and seeks there once the finger lifts. A swipe across the whole touch surface covers half of the song, from 30 seconds to 3 minutes.

The recognizers sit on the window (`TVRemote.swift`) and act only where `TVRemoteState.area` says that the focus needs them; everywhere else the focus engine handles the clicks and the swipes. Lyrics shows the iPhone's lyrics when the iPhone sends them, and otherwise asks the song's Mac (`GET /api/lyrics`), as the iPhone does; they stay shown for the next songs until Lyrics is picked again. Loop works as on the iPhone: a click starts the loop where the song is, the next one ends it, and the third clears it. The seek bar shows the loop's range between the times. Lock key, Lock tempo and Lock instruments carry the key, the tempo and the instruments over to the next song that the TV starts.

Every change on the TV reaches the iPhone in the next report: `Report.remoteChanges` counts the changes that the Siri Remote made, and when it grows, the iPhone's player takes `Report.changes` and `Report.locks` (`Player.adoptTV`). A change on the iPhone still wins, since the TV applies the changes that the iPhone sends. The iPhone sends `Message.queue` (whether there are songs before and after this one, and whether Shuffle can shuffle them) whenever it changes, and `Message.locks` when the TV's locks differ from its own. Next, Previous and Shuffle on the TV send `Message.request`, and the iPhone then sends the play of the next song as usual. Without an iPhone, the TV has no songs before or after the one that plays; the TV's library and its play queue are to take that over (`TVPlayer.nextSong()`, `previousSong(restart:)` and `shuffle()`). A Previous after the first 3 seconds starts the song over on the TV itself. Every field is optional, so an older iPhone or TV ignores them.

##### The library on the TV

The TV keeps the Mac of every play that an iPhone hands over (`TVMacs`, which the player and the library share) and shows the albums of the first one (`TVLibrary`). It reads `GET /api/library` with the pairing key in its header, and keeps the listing in its caches, so the albums show at launch before the Mac answers. The songs are grouped into albums by the iPhone's code (`AlbumGrouping`, `AlbumShelves`), in Smart order by default, drawn from the plays of each album on this TV. The covers come from `GET /api/albumcover` through the iPhone's `ArtworkStore`, which reads covers from a `CoverSources` (the iPhone's is `PhoneCoverSources`), and the shared views find the store through the `\.covers` environment value (`CoverSupply.swift`). Without a Mac, the TV shows "Waiting for a Mac".

The albums show in the iPhone's vinyl cabinet, laid out as a row across the screen (`TVFlow.swift`). The TV target compiles the iPhone's files for it: `SleeveFlowParts.swift` holds the layout, the motion model, the stage with the records, the caption and the shadows, and `SongsSleeve.swift` the sleeve. The back of the turned cover lists the tracks in rows sized for the TV (`TVCoverBack`).

The flow has the iPhone's two shelves. The albums of the top shelf stand before the first album, oldest first, and the albums of the bottom shelf after the last one, newest first, each behind a soft stop (`SleeveFlowModel.setLead(_:shelf:bottom:count:)`): a swipe stops on the first or the last album, and only a swipe that starts there goes on to the shelf. A shelf only changes where an album stands. Search, the artists, the blends and CarPlay have its songs, and only the draws of Smart and Random leave it out. A hidden album stands on no shelf, and search, the blends, CarPlay and the home screen's Top Shelf leave it out too. On the iPhone it is listed in Settings > Hidden, and on the Mac in the Hidden tab, and only those show it again.

The Mac keeps the shelves and the hidden albums for all of its devices (`ShelfMarks`, `GET` and `POST /api/shelves`). Each list has the last change of each album with its time, and a merge keeps the newer change. An album that two devices put on both shelves stands on the one it was put on last. Lists from a version without the bottom shelf have no `bottom`, which leaves the bottom shelf of the others as it is. A play on the TV carries the iPhone's lists too (`TVHandoff.Shelves`), for a TV that can't ask the Mac yet, and the TV keeps the last ones of each Mac (`TVMacs`). An album id is the same on every device, since all of them group the songs with `AlbumGrouping`. Songs, artists and folders that the iPhone hides stay in the TV's library, since a play carries only the hidden albums.

The Recordings box stands before the blends and the top shelf, as on the iPhone. The TV reads the Mac's recordings from `GET /api/recordings` (`RecordingShelf.list()`: the HUD's recordings and those that the iPhones synced into the Mac's folder, each with its id, name, date, length and file extension) and plays one from `GET /api/recordings/file?id=<id>`. While a recording plays, Now Playing leaves out Lyrics, Vocals and Instruments (`TVPlayer.playsRecording`), since a recording has no lyrics and the Mac separates no instruments from it. A Mac without those routes answers 404, and the TV then doesn't show the box. `TVLibrary` turns the recordings into an album with the id `RecordingsBox.flipID`, whose songs carry their day as the artist, so the rows of `TVCoverBack` show the day under each name. The flow draws the box from the iPhone's picture (`RecordingsBoxPicture`) as its first sleeve, and a click turns it over to the recordings as it turns a cover. Only the TV turns the box: `SleeveFlowStage` turns it when the turned id is `RecordingsBox.flipID`, which the iPhone never sets. The recordings are only played. The TV has no recording, notes, tags or session editing, and the recordings stay out of the Smart order's plays and the home screen's Top Shelf.

The blends stand between the Recordings box and the top shelf, Muskey's first and the newest at -1, and a click on one plays a new queue of 30 songs that match it. `TVPresets` keeps the Mac's list (`GET /api/presets`) and how its songs sound (`GET /api/sounds`) in the caches, and compares the listed songs that aren't hidden away from the main thread (`SoundLibrary`). The TV makes the queue itself, with the iPhone's `PresetMixer`. Shuffle makes another queue of the preset that plays, and so does a scratch, which plays the preset in front in the vinyl cabinet first. The TV doesn't make or edit presets. Like and Dislike stand in the control strip while the TV plays a preset, and the TV sends the merged list back with `POST /api/presets`. With `--mock-library`, `--mock-presets` makes up how the songs sound, so the presets show. `--mock-verdict=liked` or `=excluded` starts with that said about the song that plays, and `--mock-focus=like` or `=dislike` focuses that button.

The View row under the flow switches to the grid (Vinyl cabinet or Grid, kept in the defaults as `albumView`). The grid (`TVAlbumGrid.swift`) has the iPhone's sections (`SongsAlbumGroup.sections`), sleeves (`SongsSleeveTileFace` and `SongsRecordingsTileFace`) and headings (`SongsHeader(size:)`) in six columns, with the row of controls at its top. The sleeve that has the focus lifts and slides its record out. A click opens the album in the vinyl cabinet, turned over to its tracks, and turning it back shows the grid again with the focus on that album. Play/Pause on a sleeve plays its album.

The Siri Remote on the library (`TVFlowRemote.swift`):

- A swipe left or right riffles with momentum, and a click on the left or right steps one album. A flick carries on with the fastest speed of its last fifth of a second (`SleeveFlowMotion.release(at:fastest:)`), so a thumb that slows down at the edge of the touch surface still flicks.
- A turn of the finger around the clickpad's ring steps one album for every twelfth of a turn, through the Game Controller framework. The simulator has no clickpad, so this works on a real Siri Remote only.
- A swipe up or a click turns the front cover over to its tracks. The clicks up and down move through them, a click plays the highlighted track and the album after it, and a swipe down or Back turns the cover back.
- Back on the flow leaves the app. A click down reaches the order and the view under the flow, and a Now Playing button while a song is loaded.
- Back on a sleeve of the grid moves the focus up to the controls, and Back on the controls leaves the app.
- Back on Now Playing comes back to the library while the music plays on, with the playing album in front.

The TV's queue is in `TVPlayer`: `playAlbum(macID:albumID:from:)` plays an album of the library from one of its songs, and `play(_:from:)` plays an `Album`. The calls `nextSong()` and `previousSong()` move through the queue, and `shuffle()` orders the album's other songs by the smart shuffle and plays the first of them at once, as CarPlay's Shuffle does. The call `playInOrder()` restores the album's order, and `playQueuedSong(at:)` plays a song that was picked on the back of the record. The next song plays when one ends. A play from an iPhone clears the queue, so the iPhone still plays its next song itself. While the queue is empty, the same three calls ask the iPhone that drives the TV for its next or previous song, or to shuffle (`Message.request`), and `songsAround` tells the row of controls which of them can be used, from the queue or from the iPhone's `Message.queue`.

The home screen's Top Shelf (the `MuskeyTVTopShelf` extension) shows the albums and playlists that played on the TV lately, and the playlists of the Mac that played last. The app keeps them in the defaults of the App Group `group.com.lowtechguys.Muskey` (`TVShelfStore`), and their covers in the App Group's `Library/Caches`, since an Apple TV lets an app write nowhere else in a shared container. The simulator lets it write anywhere, so a shelf that works there can still stay empty on a TV. The items of the home screen's Top Shelf open `muskey://tv/play` and `muskey://tv/show` links, which name the Mac, the album and its artist (`TVShelfLink`). `TVLibraryLinks` finds the album in the library by its name and artist, or the song on Singles or Live: Play/Pause plays it with its next songs, or goes on with it when it is the album that plays, and a click opens the library with the album in front. A link that comes at launch waits up to 20 seconds for the Mac's albums. An album that the library doesn't list, or a Mac other than the one that it shows, plays its first song as an iPhone's hand-over does (`TVShelfPlay`). In the simulator, `--shelf-link=<link>` opens a link at launch, since `simctl openurl` asks first in a prompt that the simulator takes no remote presses to answer.

With `--mock-library`, the TV shows 24 made-up albums with drawn covers, which play the mock song. With `--mock-covers=<folder>`, an image in that folder named after an album (`Harbour Lights.jpg` or `.png`) takes the place of its drawn cover, and the other albums reuse the folder's images; the app caches covers, so delete `Library/Caches/Covers` in the simulator app's data container after changing them. Two of them stand on the top shelf and two on the bottom shelf, and six made-up recordings fill the Recordings box. The flags `--mock-top-shelf=Title,Title` and `--mock-bottom-shelf=Title,Title` pick other albums (an empty list picks none), `--mock-hidden=Title,Title` hides albums, and `--mock-recordings=0` leaves the box out. With `--mock-library`, `--mock-front=5` stands the flow on an album, counted from the first album of the top shelf (the newest preset is at -1 and the box before the presets, or at -1 without them), `--mock-flow-at=7.4` holds it between two sleeves, `--mock-flipped` turns the front cover over with its third track highlighted, `--mock-sort-row` moves the focus to the order, `--mock-grid` shows the grid (`--mock-grid=Title` focuses that album or preset, and `Recordings` the box), `--mock-grid-open=Title` clicks that album in the grid 2 seconds after launch, `--mock-play` plays the front album or preset, and `--mock-back=4` comes back to the library from Now Playing after 4 seconds. `--mock-remote=right,up,down,select,swipe-left` presses the Siri Remote's buttons on the flow one after another, from 1.5 seconds after launch and 0.9 seconds apart, as the simulator takes no presses without Simulator.app. These flags work on a real Mac's albums too. With `--mock-no-mac`, the TV ignores its Macs and shows the waiting screen.

The TV's layered icon and its Top Shelf images are drawn by `iOS/Scripts/tv-art.swift` into `iOS/TV/Assets.xcassets` (run it with `swift iOS/Scripts/tv-art.swift iOS/TV/Assets.xcassets`). An Icon Composer document has no shape for the TV's icons of 5:3, so the script redraws the iPhone icon in three layers: the red background, the record, and the tonearm in front of it. The Top Shelf shows the same record in muted colours on the app's dark background.

While a song plays on the TV, the iPhone draws its waveform from `GET /api/waveform?song=<id>` on the Mac that has the song. The Mac reads the file's levels once and keeps them with the HUD's waveforms.

The status line under the title shows "Separating instruments 42%" while the Mac separates, and "Loading lyrics" or "Lyrics unavailable" after Lyrics. A status of work in progress (connecting, loading, separating the instruments, loading the lyrics) shows only after 0.6 seconds, so the status line stays empty during a quick load. A failure and "Paused" show at once. A status comes in over 0.15 seconds and goes away over 0.6, and it keeps its words while it fades. With `--mock-now-playing`, the flags `--mock-key=2`, `--mock-tempo=0.9`, `--mock-loop=4-12` and `--mock-volumes=vocals:0,bass:1.3` play the mock song with those changes, and `--mock-stems=separating` or `--mock-stems=failed` shows the status of the instruments. For the Siri Remote's controls, `--mock-focus=<control>` focuses one (`key`, `vocals`, `waveform`, `keyCircle`, `tempoValue`, `tempo-5`, `stem-bass`, `lockKey` and the other cases of `TVFocus`) and opens its row, `--mock-locks=key,tempo,instruments` turns locks on, `--mock-queue` and `--mock-shuffled` act as if an iPhone had songs around this one, `--mock-loop-start=8` as if Loop had been picked once, and `--mock-lyrics-lookup=loading` or `unavailable` shows the lyrics' status. In a Debug build, `--test-remote=lyrics@1,key+1@8,lock-key@10,next@16` does those Siri Remote actions that many seconds after the first song starts, for a test of the hand-over without a remote. A connection that ends while the iPhone was in the background is opened again without the Mac, and the iPhone sends the play again when the TV plays a song that isn't from the iPhone's list.

The TV app ships under the bundle ID of the iPhone and iPad app (`com.lowtechguys.Muskey`), so App Store Connect lists it as the tvOS platform of the same app, bought once for all three. Its version and build number come from `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` at the top of `iOS/project.yml`, the same as the iPhone's. It doesn't need a store variant like MuskeyAppStore, which leaves out the downloads of links, yt-dlp and the language models. The TV app has none of them, so the MuskeyTV scheme archives the app that is uploaded to TestFlight. Its Info.plist sets `ITSAppUsesNonExemptEncryption` to false, and `iOS/TV/PrivacyInfo.xcprivacy` gives the reasons for the file dates, the system clock and the settings that it reads.

A Mac can be paired with a TV from an iPhone, an iPad or the web remote, so a Mac without a display needs nobody at its screen. The Mac still does the pairing, through the same calls as its Settings > Remote > Apple TV:

- `POST /api/tv/pair` with `{"tv": id}` starts pairing, and answers `{"ok": true}` once the TV shows its PIN.
- `POST /api/tv/pin` with `{"pin": "1234"}` sends the PIN, and answers `{"ok": true, "tv": name}` once the TV is paired.
- `POST /api/tv/cancel` ends the pairing and the TV hides its PIN, and `POST /api/tv/unpair` with `{"tv": id}` forgets the pairing.
- `GET /api/tv` also has `pairing` while a pairing runs: the TV, and the phase `connecting`, `pin`, `finishing` or `failed` with its reason, so a second device or a screen that was opened again shows the PIN field.

**Speaker for music**, the menu of the speaker button on a paired TV's row in the same three settings, picks an AirPlay speaker that the TV plays Muskey's music on. The TV goes back to its earlier speaker when the music stops, or when Muskey leaves the screen while it is paused.

- `GET /api/tv` lists the speakers that the Mac sees as `speakers`, and each TV has its `speaker` and the reason of the last failure.
- `POST /api/tv/speaker` with `{"tv": id, "speaker": id, "name": name}` picks one, and without `speaker` the TV stays as it is. With `"now": "true"`, the TV switches at once.
- `POST /api/tv/music` with `{"tv": name, "playing": "true"}` comes from Muskey on the TV when music starts there, and with `"false"` when it stopped. The Mac also sets the speaker when it opens Muskey on the TV. It keeps the name of a paired TV up to date whenever it sees the TV on the network, and looks there for a name that it doesn't know.

No public API on a TV picks its speaker, so the Mac does it with the keys of the same pairing, over a remote control session of AirPlay (`AppleTVSpeaker.swift`). `--tv-selftest` checks its messages offline, and the switches of the speaker with a made-up TV. The flag `--tv-speaker` sets the first paired TV to the speaker that it plays on already.

The volume of that speaker is read and set over the same kind of session, which stays open while it is used (`AppleTVVolume.swift`, `POST /api/tv/volume`). On the iPhone, `TVVolume.swift` has the ring around Play, the slides beside the record and the volume buttons change it while Muskey is in front. A TV set that only takes steps over HDMI reports no level, and then the ring stays away. `--tv-volume` sets the first paired TV to the level that it has already.

A failure answers `{"ok": false, "error": text}`, with the reason that the Mac's Settings shows. The iPhone lists the current Mac's TVs under that Mac's row in Settings, and asks for them every 10 seconds while Settings shows. A TV that isn't paired is in the Output menu too, and opens a sheet with the same row, which plays the song on the TV once it is paired. The web remote has the same rows in its Settings. With mocks, `--mock-tv=unpaired` adds a TV named Living Room that isn't paired, and `--mock-tv=pin` shows its PIN field. The mock pairing takes any PIN except 0000, which fails as a wrong PIN.

#### App Store link

At launch and then once a day, Muskey asks the App Store's lookup (`itunes.apple.com/lookup?bundleId=com.lowtechguys.Muskey`) whether it lists Muskey for iPhone and iPad. The request carries no cookies and nothing about the person. While the App Store lists the app, Settings > Remote shows **View in App Store**, the web remote's page carries Safari's Smart App Banner (the `apple-itunes-app` meta tag), and the web remote's Settings show **Muskey on the App Store**, except on Android. An answer without the app removes all three. After a failed lookup, Muskey keeps the last answer and asks again at the next launch or a day later.

## Limitations

- A pitch change moves every note by the same amount, so a major song stays major. Muskey reaches a key in the other mode through its relative, which has the same notes: from A major, C minor plays as E♭ major.
- While a song from another player is slowed down, every other sound that the Mac plays is slowed down and delayed with it, since the pitch change hears every app.
- A screen recording that includes system audio records both the original song and the shifted one. To record only the shifted song, use a recorder that captures per-app audio, and leave out the app that plays the song.

## Flags for testing

Builds made with `make` or `make install` take these flags, and release builds ignore them. Pass them with `open -a Muskey --args …`.

### Listening and the pitch change

| Flag | Action |
|---|---|
| `--listen` | Start a listen at launch |
| `--audio-capture denied` | Act as if System Audio Recording were refused, without touching the permission that the installed Muskey shares with the dev build. `undetermined` acts as if it was never asked, and a request answers no without asking |
| `--seconds N` | Listen for N seconds |
| `--wav PATH` | Save what the listen heard as a mono WAV |
| `--pick` | Open the key picker on a sample key |
| `--shift N` | Start a pitch change of N semitones |
| `--keep KEY` | Lock a key like `Cm`, `F#` or `Eb` |
| `--shift-wav PATH` | Save the first 10 seconds of a pitch change as a stereo WAV, with the input on the left and the output on the right |
| `--shift-wav-seconds N` | Save N seconds instead of 10 |

### Instruments and vocals

| Flag | Action |
|---|---|
| `--stems-only NAMES` | Play only the stems in NAMES, like `guitar,vocals` |
| `--stems-after N` | Start the stems after N seconds (3 by default, and 0 starts with a cold model) |
| `--stems-file PATH --stems-out DIR` | Separate a song file into DIR and print how long it took |
| `--stems-cache PATH` | Separate a song file whole into the cache, play it through the pitch change as Muskey Player would at `--speed S`, with the vocals muted, two moves and a pause, print how far the stems from the cache were from the song, and quit |
| `--stems-parts PATH` | Separate a song file as for Muskey Player, from a third of it on with a move to its start, print when the stems of each place were there and how far they are from a separation in one go, and quit |
| `--player-stems PATH` | Play a song in Muskey Player with `--audio-capture undetermined` or `denied`, separate it, mute, slow it, let another app's song in between, start karaoke, send its sound to a stand-in for a phone, print whether each step did what it should and how often it asked for the permission, and quit. Now Playing is made up, and `--player-app PATH` plays the song in another build of Muskey Player, such as a silent one |
| `--stems-cache-dir DIR` | Keep the stems of whole songs in DIR instead of the cache folder |
| `--stems-install ZIP`, `--winds-install ZIP` | Install a separation model from a zip |
| `--stems-download`, `--winds-download`, `--whisper-download` | Download a model the way Settings does |

### Stem volumes

A scroll over a stem changes its volume, from 0 to 150 %, by 1 % for every 3 points that the fingers move, up for louder. The engine glides each stem's volume to the new value over about 15 ms, on top of the gain that mutes it. A stem at another volume than 100 % plays the stems in place of the song, as a muted one does, and shows its volume in place of its name. **Play all** and `0` play every stem at 100 % again. The thing that a scroll adjusts grows a little, and rides up or down with the fingers while its contents ride a little further, until the fingers lift.

### Keys and the HUD

| Flag | Action |
|---|---|
| `--key-lookup "Title\|Artist\|Album\|Seconds"` | Ask Noiseblend for the key of that song, print the answer and quit |
| `--glyph-sheet` | Open a window of live records with the play and pause glyph over flat covers and the images of `--glyph-covers A,B,…`, as the pointer over the record shows it and as the pointer over the cover does |
| `--open-menu-after S` | Open the menu bar menu after S seconds, so that a posted key reaches the open menu |
| `--speed S` | Play the first song at speed S, with the pitch correction: one in Muskey Player from 0.5 to 1.5, one from another player from 0.5 to 1 |
| `--slow-behind S` | Move the player back once a slowed song's output is S seconds behind it, instead of 30 |
| `--log-slow` | Log the backlog, the time heard and the player's time every 2 seconds while a song from another player is slowed down |
| `--slow-dump DIR` | Save the backlog around each move whose audio wasn't found, as raw 32-bit floats at 48 kHz, one channel |
| `--splice-dump FILE --splice-old S --splice-move S` | Run the search for the old audio on a file saved by `--slow-dump`, with the old audio S seconds into it and the move at S, then quit |
| `--seek-path elapsed\|command\|script` | Send every seek through that path alone, without trying the others |
| `--seek-ignore elapsed,command` | Send nothing through those paths, the way a player that ignores them would have it, to test the paths after them |
| `--tempo FILE` | Print the tempo of the part of FILE that a listen would hear, and quit. `--tempo-at S` moves the start from 45 seconds, and `--seconds S` sets the length |
| `--render DIR` | Write a PNG of each HUD state and quit |
| `--log-keys` | Log every key and click that reaches the HUD, with the host time of each line |

### Lyrics

| Flag | Action |
|---|---|
| `--lyrics-test FILE` | Play a made-up song with the lyrics in FILE (LRC, or plain text for estimated timing) and open the lyrics. Whisper's lyrics for it are kept in `/tmp/muskey-lyrics-test.json`, apart from the real ones. |
| `--lyrics-at N` | Start that song N seconds in |
| `--lyrics-since T` | Start it at the Unix time T, to line it up with a file that `afplay` plays |
| `--lyrics-replay FILE --whisper-server URL` | Play a song file through the lyrics code four times faster than real time, as a song with no lyrics. Each play prints what it sent to Whisper, and the saved parts of the song are kept in `/tmp/muskey-lyrics-replay.json`. |
| `--plays LIST` | The plays of `--lyrics-replay`, like `0-60,0-end`, or `0-40+100-140` for a seek |
| `--lyrics-lookup "Title\|Artist\|Album\|Seconds"` | Look up the lyrics of that song the way the lyrics panel does, print the service, the timing and the first lines, and quit |
| `--lyrics-source NAME` | Ask only one lyrics service: `lrclib`, `lrcred`, `netease` or `amll` |
| `--lyrics-plain` | Drop the times of synced lyrics, time them by listening, and log how far the heard times are from the dropped ones. With `--pick`, the lyrics show from the start. |
| `--lyrics-align FILE --lyrics-ref LYRICS` | Time the lyrics of a song file by the heard words, by the fit onto the vocals, and by both together as the lyrics show them. Print how far each lands from the times in LYRICS (TTML or LRC), and quit. The last line is the offset that LYRICS would be moved by. |
| `--lyrics-heard mix`, `--lyrics-heard none` | For `--lyrics-align`: let the speech model hear the whole song instead of the vocals, or skip it |
| `--lyrics-part A-B,C-D` | For `--lyrics-align`: also fit each of those parts of the song alone, in seconds, as a song from another app is fitted. `--lyrics-shift S` moves the lyrics with times by S seconds first |
| `--lyrics-live FILE --lyrics-ref LYRICS` | Play a song file through the lyrics code as a song from another app, ten times faster than real time. Print how far the lines land from the times in LYRICS when each line was highlighted, at the end of the play and at the start of the next play, and quit. `--plays` sets the plays as for `--lyrics-replay` |
| `--lyrics-synced FILE` | For `--lyrics-live`: show the lyrics of FILE with their times (`ref` for LYRICS itself), moved by `--lyrics-shift S` seconds, and print what the check of their times says |
| `--live-file` | For `--lyrics-live`: play the song as Muskey Player does, so the lyrics are heard in its file |
| `--live-fit off`, `--live-listener off` | For `--lyrics-live`: leave out the lyrics timing model, or the speech model |
| `--live-speed N` | For `--lyrics-live`: play N times faster than real time. The words come from the speech model about as late in real time at any speed, so the lines are highlighted later at a high speed than in a real play |
| `--live-jitter B,J` | For `--lyrics-live`: report the song's position B seconds off, with up to J seconds more that change every 5 seconds |
| `--lyrics-vocals FILE` | For `--lyrics-align` and `--lyrics-live`: take the vocals from an audio file instead of separating the song. `--lyrics-live` hands them over late and in pieces, as the live separation does |
| `--lyrics-align-out FILE` | For `--lyrics-align` and `--lyrics-live`: write the time of every line and word as JSON |
| `--aligner-model DIR` | Keep the lyrics timing model in DIR instead of the models folder |
| `--aligner-install ZIP` | Install the lyrics timing model from a zip |

### Notes

| Flag | Action |
|---|---|
| `--transcribe FILE` | Turn an audio file into notes with Dettato, print the first notes and how long it took, and quit. `--stem NAME` gives the notes the instrument of that stem |
| `--notes-headless FILE` | Separate the song into stems when the cache doesn't have them, turn the stem of `--stem NAME` (bass by default) into notes, write them to `--notes-out DIR` as JSON, MusicXML, MIDI and text tab, and quit |
| `--notes-file FIXTURE` | Open the notes window on the notes that `--notes-headless` wrote, without a song |
| `--notes-render FIXTURE --notes-out DIR` | Write a PNG of the notes window in each view on a tall and a wide page, and quit. `--notes-at S` draws the line at S seconds into the song, `--notes-loop A-B` shows a region loop, `--notes-shift N` transposes, `--notes-fold F` stops each half in a page turn with the fold at F (1 is the right edge, 0 the left), and `--light` renders in light mode |
| `--dettato-check DIR` | Compare the spectrogram and the network's maps with the ones that `make dettato-model` saved in DIR, and quit |
| `--dettato-install ZIP`, `--dettato-download` | Install the transcription model from a zip, or download it the way Settings does |
| `--chords FILE` | Print the beats and the chords that the lyrics would show over the file, and quit. `--key Em` fits the chords to that key, and `--chord-step N` finds a chord every N beats instead of every 2 |

### Files and links

| Flag | Action |
|---|---|
| `--open PATH_OR_LINK` | Play a file or a link, as a drop on the HUD does |
| `--install-yt-dlp` | Press **Install yt-dlp**, as for a link that needs it |
| `--no-yt-dlp` | Look for yt-dlp only in Muskey's folder, as on a Mac without Homebrew's or pipx's copy |
| `--menu TITLE` | Pick the item of the menu bar menu with this title, as a click on it does. No automation can open that menu on macOS 27. |
| `--menu-after SECONDS` | How long after launch `--menu` picks its item (3 seconds by default) |
| `--render-song PATH` | Render a song as Save Song does, write it to `--render-out PATH` (M4A, MP3 or WAV by its extension), print how long each part took, and quit |
| `--render-semitones N`, `--render-speed S`, `--render-mute vocals,drums` | The changes of `--render-song`: the key, the speed, and the stems that are muted |
| `--record-everything` | Record every app but Muskey when a song from another player is saved, as for a player that Core Audio doesn't list |
| `--save-pick m4a\|mp3\|wav` | Pick that format a second after the save panel opens, as the Format picker does, since the panel takes neither posted clicks nor accessibility |

### Tests

| Flag | Action |
|---|---|
| `--selftest` | Send a 440 Hz tone through the pitch shifter, check the pitch, gaps, timing and level that come out, and quit |
| `--links-selftest` | Read the details of links from saved samples of yt-dlp's and Spotify's answers, check them, and quit |
| `--link-details LINK` | Read a link's details as `/api/link` does, print them as JSON with the time that the read took, and quit |
| `--link-reasons LINK` | Read a list as `/api/link` does, ask why its unavailable songs can't be played as `/api/linkreasons` does, print the groups as JSON, and quit |
| `--analyze-folder PATH` | Run Analyze on the songs of a folder, print what changed in each file, and quit. It needs `--library-tags FILE`, a separate file for the list of tags, so that the list of the real library stays as it is. The tags of the songs are written, so use copies |
| `--print-presets` | Print a queue of each blend from the library, and quit |
| `--presets-render DIR` | Write a PNG of the library's Blends tab and of the blend editor in each of their states, with made-up songs, and quit |
| `--sound-install PATH` | Install the song analysis model from a zip that `make traits-model` built, and quit |
| `--test-sentry` | Send one event to the `dev` environment of Muskey's Sentry project, print its ID, and quit |
| `--test-hang S` | Block the main thread for S seconds, 3 seconds after launch, and report hangs to Sentry from 2 seconds on |
| `--test-appstore-id ID` | Show the App Store link of Muskey for iPhone and iPad with that ID, in Settings > Remote and in the web remote, without asking the App Store. `none` hides the link |

Muskey writes each result to its log, which [Logs](#logs) explains how to read.

The command `make appstore-test` checks how Muskey reads the App Store's answer and when it asks again, on made-up answers and without the network.

## Testing the iPhone app

`iOS/Scripts/test.sh` builds the iPhone app for the iOS Simulator and runs its tests on one simulator, the iPhone 18 Pro, or on clones of it that Xcode makes for the run and deletes after it. It prints the failures at the end, with the path of the result bundle.

- `iOS/Scripts/test.sh smoke` runs the unit tests and the smoke set, one or two UI tests for the main paths of each screen, so that it is quick enough to run after every change.
- `iOS/Scripts/test.sh full` runs every unit test and every UI test, before a release.
- `iOS/Scripts/test.sh unit` runs the unit tests only.
- `iOS/Scripts/test.sh testPlayFromAlbum SongsQueueTests` runs the unit tests and the named tests. A name is a test method, a class, `Class/testMethod`, or a whole face: `SongsFaceTests`, `PlayerFaceTests` or `RecordingTests`.

Every run but `full` leaves out the four slowest unit tests, which take from 15 seconds to a few minutes each: the download of the notes model, the alphabetical pages of CarPlay, the restarts of the live stems and the random histories of folder sync. A run that names one of them runs it.

Making and booting clones takes about a minute, so a run of one UI class or less doesn't use them. It runs on the simulator itself, which stays booted between runs, and the script removes the app from it before each run. With more classes, the script asks Xcode for no more clones than there are classes to run.

The same simulator serves every test run, screenshot and check, so that no other simulators pile up. Other devices get one simulator each, and only these: the smallest iPhone (iPhone SE), the iPhone 18 Pro, the smallest iPad (iPad mini) and the iPad Air 11-inch.

The option `--sim` picks another simulator by its name or its UDID, `--workers N` sets how many clones run at once, and `--help` lists the others. The UI tests run without a video of the screen, and `--video` turns it back on to see a failure.

Only one build of Muskey runs at a time on a Mac, since each build uses every core. The test script, `iOS/Scripts/compile.sh` and the install scripts wait for each other through the lock file `/tmp/muskey-xcodebuild.lock`, for up to 15 minutes. `iOS/Scripts/compile.sh` checks that the app and its tests compile, and `iOS/Scripts/compile.sh --store` checks MuskeyAppStore. Each checkout keeps one build folder for each of them, so a second compile builds only what changed.

The option `--store` runs the tests against MuskeyAppStore, the app compiled with `APPSTORE`. Its test targets compile `iOS/Tests` and `iOS/UITests` with `APPSTORE` too, which leaves out the tests of what that app doesn't have, and add the tests of `iOS/StoreTests` and `iOS/StoreUITests`. It builds into a folder of its own.

The UI tests launch the app with `--mock --no-animations`. The second flag turns off the app's animations, so a page turn or a sheet lands at once and XCTest doesn't wait for it to end. A test that checks an animation passes `--animations` to keep them. The tests wait with `appears(within:)` and `disappears(within:)`, which check at once and then four times a second, instead of `waitForExistence(timeout:)`, which checks once a second. Parallel testing gives each clone a whole class at a time, so the tests of each face are split into classes by the part of the face that they cover.
