// Glass Can
// A small always-on-top trash can for your Mac's screen. Throw things away without waiting for the Dock.
// https://github.com/MrJones390/GlassCan  ·  MIT License
//
//  • Drop files or folders on it  → they go to the Trash (through Finder, so "Put Back" works)
//  • Drop a disk on it            → the disk is ejected, same as the Dock
//  • Click it                     → opens the Trash
//  • Drag it                       → move it anywhere; it remembers the spot
//  • Right-click it               → Empty Trash, Liquid Glass, display, Open at Login, Quit
//  • Hides itself while a video or app is full screen

import Cocoa

private let bundleID = Bundle.main.bundleIdentifier ?? "io.github.glasscan.GlassCan"
private let appName = "Glass Can"
private let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

// Fill these in before publishing (build.sh checks they're set).
private let repoURL  = URL(string: "https://github.com/MrJones390/GlassCan")!
private let kofiURL  = URL(string: "https://ko-fi.com/MrJones390")!

// MARK: - Talking to Finder

/// Runs AppleScript through /usr/bin/osascript on a background queue,
/// so a busy Finder can never freeze the can.
enum Finder {
    private static let queue = DispatchQueue(label: "GlassCan.finder", qos: .userInitiated)

    struct Result {
        var ok: Bool
        var output: String
        var error: String
        var notAuthorized: Bool { error.contains("-1743") }
        var cancelledOrTimedOut: Bool { error.contains("-128") || error.contains("-1712") }
    }

    static func run(_ script: String, args: [String] = [], completion: (@MainActor (Result) -> Void)? = nil) {
        queue.async {
            let result = runSync(script, args: args)
            if let completion {
                Task { @MainActor in completion(result) }
            }
        }
    }

    static func onQueue(_ work: @escaping () -> Void) {
        queue.async(execute: work)
    }

    static func runSync(_ script: String, args: [String] = []) -> Result {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", script] + args
        let out = Pipe()
        let err = Pipe()
        task.standardOutput = out
        task.standardError = err
        do { try task.run() } catch {
            return Result(ok: false, output: "", error: "\(error)")
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        func text(_ d: Data) -> String {
            String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return Result(ok: task.terminationStatus == 0, output: text(outData), error: text(errData))
    }

    static let trashScript = """
    on run argv
        set theItems to {}
        repeat with p in argv
            set end of theItems to ((POSIX file (contents of p)) as alias)
        end repeat
        tell application "Finder" to delete theItems
        return ""
    end run
    """
    static let countScript = "tell application \"Finder\" to return (count of items of trash)"
    static let openScript = "tell application \"Finder\"\nactivate\nopen trash\nend tell"
    static let emptyScript = "tell application \"Finder\" to empty trash"
}

// MARK: - Moving things to the Trash

enum Trasher {
    /// Trashes the items. `done` gets `true` if Finder refused because it wasn't given permission.
    static func trash(_ urls: [URL], done: @escaping @MainActor (_ finderDenied: Bool) -> Void) {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        var viaFinder: [URL] = []
        var direct: [URL] = []
        var disks: [URL] = []

        for url in urls.map({ $0.standardizedFileURL }) {
            let path = url.path
            if path == "/" || path == home { continue }
            let parts = url.pathComponents
            if parts.contains(".Trash") || parts.contains(".Trashes") { continue }   // already in the Trash
            let v = try? url.resourceValues(forKeys: [.isVolumeKey, .isSymbolicLinkKey])
            if v?.isVolume == true {
                disks.append(url)
            } else if v?.isSymbolicLink == true {
                direct.append(url)        // Finder would resolve the link and trash its target instead
            } else {
                viaFinder.append(url)
            }
        }

        Finder.onQueue {
            var denied = false
            if !viaFinder.isEmpty {
                let r = Finder.runSync(Finder.trashScript, args: viaFinder.map(\.path))
                if !r.ok {
                    NSLog("Glass Can: Finder could not trash items (falling back)")
                    denied = r.notAuthorized
                    if !r.cancelledOrTimedOut {
                        // Use the system call for anything Finder left behind.
                        direct += viaFinder.filter { FileManager.default.fileExists(atPath: $0.path) }
                    }
                }
            }

            var trashedDirectly = false
            for url in direct {
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    trashedDirectly = true
                } catch {
                    NSLog("Glass Can: could not trash an item: \(error.localizedDescription)")
                }
            }
            for disk in disks {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: disk) } catch {
                    NSLog("Glass Can: could not eject a disk: \(error.localizedDescription)")
                }
            }

            let finderDenied = denied
            let playSound = trashedDirectly
            Task { @MainActor in
                if playSound { playTrashSound() }
                done(finderDenied)
            }
        }
    }

    @MainActor static func playTrashSound() {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif"
        NSSound(contentsOfFile: path, byReference: true)?.play()
    }
}

