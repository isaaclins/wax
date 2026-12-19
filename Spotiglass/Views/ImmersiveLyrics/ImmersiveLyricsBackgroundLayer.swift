import AppKit
import MusicKit
import SwiftUI

struct ImmersiveLyricsBackgroundLayer: View {
    let reduceTransparency: Bool
    let albumArtURL: URL?

    /// A look of your own (#1205) darkens the cover with its own deep shade instead of black, so
    /// the lyrics stay light on dark and take the look's colors.
    @Environment(\.waxCustomLook) private var look

    private var base: Color { shades.first ?? .black }

    /// The look's colors at a deep shade, main first; black with the Wax look.
    private var shades: [Color] {
        guard let look else { return [.black] }
        return look.colors.map { Color(nsColor: LookOKLCH.nsColor(lightness: 0.16, color: $0, cap: 0.06)) }
    }

    /// The darkening over the cover, corner to corner as on the window: with two or three colors
    /// it runs through them, as the window's tint does.
    private var veil: [Color] {
        let opacities = [0.5, 0.78, 0.88]
        return opacities.indices.map { index in
            let share = Double(index) / Double(opacities.count - 1)
            let color = shades[min(shades.count - 1, Int((share * Double(shades.count - 1)).rounded()))]
            return color.opacity(opacities[index])
        }
    }

