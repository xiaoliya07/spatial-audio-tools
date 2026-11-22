import AppKit
import SwiftUI

/// The split view owns column sizes. Live SwiftUI content must not publish
/// new intrinsic/minimum sizes back into AppKit's constraint update pass.
struct SplitColumnHost<Content: View>: NSViewRepresentable {
    let content: Content
    var idealSize = CGSize(width: 760, height: 680)
    var extendsUnderTitlebar = false

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.safeAreaRegions = extendsUnderTitlebar ? [] : .all
        return host
    }

    func updateNSView(_ host: NSHostingView<Content>, context: Context) {
        host.safeAreaRegions = extendsUnderTitlebar ? [] : .all
        host.rootView = content
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSHostingView<Content>, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? idealSize.width, height: proposal.height ?? idealSize.height)
    }
}