// MARK: - The can

final class TrashView: NSView {
    var onDrop: (([URL]) -> Void)?
    var onClick: (() -> Void)?
    var onHover: (() -> Void)?
    var contextMenu: (() -> NSMenu)?
    var onMoved: (() -> Void)?
    var showsGlass = true { didSet { applyGlass() } }
    /// A frosted-glass layer cut to the trash can's own shape, so the can itself looks like glass.
    private let glassView = NSVisualEffectView()
    private let glassIconOpacity: CGFloat = 0.3   // how much of the solid icon shows through the glass

    var isFull = false {
        didSet { if isFull != oldValue { updateImage() } }
    }

    private let imageView = PassiveImageView()
    private var isTargeted = false
    private var isHovering = false
    private var mouseDownInside = false
    private var mouseDownPoint = NSPoint.zero
    private var windowStartOrigin = NSPoint.zero
    private var didMove = false

    private let restInset: CGFloat = 10     // icon size at rest: 80 - 2*10 = 60 pt
    private let hoverInset: CGFloat = 7
    private let dropInset: CGFloat = 1      // grows while something is dragged over it

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Invisible to the eye (2% opacity) but solid enough for macOS to deliver drops
        // anywhere in the square, not just on the icon's pixels.
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.02).cgColor
        layer?.cornerRadius = 18


        imageView.wantsLayer = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.frame = bounds.insetBy(dx: restInset, dy: restInset)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 6
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        imageView.shadow = shadow
        glassView.material = .popover
        glassView.blendingMode = .behindWindow
        glassView.state = .active
        glassView.frame = imageView.frame
        addSubview(glassView)
        addSubview(imageView)
        updateImage()

        registerForDraggedTypes([.fileURL])
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // Every click and drop lands on this view, never on the image view inside it.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func updateImage() {
        let named = NSImage(named: isFull ? NSImage.trashFullName : NSImage.trashEmptyName)
        imageView.image = named ?? NSImage(systemSymbolName: isFull ? "trash.fill" : "trash",
                                           accessibilityDescription: "Trash")
        applyGlass()
    }

    private func applyGlass() {
        glassView.isHidden = !showsGlass
        imageView.alphaValue = showsGlass ? glassIconOpacity : 1
        if let icon = imageView.image?.copy() as? NSImage {
            icon.resizingMode = .stretch
            glassView.maskImage = icon
        }
    }

    private func setInset(_ inset: CGFloat, duration: TimeInterval = 0.15) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.allowsImplicitAnimation = true
            imageView.animator().frame = bounds.insetBy(dx: inset, dy: inset)
            glassView.animator().frame = bounds.insetBy(dx: inset, dy: inset)
        }
    }

    private func refreshLook() {
        setInset(isTargeted ? dropInset : (isHovering ? hoverInset : restInset))
    }

    /// Quick squash-and-pop so you can see the drop was swallowed.
    private func gulp() {
        setInset(restInset + 9, duration: 0.08)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.refreshLook()
        }
    }

    // Mouse

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        refreshLook()
        onHover?()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        refreshLook()
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { showMenu(event); return }
        mouseDownInside = true
        didMove = false
        mouseDownPoint = NSEvent.mouseLocation
        windowStartOrigin = window?.frame.origin ?? .zero
    }

    /// Dragging the can moves it; a click without movement opens the Trash.
    override func mouseDragged(with event: NSEvent) {
        guard mouseDownInside, let window else { return }
        let p = NSEvent.mouseLocation
        let dx = p.x - mouseDownPoint.x, dy = p.y - mouseDownPoint.y
        if !didMove && hypot(dx, dy) < 4 { return }
        didMove = true
        window.setFrameOrigin(NSPoint(x: windowStartOrigin.x + dx, y: windowStartOrigin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownInside = false; didMove = false }
        if didMove { onMoved?(); return }
        guard mouseDownInside, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }

    override func rightMouseDown(with event: NSEvent) { showMenu(event) }

    private func showMenu(_ event: NSEvent) {
        guard let menu = contextMenu?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    // Drag and drop

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        let objects = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL]) ?? []
    }

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        let mask = info.draggingSourceOperationMask
        for op: NSDragOperation in [.move, .generic, .copy] where mask.contains(op) { return op }
        return []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !fileURLs(sender).isEmpty else { return [] }
        let op = operation(sender)
        isTargeted = !op.isEmpty
        refreshLook()
        return op
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURLs(sender).isEmpty ? [] : operation(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargeted = false
        refreshLook()
    }


    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(sender)
        guard !urls.isEmpty else { return false }
        // Let the drag finish first; Finder is the drag source and has to be free to do the trashing.
        DispatchQueue.main.async { [weak self] in self?.onDrop?(urls) }
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        isTargeted = false
        gulp()
    }
}

