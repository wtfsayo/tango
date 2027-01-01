import AppKit
import PaperEngine
import PaperHost

/// Only the live Mac Viewer can show this sheet. Approval is for one immutable
/// address, not a patch or a site. No document, script or replay can press Open.
final class ViewerURLReview {
    private var sheet: NSAlert?
    private var reviewing: OrigamiOpenURL.Request?

    static func destination(_ address: String) -> URL? {
        // Don't repair input. The ASCII string in the sheet must be exactly the
        // absolute URL handed to macOS, including its query and fragment.
        guard address.utf8.prefix(4097).count <= 4096,
              address.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 }),
              address.prefix(8).lowercased() == "https://",
              let url = URL(string: address, encodingInvalidCharacters: false),
              url.absoluteString == address, url.user == nil, url.password == nil,
              let host = url.host(percentEncoded: true), host.utf8.count <= 253,
              PrototypeNetwork.restrictedRefusal(for: url) == nil else { return nil }
        let authority = address.dropFirst(8).prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard authority == host || authority == host + ":443" else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.last?.allSatisfy(\.isLetter) == true, labels.allSatisfy({ label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }) else { return nil }
        return url
    }

    func cancel(in viewer: ViewerView) {
        viewer.runtime.openURLs.cancel()
        reviewing = nil
        if let sheet {
            self.sheet = nil
            sheet.window.sheetParent?.endSheet(sheet.window, returnCode: .cancel)
        }
    }

    func presentIfNeeded(in viewer: ViewerView) {
        let runtime = viewer.runtime
        let request = runtime.openURLs.review
        if let reviewing {
            if request != reviewing || !viewer.canReviewExternalAction { cancel(in: viewer) }
            return
        }
        guard let request else { return }
        guard viewer.canReviewExternalAction, let window = viewer.window, window.attachedSheet == nil,
              let url = Self.destination(request.address) else {
            runtime.completeOpenURL(request, opened: false)
            return
        }
        let alert = Self.alert(for: url)
        sheet = alert
        reviewing = request
        alert.beginSheetModal(for: window) { [weak self, weak viewer, weak window] response in
            guard let self, let viewer, reviewing == request else { return }
            sheet = nil
            reviewing = nil
            guard runtime.openURLs.review == request else { return }
            let approved = response == .alertSecondButtonReturn && window != nil && viewer.window === window
                && viewer.canReviewExternalAction
            runtime.completeOpenURL(request, opened: approved && NSWorkspace.shared.open(url))
        }
    }

    static func alert(for url: URL) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Open this link outside Tango?"
        alert.informativeText = "The prototype wants to open \(url.host(percentEncoded: true) ?? "") on your Mac. Review the full address first."
        // Plain, selectable and scrollable. No clickable links or automatic data detection.
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 110))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        text.isEditable = false
        text.isRichText = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.isVerticallyResizable = true
        text.autoresizingMask = .width
        text.textContainer?.widthTracksTextView = true
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.string = url.absoluteString
        text.setAccessibilityLabel("Full address")
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Open Link").keyEquivalent = ""
        return alert
    }
}
