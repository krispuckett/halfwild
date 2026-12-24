// The Upcoming morph: a swipe up on the input pours it into the card that holds the
// activity and the upcoming things. It is the card's only door.
//
// An earlier version hand-animated the glass: ONE surface whose geometry a display-link
// spring interpolated, the swipe scrubbing it 1:1. The scrub was the jank: re-shaping the
// glass by hand every frame fights the compositor's own morphing and never matches it (see
// Apple's "Applying Liquid Glass to custom views").
//
// This version deletes the hand animation and uses the system's. The composer's field and the
// Upcoming card are two glass shapes sharing one glassEffectID inside the composer's
// GlassEffectContainer, swapped inside withAnimation; the compositor itself pours the
// field into the card and back (glassEffectTransition .matchedGeometry, .materialize
// under Reduce Motion), the same gooey morph the rest of iOS 27 uses. The swipe is a
// trigger, not a scrub: crossing a clear upward threshold commits the morph mid-gesture,
// the way system surfaces answer a swipe. ChatScreen owns the open state, Composer the
// swap and the gestures; this file keeps the scrim.

import SwiftUI

/// The scrim behind the risen card. Fades with the open state, inside the same
/// withAnimation that runs the glass morph, and only takes a tap while open, so a
/// closed scrim never eats a touch meant for the chat. Its own small view, so the
/// dimming relights only the scrim, never the chat behind it.
struct UpcomingScrim: View {
    let open: Bool
    var onTapClose: () -> Void

    var body: some View {
        // Lighter than the 60% a dark app would use: on paper that turned the glass card a muddy
        // yellow. Enough to set the card apart; the chat still reads.
        Color.black.opacity(open ? 0.16 : 0)
            .ignoresSafeArea()
            .contentShape(.rect)
            .allowsHitTesting(open)
            .onTapGesture(perform: onTapClose)
    }
}