/// Shows the icon but never takes part in drags or clicks.
final class PassiveImageView: NSImageView {
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: FloatingPanel!
    private var can: TrashView!
    private var pollInFlight = false
    private var warnedAboutPermission = false
    private var hiddenForFullScreen = false
    private let defaults = UserDefaults.standard
    private let size: CGFloat = 80
    private let margin: CGFloat = 6
    private let dockClearance: CGFloat = 84   // sit just above where the auto-hidden Dock pops up

    func applicationDidFinishLaunching(_ notification: Notification) {
        let me = ProcessInfo.processInfo.processIdentifier
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains(where: { $0.processIdentifier != me }) {
            NSApp.terminate(nil)
            return
        }

        can = TrashView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        can.onDrop = { [weak self] urls in self?.trash(urls) }
        can.onClick = { Finder.run(Finder.openScript) }
        can.onHover = { [weak self] in self?.refreshTrashState() }
        can.contextMenu = { [weak self] in self?.makeMenu() ?? NSMenu() }
        can.onMoved = { [weak self] in self?.savePosition() }
        can.showsGlass = defaults.object(forKey: "Glass") as? Bool ?? true

        panel = FloatingPanel(contentRect: can.frame,
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = false
        panel.contentView = can
        panel.alphaValue = 1.0
        placePanel()
        panel.orderFrontRegardless()

        NotificationCenter.default.addObserver(self, selector: #selector(placePanel),
                                               name: NSApplication.didChangeScreenParametersNotification,
                                               object: nil)
        Timer.scheduledTimer(timeInterval: 10, target: self, selector: #selector(refreshTrashState),
                             userInfo: nil, repeats: true)
        refreshTrashState()

        // Get out of the way of full-screen videos and apps.
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(checkFullScreen), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        ws.addObserver(self, selector: #selector(checkFullScreen), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(checkFullScreen), userInfo: nil, repeats: true)
        checkFullScreen()

        if !defaults.bool(forKey: "LoginItemConfigured") {
            defaults.set(true, forKey: "LoginItemConfigured")
            setOpenAtLogin(true)
        }
    }

    // Position

    private func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        if let name = defaults.string(forKey: "Screen"),
           let match = screens.first(where: { $0.localizedName == name }) {
            return match
        }
        return screens.first      // the display with the menu bar
    }

    @objc private func placePanel() {
        let screens = NSScreen.screens
        if defaults.object(forKey: "PosX") != nil {
            let saved = NSPoint(x: defaults.double(forKey: "PosX"), y: defaults.double(forKey: "PosY"))
            let rect = NSRect(origin: saved, size: NSSize(width: size, height: size))
            if let screen = screens.first(where: { $0.visibleFrame.intersects(rect) }) {
                panel.setFrameOrigin(clamp(saved, to: screen.visibleFrame))
                return
            }
        }
        guard let screen = targetScreen() else { return }
        let vf = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: vf.maxX - size - margin, y: vf.minY + margin))
    }

    private func clamp(_ p: NSPoint, to vf: NSRect) -> NSPoint {
        NSPoint(x: min(max(p.x, vf.minX), vf.maxX - size), y: min(max(p.y, vf.minY), vf.maxY - size))
    }

    /// Remembers where you dragged the can, nudging it back on screen if it hangs off an edge.
    private func savePosition() {
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screens = NSScreen.screens
        let screen = screens.first(where: { $0.frame.contains(center) }) ?? screens.first
        let fixed = screen.map { clamp(panel.frame.origin, to: $0.visibleFrame) } ?? panel.frame.origin
        panel.setFrameOrigin(fixed)
        defaults.set(Double(fixed.x), forKey: "PosX")
        defaults.set(Double(fixed.y), forKey: "PosY")
    }

    @objc private func toggleGlass() {
        can.showsGlass.toggle()
        defaults.set(can.showsGlass, forKey: "Glass")
    }

    @objc private func moveToCorner() {
        defaults.removeObject(forKey: "PosX")
        defaults.removeObject(forKey: "PosY")
        placePanel()
    }

    // Full screen

    /// Hides the can while the frontmost app has a window filling the can's whole display
    /// (a full-screen video, game or app), and brings it back afterwards.
    @objc private func checkFullScreen() {
        guard let screen = panel.screen ?? targetScreen(),
              let primary = NSScreen.screens.first,
              let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let f = screen.frame
        // Window bounds use top-left coordinates measured from the main display.
        let display = CGRect(x: f.minX, y: primary.frame.maxY - f.maxY, width: f.width, height: f.height)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let covered = windows.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == front,
                  ((w[kCGWindowLayer as String] as? Int) ?? 1) <= 0,   // 0 = app window, -1 = full-screen backdrop
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: dict) else { return false }
            return b.insetBy(dx: -1, dy: -1).contains(display)
        }
        guard covered != hiddenForFullScreen else { return }
        hiddenForFullScreen = covered
        if covered { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
    }

    // Trash state

    @objc private func refreshTrashState() {
        guard !pollInFlight else { return }
        pollInFlight = true
        Finder.run(Finder.countScript) { [weak self] r in
            guard let self else { return }
            self.pollInFlight = false
            if r.ok, let n = Int(r.output) { self.can.isFull = n > 0 }
        }
    }

    private func trash(_ urls: [URL]) {
        can.isFull = true
        Trasher.trash(urls) { [weak self] denied in
            guard let self else { return }
            self.refreshTrashState()
            if denied && !self.warnedAboutPermission {
                self.warnedAboutPermission = true
                self.explainPermission()
            }
        }
    }

    private func explainPermission() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Let Glass Can use Finder"
        alert.informativeText = "Your items were moved to the Trash, but “Put Back” won’t work for them until Glass Can is allowed to control Finder. Turn on Finder under Glass Can in System Settings › Privacy & Security › Automation."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    // Menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(item("Open Trash", #selector(openTrash)))
        menu.addItem(item("Empty Trash…", #selector(emptyTrash)))
        menu.addItem(.separator())

        let screens = NSScreen.screens
        if screens.count > 1 {
            let sub = NSMenu()
            let current = targetScreen()?.localizedName
            for (i, screen) in screens.enumerated() {
                let it = item(screen.localizedName, #selector(chooseScreen(_:)))
                it.tag = i
                it.state = screen.localizedName == current ? .on : .off
                sub.addItem(it)
            }
            let holder = NSMenuItem(title: "Show On", action: nil, keyEquivalent: "")
            holder.submenu = sub
            menu.addItem(holder)
        }

        if #available(macOS 26, *) {
            let glass = item("Liquid Glass", #selector(toggleGlass))
            glass.state = can.showsGlass ? .on : .off
            menu.addItem(glass)
        }
        menu.addItem(item("Move to Bottom-Right Corner", #selector(moveToCorner)))
        let login = item("Open at Login", #selector(toggleOpenAtLogin))
        login.state = isOpenAtLogin ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(item("Support Glass Can on Ko-fi…", #selector(openDonate)))
        menu.addItem(item("About Glass Can", #selector(showAbout)))
        menu.addItem(item("Quit Glass Can", #selector(quit)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        it.target = self
        return it
    }

    @objc private func openTrash() { Finder.run(Finder.openScript) }

    @objc private func openDonate() { NSWorkspace.shared.open(kofiURL) }

    @objc private func showAbout() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "\(appName) \(appVersion)"
        alert.informativeText = "A trash can that floats on your screen, so you can throw things away without waiting for the Dock.\n\nFree and open source. If it saves you time, a small donation keeps it going."
        if let icon = NSImage(named: NSImage.trashFullName) { alert.icon = icon }
        alert.addButton(withTitle: "Donate on Ko-fi")
        alert.addButton(withTitle: "View on GitHub")
        alert.addButton(withTitle: "Close")
        switch alert.runModal() {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(kofiURL)
        case .alertSecondButtonReturn: NSWorkspace.shared.open(repoURL)
        default: break
        }
    }

    @objc private func emptyTrash() {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Are you sure you want to permanently erase the items in the Trash?"
        alert.informativeText = "You can’t undo this action."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Finder.run(Finder.emptyScript) { [weak self] _ in self?.refreshTrashState() }
    }

    @objc private func chooseScreen(_ sender: NSMenuItem) {
        let screens = NSScreen.screens
        guard screens.indices.contains(sender.tag) else { return }
        defaults.set(screens[sender.tag].localizedName, forKey: "Screen")
        moveToCorner()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // Open at login (a LaunchAgent in ~/Library/LaunchAgents)

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(bundleID).plist")
    }

    private var isOpenAtLogin: Bool { FileManager.default.fileExists(atPath: launchAgentURL.path) }

    @objc private func toggleOpenAtLogin() { setOpenAtLogin(!isOpenAtLogin) }

    private func setOpenAtLogin(_ on: Bool) {
        if on {
            let plist: [String: Any] = [
                "Label": bundleID,
                "ProgramArguments": ["/usr/bin/open", "-g", "-a", Bundle.main.bundlePath],
                "RunAtLoad": true,
                "LimitLoadToSessionType": "Aqua",
            ]
            do {
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try FileManager.default.createDirectory(at: launchAgentURL.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try data.write(to: launchAgentURL)
            } catch {
                NSLog("Glass Can: could not set up Open at Login: \(error)")
            }
        } else {
            try? FileManager.default.removeItem(at: launchAgentURL)
        }
    }
}

// MARK: - Main

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
