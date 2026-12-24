import SwiftUI
import UIKit

/// A photo in a bubble, stored on the server. Loads through it with the app token;
/// tap to see it full screen.
struct MessagePhoto: View {
    @Environment(AppModel.self) private var model
    let path: String
    @State private var image: UIImage?
    @State private var failed = false
    @State private var showsFull = false

    private struct Look: Equatable {
        let path: String
        let reachable: Bool
    }

    var body: some View {
        Group {
            if let image {
                Button { showsFull = true } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Photo")
                .accessibilityHint("Shows it full screen")
            } else {
                RoundedRectangle(cornerRadius: Theme.Message.bubbleRadius)
                    .fill(Theme.bubble)
                    .frame(width: 200, height: 150)
                    .overlay {
                        if failed {
                            Label("Photo unavailable", systemImage: "photo")
                                .font(.caption)
                                .foregroundStyle(Theme.quiet)
                        } else {
                            ProgressView()
                        }
                    }
            }
        }
        .frame(maxWidth: 260, maxHeight: 340)
        .clipShape(.rect(cornerRadius: Theme.Message.bubbleRadius))
        // Asked for again once the server is back: by its path alone, one that failed with no signal
        // said so for as long as its row was there.
        .task(id: Look(path: path, reachable: model.reach.sends)) {
            guard image == nil, model.reach.sends || !failed else { return }
            failed = false
            let found = await model.image(path)
            guard !Task.isCancelled else { return }
            image = found
            failed = found == nil
        }
        .putAwayFromOutside { showsFull = false }
        .fullScreenCover(isPresented: $showsFull) {
            if let image { PhotoViewer(image: image) }
        }
    }
}

private struct PhotoViewer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    @State private var zoom = PhotoZoom()
    /// How far the pinch and the drag under way have come. iOS puts both back however they end, taken
    /// over by a pull from the screen's edge too.
    @GestureState private var pinched: CGFloat = 1
    @GestureState private var dragged = CGSize.zero

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { zoom.photo = $0 }
                .scaleEffect(zoom.scale)
                .offset(zoom.offset)
                .accessibilityLabel("Photo")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { zoom.room = $0 }
                // On the room, which holds still: on the photo, a drag was measured from a photo that
                // moved with it.
                .contentShape(Rectangle())
                // Each step by step, since both may go on at once, under the same fingers.
                .gesture(MagnifyGesture().updating($pinched) { value, last, _ in
                    zoom.scale(to: zoom.scale * value.magnification / last)
                    last = value.magnification
                })
                .simultaneousGesture(DragGesture().updating($dragged) { value, last, _ in
                    zoom.move(to: CGSize(width: zoom.offset.width + value.translation.width - last.width,
                                         height: zoom.offset.height + value.translation.height - last.height))
                    last = value.translation
                })
            Button("Close", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                // Dark, so its white mark reads on a light photo too, which now goes under it.
                .glassEffect(.regular.tint(.black.opacity(0.4)).interactive(), in: .circle)
                .padding(16)
        }
        .onTapGesture(count: 2) { withAnimation(reduceMotion ? nil : Theme.spring) { zoom.scale(to: zoom.scale > 1 ? 1 : 2) } }
    }
}

/// How large the photo is drawn and how far it has been moved, held to its edges: a pinch snapped back
/// as the fingers lifted, and at any size only the middle could be read.
struct PhotoZoom {
    /// The photo as it fits the screen, and the room it has there.
    var photo = CGSize.zero { didSet { move(to: offset) } }
    var room = CGSize.zero { didSet { move(to: offset) } }
    private(set) var scale: CGFloat = 1
    private(set) var offset = CGSize.zero

    /// Between the whole photo and four times it. What's in the middle stays there.
    mutating func scale(to next: CGFloat) {
        let before = scale
        scale = max(1, min(4, next))
        move(to: CGSize(width: offset.width * scale / before, height: offset.height * scale / before))
    }

    /// No further than brings the photo's edge to the room's; not at all while it fits.
    mutating func move(to next: CGSize) {
        func held(_ distance: CGFloat, _ photo: CGFloat, _ room: CGFloat) -> CGFloat {
            let most = max(0, (photo * scale - room) / 2)
            return max(-most, min(most, distance))
        }
        offset = CGSize(width: held(next.width, photo.width, room.width), height: held(next.height, photo.height, room.height))
    }
}
