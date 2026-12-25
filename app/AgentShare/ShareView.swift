import SwiftUI
import UIKit

/// The share sheet, in the app's own design language: the shared thing as a card, the note in
/// the composer's glass, one door. Palette and appearance come from the app through the
/// shared keychain. With a flight (ShareFlight), Send lifts the card up into the Dynamic Island
/// and the sheet slides down out of the way (ShareSlide).
struct ShareView: View {
    @Bindable var model: ShareModel
    var flight: ShareFlight? = nil
    let done: () -> Void
    let cancel: () -> Void
    @FocusState private var noteFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The card, where the flight lifts it from.
    @State private var cardFrame: CGRect = .zero

    private var flying: Bool { flight?.flying == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Cancel")
                Spacer()
            }
            .padding(.bottom, 4)

            preview
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardFrame = $0 }
                // Handed to the flight the instant Send is pressed, never faded.
                .opacity(flying ? 0 : 1)
                .transaction { $0.animation = nil }

            TextField("Add a note", text: $model.note, prompt: Text("Add a note").foregroundStyle(Theme.quiet), axis: .vertical)
                .font(.body)
                .lineLimit(1...4)
                .focused($noteFocused)
                .padding(Theme.Composer.fieldPadding)
                .glassEffect(.regular.tint(Theme.Composer.fieldTint), in: .rect(cornerRadius: Theme.Radius.field))

            VStack(spacing: 10) {
                Button(action: send) {
                    // One door, sized to its words, in the accent's own glass: a narrower button, a paper plane,
                    // the full Liquid Glass tint.
                    HStack(spacing: 10) {
                        Image(systemName: model.state == .sent ? "checkmark" : "paperplane.fill")
                            .contentTransition(.symbolEffect(.replace))
                        // At the largest text they're a little smaller, and whole.
                        Text(doorLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                    .font(.system(.body, weight: .semibold))
                    // White by day; at night the accent is pale, and white was lost on it.
                    .foregroundStyle(colorScheme == .dark ? Theme.paper : .white)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 8)
                    .frame(minHeight: 52)
                    .glassEffect(.regular.tint(Theme.accent.opacity(model.canSend || model.state == .sent ? 1 : 0.45)).interactive(),
                                 in: .capsule)
                }
                .buttonStyle(PressStyle())
                .disabled(!model.canSend)
                .frame(maxWidth: .infinity)

                // Only when something needs you: when all is well the sheet says nothing about its state.
                if let problem {
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(Theme.quiet)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .allowsHitTesting(!flying)
        .background(Theme.paper.ignoresSafeArea())
        .onAppear {
            noteFocused = true
            // Say it up front if the app hasn't shared its pairing yet.
            if !model.practice && LiveBrainClient.sharedPairing() == nil { model.state = .notPaired }
        }
    }

    private func send() {
        noteFocused = false
        guard let flight, flight.island != nil, !reduceMotion, cardFrame != .zero else {
            Task {
                if await model.send() {
                    // Long enough to see Sent; Reduce Motion just closes.
                    if !reduceMotion { try? await Task.sleep(for: .seconds(1.6)) }
                    done()
                }
            }
            return
        }
        flight.launch(card: AnyView(preview), frame: cardFrame)
        Task {
            let sent = await model.send()
            flight.finish(sent: sent) { if sent { done() } }
        }
    }

    private var doorLabel: String {
        switch model.state {
        case .sending: "Sending"
        case .sent: "Sent"
        default: "Send to \(Brand.name)"
        }
    }

    private var problem: String? {
        switch model.state {
        case .notPaired: "Open \(Brand.name) once so sharing can find it"
        case .failed: "Didn't send. Try again"
        // What isn't going, beside what is; with nothing come, the card says it.
        case .composing where model.arrived: model.missing
        default: nil
        }
    }

    // MARK: The shared thing, as a card

    @ViewBuilder private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let url = model.url {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "link")
                        .foregroundStyle(Theme.quiet)
                        .frame(width: Theme.Card.iconColumn)
                        .padding(.top, 3)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(url.host(percentEncoded: false) ?? url.absoluteString)
                            .font(.system(.headline, weight: .semibold))
                        Text(url.absoluteString)
                            .font(.footnote)
                            .foregroundStyle(Theme.quiet)
                            .lineLimit(2)
                    }
                }
            }
            if let text = model.text, !text.isEmpty {
                Text(text)
                    .font(.body)
                    .lineSpacing(3)
                    .lineLimit(6)
            }
            if !model.images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(model.images.indices, id: \.self) { i in
                            Image(uiImage: model.images[i])
                                .resizable()
                                .scaledToFill()
                                .frame(width: 96, height: 124)
                                .clipShape(.rect(cornerRadius: 14, style: .continuous))
                        }
                    }
                }
            }
            if model.url == nil && (model.text ?? "").isEmpty && model.images.isEmpty {
                // Once it's all in, what didn't load, never "Reading" for good.
                Text(model.loading == 0 ? model.missing ?? "Reading what you shared" : "Reading what you shared")
                    .font(.subheadline)
                    .foregroundStyle(Theme.quiet)
            }
        }
        .cardSurface()
    }
}
