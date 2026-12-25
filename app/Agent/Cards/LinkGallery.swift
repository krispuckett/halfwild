import LinkPresentation
import SwiftUI
import UIKit

/// Links as a gallery, a horizontal scrolling row of cards:
/// each thing a reply links to is a card with the page's own photo, its name,
/// the store and the price, in a row that swipes. A tap opens the page.
struct LinkGallery: View {
    let links: [Card.Link]
    /// A lone link takes the column, as the cards around it do.
    var fillsColumn = false

    var body: some View {
        if fillsColumn, links.count == 1, let link = links.first {
            LinkTile(link: link, inRow: false, fillsColumn: true)
        } else {
            gallery
        }
    }

    private var gallery: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(links, id: \.url) { link in
                    LinkTile(link: link, inRow: links.count > 1)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        // Past the reply's column as it swipes, the way the smart replies do.
        .scrollClipDisabled()
    }
}

struct LinkTile: View {
    @Environment(\.openURL) private var openURL
    let link: Card.Link
    /// One of several side by side: a one-line title keeps its second line empty, so the row's
    /// names and stores line up. A tile alone hugs its title.
    var inRow = true
    /// Alone in a reply: the column's width, its photo across the top.
    var fillsColumn = false
    @State private var photo: UIImage?
    /// It has been on screen: only then is the page itself loaded for its photo. A gallery loaded
    /// every page in it at once, the ones never swiped to as well.
    @State private var seen = false

    static let width: CGFloat = 228
    static let pictureHeight: CGFloat = 188

    var body: some View {
        Button { openURL(link.url) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if fillsColumn {
                        Color.clear.frame(height: Self.pictureHeight).overlay { picture }
                    } else {
                        picture.frame(width: Self.width, height: Self.pictureHeight)
                    }
                }
                .clipped()
                VStack(alignment: .leading, spacing: 10) {
                    Text(link.title)
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2, reservesSpace: inRow)
                        .multilineTextAlignment(.leading)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(LinkSite.name(link))
                            .font(.caption)
                            .foregroundStyle(Theme.quiet)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let price = link.price {
                            Text(price)
                                .font(.system(.subheadline, design: .monospaced, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                                // Whole at every text size: the store's name gives way first.
                                .minimumScaleFactor(0.6)
                                .layoutPriority(1)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .frame(width: fillsColumn ? nil : Self.width, alignment: .leading)
            .frame(maxWidth: fillsColumn ? .infinity : nil, alignment: .leading)
            .background(Theme.Card.fill)
            .clipShape(.rect(cornerRadius: Theme.Radius.card))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card)
                    .strokeBorder(Theme.line, lineWidth: Theme.Card.stroke)
            }
            .contentShape(.rect(cornerRadius: Theme.Radius.card))
        }
        .buttonStyle(PressStyle())
        .onScrollVisibilityChange(threshold: 0.05) { if $0 { seen = true } }
        .task(id: Look(url: link.url, seen: seen)) {
            guard photo == nil else { return }
            guard let found = await LinkPhotos.shared.photo(for: link, asksPage: seen) else { return }
            withAnimation(.easeOut(duration: 0.3)) { photo = found }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([link.title, LinkSite.name(link), link.price].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Opens the page")
    }

    private struct Look: Equatable {
        let url: URL
        let seen: Bool
    }

    @ViewBuilder
    private var picture: some View {
        if let photo {
            Image(uiImage: photo)
                .resizable()
                .scaledToFill()
                .transition(.opacity)
        } else {
            // Until the page's own photo comes, the card's paper a step deeper.
            Theme.bubble.opacity(0.55)
                .overlay {
                    Image(systemName: "link")
                        .foregroundStyle(Theme.quiet.opacity(0.5))
                        .accessibilityHidden(true)
                }
        }
    }
}

/// The store's name: the one the server or the agent gave, or the site's own name from its
/// address ("www.target.com" is Target, "shop.example.com" is Example).
enum LinkSite {
    static func name(_ link: Card.Link) -> String {
        if let site = link.site { return site }
        let labels = (link.url.host(percentEncoded: false) ?? "").split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return labels.first?.capitalized ?? "" }
        return labels[labels.count - 2].capitalized
    }
}

/// Each link's photo, fetched once: the one the card names, or the page's own preview image
/// as Messages would show it (LinkPresentation, on the phone).
@MainActor
final class LinkPhotos {
    static let shared = LinkPhotos()
    /// The cards' photos in memory, about sixteen. Past that the ones drawn least lately
    /// go, and come back from the phone's copy (PhotoDisk), never the network again.
    private let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 24 * 1_048_576
        return cache
    }()
    private var running: [URL: Task<UIImage?, Never>] = [:]
    /// Pages with no photo to be found, and when that was learned: each card that came
    /// back on screen asked the page again, on the network, every time it scrolled past.
    private var missed: [URL: Date] = [:]
    /// A page that had no photo is asked again after this long, in case the network was out.
    private static let missFor: TimeInterval = 10 * 60

    /// `asksPage`: with no copy on the phone and no photo the card names, the page is loaded for one.
    func photo(for link: Card.Link, asksPage: Bool) async -> UIImage? {
        if let hit = cache.object(forKey: link.url as NSURL) { return hit }
        if let task = running[link.url] { return await task.value }
        if !asksPage, link.image == nil { return await Self.kept(link.url) }
        if let when = missed[link.url], Date.now.timeIntervalSince(when) < Self.missFor { return nil }
        let image = link.image
        let url = link.url
        let task = Task { await Self.load(page: url, image: image) }
        running[link.url] = task
        let found = await task.value
        running[link.url] = nil
        if let found {
            cache.setObject(found, forKey: url as NSURL,
                            cost: Int(found.size.width * found.scale) * Int(found.size.height * found.scale) * 4)
            missed[url] = nil
        } else {
            missed[url] = .now
        }
        return found
    }

    /// The phone's copy first; one found on the network is kept on the phone, as a PNG so it comes
    /// back pixel for pixel.
    private nonisolated static func load(page: URL, image: URL?) async -> UIImage? {
        if let kept = await kept(page) { return kept }
        guard let found = await fetch(page: page, image: image) else { return nil }
        if let png = found.pngData() { await PhotoDisk.linkPhotos.keep(png, for: page.absoluteString) }
        return found
    }

    private nonisolated static func kept(_ page: URL) async -> UIImage? {
        await PhotoDisk.linkPhotos.data(for: page.absoluteString).flatMap { UIImage(data: $0) }
    }

    /// Off the main actor: the image provider answers on a queue of its own, and a
    /// main-actor closure called there traps (Swift 6).
    private nonisolated static func fetch(page: URL, image: URL?) async -> UIImage? {
        if let image, let (data, _) = try? await URLSession.shared.data(from: image), let found = UIImage(data: data) {
            return await found.byPreparingThumbnail(ofSize: CGSize(width: 684, height: 564)) ?? found
        }
        let provider = LPMetadataProvider()
        provider.timeout = 15
        guard let metadata = try? await provider.startFetchingMetadata(for: page),
              let imageProvider = metadata.imageProvider else { return nil }
        let found: UIImage? = await withCheckedContinuation { continuation in
            imageProvider.loadObject(ofClass: UIImage.self) { @Sendable object, _ in
                continuation.resume(returning: object as? UIImage)
            }
        }
        guard let found else { return nil }
        return await found.byPreparingThumbnail(ofSize: CGSize(width: 684, height: 564)) ?? found
    }
}
