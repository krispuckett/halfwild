import CoreGraphics

/// Where the Dynamic Island sits, worked out from public geometry, since iOS has no public API
/// for its frame. A phone with an island has a top safe area of 59 points or more (a notch is
/// shorter); its island is about 125 by 37 points, centered, with its bottom about 11 points
/// above the top of the safe area. That lands within a point of the island on every island phone
/// measured, from the iPhone 14 Pro to the 17 Pro. Without an island it's nil, and nothing is
/// drawn in its place.
enum IslandGeometry {
    static let size = CGSize(width: 125, height: 37)
    /// The shortest top safe area of a phone with an island.
    static let islandSafeTop: CGFloat = 59

    /// The island in a full-screen view `width` wide, whose top safe area is `safeTop`.
    static func island(width: CGFloat, safeTop: CGFloat) -> CGRect? {
        guard safeTop >= islandSafeTop else { return nil }
        let top = max(11, safeTop - 48)
        return CGRect(x: (width - size.width) / 2, y: top, width: size.width, height: size.height)
    }
}
