import AppKit
import Combine

/// Draw the whole item as a template so AppKit can tint each display's menu bar independently.
@MainActor
final class MenuBarLyricsRenderer {
    private static let textOrigin: CGFloat = 16 + 5 // Symbol width and spacing.

    let text: String?
    private let icon: NSImage?
    private let width: CGFloat
    private let scrollingLine: LyricLine?
    private var anchorSubscription: AnyCancellable?
    private var animation: AnyCancellable?
    private var lastOffset: CGFloat?

    init?(
        icon: String, track: Track, provider: DesktopLyricsLineProvider,
        state: DesktopLyricsLineProvider.DisplayState, settings: MenuBarLyricsSettings,
        keepWidthWhileLoading: Bool
    ) {
        self.icon = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        width = settings.width - 12 // Six points of padding on either side.
        let rawText: String
        if provider.loadedTrackId == track.id, case .lyrics(let lines) = state {
            rawText = lines.current.text
            scrollingLine = settings.scroll ? lines.current : nil
        } else if settings.showTrack {
            rawText = [track.title, track.displayArtist].filter { !$0.isEmpty }.joined(separator: " – ")
            scrollingLine = nil
        } else {
            // Playback notifications can precede the queued track change. Keep the
            // icon in place without showing the outgoing lyrics during either phase.
            guard keepWidthWhileLoading, provider.loadedTrackId != track.id || state == .loading else { return nil }
            text = nil
            scrollingLine = nil
            return
        }
        let singleLine = rawText.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard !singleLine.isEmpty else { return nil }
        text = singleLine
    }

    func display(on button: NSStatusBarButton, provider: DesktopLyricsLineProvider) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let label = NSAttributedString(string: text ?? "", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .paragraphStyle: style
        ])
        let size = label.size()
        let visibleWidth = width - Self.textOrigin
        guard let scrollingLine, size.width > visibleWidth else {
            button.image = image(label: label, size: size, offset: 0, overflow: 0)
            return
        }

        let overflow = size.width - visibleWidth
        let update: (KaraokePlaybackTimeAnchor) -> Void = { [weak self, weak button] anchor in
            guard let self, let button else { return }
            let distance = DesktopLyricsScroll.distance(
                for: scrollingLine, at: anchor.time(at: .now, upperBound: nil), isTimed: true,
                textWidth: size.width, visibleWidth: visibleWidth
            )
            let offset = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                ? DesktopLyricsScroll.pagedDistance(distance, textWidth: size.width, visibleWidth: visibleWidth)
                : distance
            if offset != self.lastOffset {
                self.lastOffset = offset
                button.image = self.image(label: label, size: size, offset: offset, overflow: overflow)
            }
            if !anchor.isPlaying || distance >= overflow { self.animation = nil }
        }
        anchorSubscription = provider.$playbackAnchor.sink { [weak self, weak provider] anchor in
            guard let self else { return }
            if anchor.isPlaying && self.animation == nil {
                self.animation = Timer.publish(every: 1.0 / 30, on: .main, in: .common)
                    .autoconnect().sink { _ in
                        if let provider { update(provider.playbackAnchor) }
                    }
            }
            update(anchor)
        }
    }

    private func image(label: NSAttributedString, size: NSSize, offset: CGFloat, overflow: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: width, height: 18), flipped: false) { [icon, x = Self.textOrigin] bounds in
            icon?.draw(in: NSRect(x: 0, y: 1, width: 16, height: 16))
            guard label.length > 0 else { return true }
            let viewport = NSRect(x: x, y: 0, width: bounds.width - x, height: bounds.height)
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.clip(to: viewport)
            label.draw(in: NSRect(x: viewport.minX - offset, y: floor(bounds.midY - size.height / 2),
                                  width: viewport.width + overflow, height: size.height))
            if overflow > 0 {
                context.setBlendMode(.destinationIn)
                let fade = min(9, viewport.width * 0.15)
                let gradient = NSGradient(starting: .clear, ending: .black)
                if offset > 0 {
                    gradient?.draw(in: viewport.divided(atDistance: fade, from: .minXEdge).slice, angle: 0)
                }
                if offset < overflow {
                    gradient?.draw(in: viewport.divided(atDistance: fade, from: .maxXEdge).slice, angle: 180)
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
