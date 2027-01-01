import AppKit
import PaperEngine

/// The prototype's Browser Chrome patch, not the editor window's toolbar. The address
/// is just text from the graph; neither displaying it nor pressing a button navigates.
final class ViewerBrowserBar: NSView {
    static let height: CGFloat = 38
    private weak var viewer: ViewerView?
    let back = NSButton()
    let forward = NSButton()
    let address = NSTextField(labelWithString: "")

    init(viewer: ViewerView) {
        self.viewer = viewer
        super.init(frame: .zero)
        clipsToBounds = true
        for (button, symbol, label) in [(back, "chevron.backward", "Back"), (forward, "chevron.forward", "Forward")] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.target = self
            button.action = #selector(press(_:))
            addSubview(button)
        }
        address.isBezeled = true
        address.bezelStyle = .roundedBezel
        address.drawsBackground = true
        address.backgroundColor = .textBackgroundColor
        address.alignment = .center
        address.lineBreakMode = .byTruncatingMiddle
        address.usesSingleLineMode = true
        address.setAccessibilityLabel("Address")
        addSubview(address)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ chrome: OrigamiBrowserChrome) {
        back.isEnabled = chrome.enableBack
        forward.isEnabled = chrome.enableForward
        if address.stringValue != chrome.url {
            address.stringValue = chrome.url
            address.toolTip = chrome.url
        }
    }

    @objc private func press(_ sender: NSButton) {
        guard superview != nil, !isHiddenOrHasHiddenAncestor, sender.isEnabled else { return }
        viewer?.pressBrowserButton(back: sender === back)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }

    override func layout() {
        super.layout()
        let inset = min(8, bounds.width / 16)
        let side = min(28, bounds.width / 4)
        back.frame = NSRect(x: inset, y: 0, width: side, height: bounds.height)
        forward.frame = back.frame.offsetBy(dx: side, dy: 0)
        let left = forward.frame.maxX + inset
        let width = min(560, bounds.width - left - inset, max(180, bounds.width - 2 * left))
        let height = min(address.intrinsicContentSize.height, bounds.height)
        address.frame = NSRect(x: max(left, (bounds.width - width) / 2), y: (bounds.height - height) / 2,
                               width: width, height: height)
    }
}
