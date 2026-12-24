import SwiftUI

/// While the agent thinks, the Dynamic Island grows down over the header where its
/// name sits and opens onto the person's animal (IslandScene.swift), so it feels part of
/// the island. One shape, the way the real island expands for a Live Activity: a pill hanging
/// from the island on a neck read as a dumbbell. Done, it holds a moment after the answer
/// shows, then folds back up into the island.
///
/// iOS never shows an app's own Live Activity in the island while the app is open,
/// so inside the app the island is drawn here; outside, the Live Activity rides. A phone
/// without an island (IslandGeometry) draws nothing here, and the status line under the title
/// says the agent is at work.
///
/// The first time, the welcome's whole scene comes up into it (IslandArrival): the island is
/// already open under it, takes the bird over as it lands, and folds.
struct ThinkingIsland: View {
    let thinking: Bool
    /// The title's center line, in screen points.
    let titleCenterY: CGFloat
    /// What the agent is doing right now: each new line is a step of the turn (IslandMoments).
    var status: String?
    /// The welcome on its way in; nil the rest of the time.
    var arrival: IslandArrival?
    /// The welcome is still over the screen, with no status bar of its own.
    var welcoming = false
    /// Whether it's over the title, told as it opens and as it starts to fold.
    var onCover: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// 0 the island at rest, 1 grown down over the title; springs carry it between.
    @State private var grow: CGFloat = 0
    /// When the answer landed; the island holds a moment before it folds.
    @State private var landing: Date?
    /// The turn's moments, which the animal follows.
    @State private var moments = IslandMoments()
    /// The title's center line as it sat while the agent worked, held from the answer landing
    /// until the island has folded: the status line under the title goes with the turn and
    /// the title drops about 8 pt, and followed live the island and the whole scene jumped
    /// with it. (Held from the start instead, it would be the line before the status
    /// line appears, and the island would cover the status.)
    @State private var heldTitleY: CGFloat?
    /// How far the threads panel has pushed the chat aside.
    @Environment(\.chatReveal) private var reveal
    /// Pushed aside, the island folds away: grown, it would sit over the panel's header.
    private var aside: Bool { reveal > 1 }
    /// The screen's top safe area, which tells whether there's a Dynamic Island to grow from.
    @State private var safeTop: CGFloat = 0
    private var hasIsland: Bool { safeTop >= IslandGeometry.islandSafeTop }
    /// Grown over the header: true from the moment it opens to the moment it starts to fold.
    private var covers: Bool { hasIsland && grow > 0.5 }

    /// Wide enough to cover the title, clear of the header's two buttons.
    nonisolated static let width: CGFloat = 204
    /// How far below the title's center line it reaches.
    nonisolated static let below: CGFloat = 18
    /// How long the island stays open after the answer lands, before it folds.
    static let hold: TimeInterval = 3
    /// How long it stays after the welcome's scene has come in: the wren shakes itself out and
    /// looks at you.
    static let arrivalHold: TimeInterval = 2.1