    var body: some View {
        Group {
            if reduceTransparency {
                base
            } else {
                ZStack {
                    if let url = albumArtURL {
                        ImmersiveBlurredArtwork(url: url)
                    } else {
                        base
                    }

                    LinearGradient(
                        colors: veil,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
        }
        .overlay { LookGrainLayer(amount: look?.grain ?? 0) }
    }
}

// MARK: - Blurred album backdrop (bounded cost)

/// Full-bleed blurred artwork: small source bitmap + moderate blur radius, then scale to fill.
/// Cheaper than blurring a 1600pt tile at r≈36 (previous approach).
struct ImmersiveBlurredArtwork: View {
    let url: URL
    /// Apple Music library covers (`musicKit://`) can't be downloaded; only MusicKit can draw
    /// them, so the backdrop draws those with `ArtworkImage` instead of the loader (#448).
    let musicKitArtwork: Artwork?
    /// Draws a library cover at the given edge. MusicKit's `ArtworkImage` in the app; tests
    /// pass a stand-in, because MusicKit draws nothing for a made-up artwork.
    typealias MusicKitCover = (Artwork, CGFloat) -> AnyView
    private let musicKitCover: MusicKitCover

    /// After optional downscale, this is the raster size SwiftUI blurs (not window size).
    private let blurredTileSize: CGFloat = 1_024
    private let blurRadius: CGFloat = 24
    @StateObject private var artworkLoader: ArtworkImageLoader

    /// The edge the cover is downscaled to before blurring; it is fetched at about this size.
    private static let blurSourceMaxEdge: CGFloat = 576

    init(
        url: URL,
        initialImage: NSImage? = nil,
        registry: AppleMusicArtworkRegistry = .shared,
        musicKitCover: @escaping MusicKitCover = { artwork, edge in
            AnyView(ArtworkImage(artwork, width: edge, height: edge))
        }
    ) {
        musicKitArtwork = Self.musicKitArtwork(for: url, registry: registry)
        self.musicKitCover = musicKitCover
        let url = ArtworkRequest.url(url, points: Self.blurSourceMaxEdge, scale: 1, registry: registry)
        self.url = url
        _artworkLoader = StateObject(
            wrappedValue: ArtworkImageLoader(
                initialImage: initialImage,
                initialURL: initialImage == nil ? nil : url,
                imageTransformer: { image in
                    Self.downscaledForBlur(image, maxEdge: Self.blurSourceMaxEdge)
                }
            )
        )
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                if let musicKitArtwork {
                    // Drawn at the same small size a downloaded cover is downscaled to, then
                    // scaled to the tile, so the blur costs what it does for any other cover.
                    // MusicKit draws nothing for a cover it can't load; black shows through.
                    Color.black
                    blurredTile(
                        musicKitCover(musicKitArtwork, Self.blurSourceMaxEdge)
                            // MusicKit multiplies the size by the screen scale; at 1 it asks
                            // for 576 px on a Retina screen too, not 1152.
                            .environment(\.displayScale, 1)
                            .scaleEffect(blurredTileSize / Self.blurSourceMaxEdge),
                        filling: size
                    )
                } else if let image = artworkLoader.image {
                    blurredTile(
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.medium)
                            .scaledToFill(),
                        filling: size
                    )
                } else {
                    Color.black
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .task(id: url.absoluteString) {
            await artworkLoader.load(for: Self.downloadURL(for: url))
        }
    }

    /// The URL the loader downloads for `url`. A `musicKit://` cover can't be downloaded, also
    /// when MusicKit no longer knows it, so it isn't tried; loading nothing drops the last song's
    /// cover.
    // Internal so tests can check that a library cover is never handed to the downloader.
    static func downloadURL(for url: URL) -> URL? {
        AppleMusicArtworkRegistry.needsMusicKit(url) ? nil : url
    }

    /// Blur is computed on a fixed tile, then scaled up to **aspect-fill** the window.
    /// Without this, a ~1024pt tile centered in an ultrawide/tall window leaves black gutters;
    /// scaling mirrors “stretching” the artwork into the sides instead of empty black.
    private func blurredTile(_ cover: some View, filling target: CGSize) -> some View {
        cover
            .frame(width: blurredTileSize, height: blurredTileSize)
            .compositingGroup()
            .blur(radius: blurRadius)
            .scaleEffect(
                Self.coverScaleForBlurredBackdrop(
                    tile: blurredTileSize,
                    blurRadius: blurRadius,
                    target: target
                ))
    }

    /// The MusicKit artwork to draw for `url`, or nil when `url` is a plain cover to download.
    // Internal so tests can check which way a library cover is drawn.
    static func musicKitArtwork(for url: URL, registry: AppleMusicArtworkRegistry) -> Artwork? {
        guard AppleMusicArtworkRegistry.needsMusicKit(url) else { return nil }
        return registry.artwork(for: url)
    }

    /// Minimum uniform scale so the blurred tile (plus fringe from `blurRadius`) covers `target` without letterboxing.
    // Internal so tests can verify the aspect-fill policy without relying on view inspection.
    static func coverScaleForBlurredBackdrop(tile: CGFloat, blurRadius: CGFloat, target: CGSize) -> CGFloat {
        let fringe = blurRadius * 2.5
        let eff = tile + fringe
        guard eff > 0, target.width > 0, target.height > 0 else { return 1 }
        let sx = target.width / eff
        let sy = target.height / eff
        return max(sx, sy, 1)
    }

    // Internal so tests can exercise both the pass-through and rasterization paths directly.
    static func downscaledForBlur(_ image: NSImage, maxEdge: CGFloat) -> NSImage {
        let s = image.size
        let w = s.width
        let h = s.height
        guard w > 0, h > 0 else { return image }
        let maxSide = max(w, h)
        guard maxSide > maxEdge else { return image }
        let scale = maxEdge / maxSide
        let nw = max(1, floor(w * scale))
        let nh = max(1, floor(h * scale))
        let out = NSImage(size: NSSize(width: nw, height: nh))
        out.lockFocus()
        if let ctx = NSGraphicsContext.current {
            ctx.imageInterpolation = .medium
        }
        image.draw(
            in: NSRect(x: 0, y: 0, width: nw, height: nh),
            from: NSRect(x: 0, y: 0, width: w, height: h),
            operation: .copy,
            fraction: 1
        )
        out.unlockFocus()
        return out
    }
}
