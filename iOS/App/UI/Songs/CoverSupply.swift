import SwiftUI

/// Where the covers, the sleeves and the records find their pictures: the artwork store, and the key of a cover's
/// request, which changes when the cover may have changed (after a tag edit, or once its Mac answers again), so the
/// views ask for it again. The iPhone's AppModel is one, and the Apple TV's library is another.
@MainActor protocol CoverSupply: AnyObject {
    var artwork: ArtworkStore { get }
    func coverRequest(_ song: Song?) -> String
    /// Changes whenever the request of some cover may have changed.
    var coverRound: String { get }
}

extension EnvironmentValues {
    /// Set together with the app's model, as `.environment(\.covers, model)`. Without it, covers show empty.
    @Entry var covers: (any CoverSupply)? = nil
    /// The other face covers this one: the page turned away from it and settled. Animations that only show on this
    /// face, such as a spinning record or the waveform, stop until the page turns back.
    @Entry var pageCovered = false
}