    var body: some View {
        GeometryReader { geo in
            if let island = IslandGeometry.island(width: geo.size.width, safeTop: safeTop) {
                let open = CGRect(x: (geo.size.width - Self.width) / 2, y: island.minY,
                                  width: Self.width, height: (heldTitleY ?? titleCenterY) + Self.below - island.minY)
                ZStack(alignment: .topLeading) {
                    Grown(island: island, open: open, grow: grow)
                    IslandScene(open: open, island: island, running: isOpen && !aside, moments: moments, arrival: arrival)
                        // On the island's growth alone: between thinking ending and the landing
                        // being set there's a frame where neither holds, and it read as a flicker.
                        .opacity(grow > 0.85 ? 1 : 0)
                        .animation(.easeOut(duration: grow > 0.85 ? 0.35 : 0.12), value: grow > 0.85)
                }
                // Inside the island's own shape while it grows and folds, never spilling past it.
                .mask { Grown(island: island, open: open, grow: grow) }
                .opacity(grow < 0.01 && !isOpen ? 0 : 1)
                // The welcome comes down to exactly this.
                .onChange(of: open, initial: true) { _, open in arrival?.open = open }
            }
        }
        .ignoresSafeArea()
        // The top safe area as the screen has it: inside, past ignoresSafeArea, it reads 0.
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { safeTop = $0 }
        // Pinned to the real island while the chat slides (it went off to the
        // right with the chat when the threads panel opened).
        .offset(x: -reveal)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // Grown, it covers the time and the status icons the way the real island does. iOS
        // draws the status bar above the app, over the island's sky, so the bar steps aside
        // while the island is open and comes back as it folds.
        .statusBarHidden(welcoming || covers)
        .onChange(of: covers, initial: true) { _, covers in onCover(covers) }
        // Each new line of status is a step of the turn.
        .onChange(of: status) { _, line in
            guard thinking, line != nil else { return }
            moments.addStep(at: .now)
        }
        .onChange(of: landing) { _, landed in
            if landed != nil { moments.landed = landed }
        }
        .onChange(of: thinking, initial: true) { _, on in
            if let arrival {
                // The welcome holds it open, until a message sent straight away wants it.
                guard on, arrival.landed else { grow = 1; return }
                arrival.folded()
            }
            if on {
                landing = nil
                heldTitleY = nil
                moments = IslandMoments(opened: .now)
                guard !aside else { return }
                if reduceMotion { grow = 1 } else {
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.74)) { grow = 1 }
                }
            } else if grow > 0.5 && !reduceMotion {
                // Read before the header lays out without its status line.
                heldTitleY = titleCenterY
                landing = .now
            } else {
                grow = 0
            }
        }
        // The panel opening folds it; closing again mid-reply grows it back.
        .onChange(of: aside) { _, aside in
            if aside {
                landing = nil
                arrival?.folded()
                withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.9)) { grow = 0 }
            } else if thinking {
                withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.74)) { grow = 1 }
            }
        }
        // The welcome's scene has come in: a moment more, then the fold.
        .task(id: arrival?.landed) {
            guard arrival?.landed == true else { return }
            try? await Task.sleep(for: .seconds(Self.arrivalHold))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.9)) { grow = 0 }
            try? await Task.sleep(for: .seconds(0.4))
            arrival?.folded()
        }
        // The fold, once the answer has had its moment; a new turn in the meantime cancels it.
        .task(id: landing) {
            guard landing != nil else { return }
            try? await Task.sleep(for: .seconds(Self.hold))
            guard !Task.isCancelled, !thinking else { return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.9)) { grow = 0 }
            try? await Task.sleep(for: .seconds(0.4))
            if !thinking {
                landing = nil
                heldTitleY = nil
            }
        }
    }

    /// Open: the agent at work, the answer's moment before the fold, or the welcome coming in.
    private var isOpen: Bool { thinking || landing != nil || arrival != nil }
}

/// The thread's title, which the open island lies over. One it can't hide whole (long, or at a large
/// text size) stuck out round the animal, so that one fades as the island opens and comes back as it
/// folds. One it does hide is left to it.
struct UnderIsland: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let covered: Bool
    @State private var hides = true

    func body(content: Content) -> some View {
        let away = covered && !hides
        content
            .onGeometryChange(for: Bool.self) { Self.hides($0.size) } action: { hides = $0 }
            .opacity(away ? 0 : 1)
            .animation(reduceMotion ? nil : Theme.content, value: away)
    }

    /// Whether the open island hides a title this size, which sits on its foot, between its corners.
    nonisolated static func hides(_ title: CGSize) -> Bool {
        title.width <= ThinkingIsland.width - 24 && title.height / 2 <= ThinkingIsland.below
    }
}

extension EnvironmentValues {
    /// How far the threads panel has pushed the chat aside, in points; 0 when closed.
    @Entry var chatReveal: CGFloat = 0
    /// The threads panel is over the whole chat, and nothing of it can be seen (ChatCover).
    @Entry var chatCovered = false
}

/// Tells the chat when the threads panel covers it whole. It follows the panel's slide frame by frame,
/// where `chatReveal` is at its end as soon as the slide begins, with the chat still on the screen.
struct ChatCover: ViewModifier, Animatable {
    var reveal: CGFloat
    let width: CGFloat

    nonisolated var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(\.chatCovered, Self.covers(reveal, of: width))
    }

    /// Short of the whole width by less than the margin the new thread's window keeps (9 points), so it's
    /// off the screen when it stops, and moving again before any of it is back.
    nonisolated static func covers(_ reveal: CGFloat, of width: CGFloat) -> Bool { width > 0 && reveal >= width * 0.98 }
}

/// The island's own black, grown: at 0 exactly the island, at 1 the open shape. The
/// corners ease from the island's round ends to a softer rectangle as it opens.
private struct Grown: View, Animatable {
    let island: CGRect
    let open: CGRect
    var grow: CGFloat

    nonisolated var animatableData: CGFloat {
        get { grow }
        set { grow = newValue }
    }

    var body: some View {
        let t = grow
        let rect = CGRect(x: island.minX + (open.minX - island.minX) * t,
                          y: island.minY,
                          width: island.width + (open.width - island.width) * t,
                          height: island.height + (open.height - island.height) * t)
        let radius = island.height / 2 + (30 - island.height / 2) * min(max(t, 0), 1)
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(.black)
            .frame(width: max(rect.width, 0), height: max(rect.height, 0))
            .offset(x: rect.minX, y: rect.minY)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
