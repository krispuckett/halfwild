import SwiftUI

/// The strip under the words while you talk: the voice bands, drawn in lines by your voice.
struct TalkStrip: View {
    let bands: VoiceBands
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VoiceField(bands: bands)
            .frame(height: VoiceField.height())
            .onAppear {
                bands.frozen = reduceMotion
                bands.isDrawn = true
            }
    }
}
