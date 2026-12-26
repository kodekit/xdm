import AppKit

/// Lets buttons and menu items run a closure.
@MainActor
final class Handler: NSObject {
    fileprivate static var key: UInt8 = 0
    private let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
    @objc func run(_ sender: Any?) { body() }
}

extension NSControl {
    @discardableResult
    func whenUsed(_ body: @escaping () -> Void) -> Self {
        let handler = Handler(body)
        objc_setAssociatedObject(self, &Handler.key, handler, .OBJC_ASSOCIATION_RETAIN)
        (target, action) = (handler, #selector(Handler.run(_:)))
        return self
    }
}

@MainActor
extension NSMenuItem {
    convenience init(_ title: String, key: String = "", _ body: @escaping () -> Void) {
        let handler = Handler(body)
        self.init(title: title, action: #selector(Handler.run(_:)), keyEquivalent: key)
        target = handler
        representedObject = handler // `target` alone would not keep it
    }
}

extension NSAlert {
    convenience init(_ title: String, _ text: String, buttons: [String] = []) {
        self.init()
        (messageText, informativeText) = (title, text)
        for title in buttons { addButton(withTitle: title) }
    }
}

extension NSImage {
    @MainActor
    static func symbol(_ name: String, _ description: String? = nil) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: description) ?? NSImage()
    }
}

extension NSGridRow {
    /// For rows whose content is no text and has no baseline to line up with.
    @MainActor
    func center() { (rowAlignment, yPlacement) = (.none, .center) }
}

@MainActor
func note(_ text: String) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    label.textColor = .secondaryLabelColor
    label.isSelectable = false
    return label
}

/// Shows a folder and lets the user pick another one.
@MainActor
final class FolderChooser: NSStackView {
    private(set) var folder: URL
    private let icon = NSImageView(), label = NSTextField(labelWithString: "")
    private let onChange: (URL) -> Void

    init(_ folder: URL, onChange: @escaping (URL) -> Void = { _ in }) {
        (self.folder, self.onChange) = (folder, onChange)
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        icon.image = .symbol("folder.fill")
        icon.contentTintColor = .controlAccentColor
        icon.setAccessibilityElement(false)
        setViews([icon, label, NSButton(title: "Choose…", target: nil, action: nil).whenUsed { [weak self] in self?.choose() }], in: .leading)
        show()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func show() {
        label.stringValue = (folder.path as NSString).abbreviatingWithTildeInPath
        label.toolTip = folder.path
    }

    private func choose() {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories) = (false, true, true)
        panel.prompt = "Choose"
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        show()
        onChange(url)
    }
}
