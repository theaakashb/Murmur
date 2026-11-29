import AppKit
import SwiftUI

// The call offer and tips share this card spot above the bubble.

extension FloatingPanel {
    /// A card at the bubble's spot, 340 points wide (narrower on a small display) and as tall as its content.
    func showCard<Content: View>(_ content: Content) {
        let frame = BubbleGeometry(screen: nil).frame
        let width = min(340, max(220, frame.width - 32))
        let host = NSHostingView(rootView: content.frame(width: width))
        contentView = host
        setFrame(NSRect(x: frame.midX - width / 2, y: frame.minY + 24, width: width, height: host.fittingSize.height), display: true)
        orderFrontRegardless()
    }
}
