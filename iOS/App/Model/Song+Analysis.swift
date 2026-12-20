import Foundation

extension Song {
    /// The song with what its tags keep of Analyze: the key in Muskey's notation, the tempo and the loudness.
    func with(_ analysis: AnalysisTags.Values) -> Song {
        var song = self
        if song.key == nil, let text = analysis.key { song.key = MusicKey(text)?.shortName }
        if song.bpm == nil { song.bpm = analysis.bpm }
        if song.loudness == nil, let loudness = analysis.loudness {
            song.loudness = loudness
            song.peak = analysis.peak
        }
        return song
    }
}
