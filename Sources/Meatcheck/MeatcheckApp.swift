import AppKit
import SwiftUI

@main
struct MeatcheckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene { Settings { EmptyView() } }
}

final class TransparentPetHost<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
}

final class BuddyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    let store = AppStore()
    private var panel: BuddyPanel!
    private var details: NSWindow?
    private var statusItem: NSStatusItem!
    private let summary = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configureMainMenu()
        panel = BuddyPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 132),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Meatcheck"
        panel.isFloatingPanel = true; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.level = store.data.alwaysOnTop ? .floating : .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.setFrameAutosaveName("MeatcheckPet")
        let host = TransparentPetHost(rootView: PetView(store: store, toggleSummary: { [weak self] in self?.toggleSummary() }, contextMenu: { [weak self] in self?.makePetMenu() ?? NSMenu() }))
        host.wantsLayer = true; host.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = host
        let restored = panel.setFrameUsingName("MeatcheckPet")
        panel.setContentSize(NSSize(width: 120, height: 132))
        if !restored, let screen = NSScreen.main {
            let area = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: area.maxX - 154, y: area.minY + 28))
        }
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame.insetBy(dx: 20, dy: 20)) }) { panel.center() }
        summary.behavior = .semitransient; summary.animates = false; summary.delegate = self
        let summaryHost = NSHostingController(rootView: PetSummaryView(store: store, showDetails: { [weak self] tab in self?.showDetails(tab) }))
        // The popover follows the view's size, so it grows when the test expands inline.
        summaryHost.sizingOptions = [.preferredContentSize]
        summary.contentViewController = summaryHost
        panel.orderFrontRegardless()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.menuBarIcon()
        statusItem.button?.toolTip = "Meatcheck — show or hide your desktop buddy"
        statusItem.button?.target = self; statusItem.button?.action = #selector(statusClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        store.onChooseProject = { [weak self] in self?.showDetails(.projects) }
        store.onShowDetails = { [weak self] tab in self?.showDetails(tab) }
        store.onProjectChosen = { [weak self] in self?.details?.close() }
        store.onPinChanged = { [weak self] pinned in self?.panel.level = pinned ? .floating : .normal }
        store.onSummaryChanged = { [weak self] in
            DispatchQueue.main.async { self?.resizeSummary() }
        }
        store.startTimers()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--smoke-test") { runSmokeTest() }
        #endif
    }
    #if DEBUG
    private func runSmokeTest() {
        Task { @MainActor in
            await store.refresh(forceGit: true)
            precondition(panel.isVisible && panel.isFloatingPanel && panel.canBecomeKey, "Floating panel setup failed")
            precondition(statusItem.button != nil, "Menu bar item missing")
            precondition(!panel.isOpaque && !panel.hasShadow && panel.frame.width == 120 && panel.frame.height == 132, "Pet window must be compact and transparent")
            precondition(summary.contentViewController != nil, "Click summary missing")
            guard let change = store.changes.first else { fatalError("Smoke fixture has no Git changes") }
            await store.markReviewed(change)
            precondition(store.session?.isReviewed(change) == true, "Review did not save")
            store.requestCheck(file: change.path)
            guard let check = store.session?.pendingCheck else { fatalError("Understanding check missing") }
            store.saveCheck(check.id, answer: "The operation must be atomic; simultaneous retries are the edge case to verify.")
            precondition(store.session?.answeredCheckCount ?? 0 > 0, "Explanation did not save")
            if ProcessInfo.processInfo.arguments.contains("--chat-smoke-test") {
                store.setConversationEnabled(true)
                // Explicit refresh follows the opt-in task once it has entered the actor.
                await Task.yield()
                for _ in 0..<20 where store.conversation == nil {
                    await store.refreshConversation(force: true)
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                precondition(store.conversation?.complete == true, "Chat history incomplete")
                precondition(store.conversation?.mood == .driving, "Fixture reasoning not detected")
                store.pause()
                precondition(store.mood == .paused, "Pause must override conversation color")
                if let id = store.conversation?.messages.first?.id {
                    store.excludeConversationMessage(id)
                    await Task.yield()
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    await store.refreshConversation(force: true)
                    precondition(store.conversation?.excludedCount == 1, "Message exclusion did not apply")
                }
                store.setConversationEnabled(false)
                precondition(store.conversation == nil, "Disabling must clear excerpts")
                store.setConversationEnabled(true)
                await Task.yield()
            }
            let savedHistory = try! Data(contentsOf: store.dataDirectory.appendingPathComponent("history.json"))
            let actualMood = store.mood, wasPaused = store.paused
            let actualMessages = store.conversation?.messages
            for preview in PetPreview.allCases {
                store.previewColor(preview)
                precondition(store.petMood == preview.mood, "Preview color not applied")
                precondition(store.mood == actualMood && store.paused == wasPaused, "Preview changed real state")
                precondition(store.conversation?.messages == actualMessages, "Preview changed conversation evidence")
                precondition(try! Data(contentsOf: store.dataDirectory.appendingPathComponent("history.json")) == savedHistory, "Preview wrote to tracking history")
            }
            precondition(AppStore().demoJuice == nil, "Preview must not survive app restart")
            store.endPreview()
            precondition(store.petMood == actualMood, "Exiting preview did not restore real color")
            showDetails(.evidence)
            precondition(details?.contentView != nil, "Evidence window missing")
            let restored = AppStore()
            precondition(restored.paused, "A restored store stays paused until its timers start")
            precondition(restored.session?.isReviewed(change) == true, "Review did not persist")
            precondition(restored.session?.answeredCheckCount ?? 0 > 0, "Explanation did not persist")
            if ProcessInfo.processInfo.arguments.contains("--chat-smoke-test") {
                precondition(restored.conversationEnabled, "Project opt-in did not persist")
                precondition(!restored.data.excludedConversationMessages.isEmpty, "Exclusion hash did not persist")
            }
            print("Native smoke passed: floating panel, menu bar, Git review, reflection, chat analysis/exclusion, continuous juice preview without history changes, evidence window, persistence, paused restoration.")
            NSApp.terminate(nil)
        }
    }
    #endif
    private func configureMainMenu() {
        let menu = NSMenu(); let application = NSMenuItem(); menu.addItem(application)
        let appMenu = NSMenu(); application.submenu = appMenu
        appMenu.addItem(withTitle: "Show Meatcheck", action: #selector(showBuddy), keyEquivalent: "0").target = self
        appMenu.addItem(withTitle: "Quit Meatcheck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = NSMenuItem(); menu.addItem(file); let fileMenu = NSMenu(title: "File"); file.submenu = fileMenu
        fileMenu.addItem(withTitle: "Close window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = NSMenuItem(); menu.addItem(edit); let editMenu = NSMenu(title: "Edit"); edit.submenu = editMenu
        for (title, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        NSApp.mainMenu = menu
    }
    @objc private func showBuddy() { panel.orderFrontRegardless() }
    @objc private func hideBuddy() { summary.performClose(nil); panel.orderOut(nil) }
    @objc private func chooseProject() { summary.performClose(nil); store.chooseProject() }
    @objc private func toggleCapture() { store.paused ? store.resume() : store.pause() }
    @objc private func endCurrentSession() { summary.performClose(nil); store.endSession() }
    @objc private func toggleFollow() { store.setFollowLatestProject(!store.data.followLatestProject) }
    @objc private func togglePin() { store.setPin(!store.data.alwaysOnTop) }
    @objc private func showEvidence() { showDetails(.evidence) }
    @objc private func showQuiz() { store.showQuizInline() }
    @objc private func showReview() { showDetails(.review) }
    @objc private func showCheck() { store.requestCheck(); showDetails(.checks) }
    @objc private func showPreview() {
        store.previewColor(.green)
        if !summary.isShown { toggleSummary() }
    }
    @objc private func exitPreview() { store.endPreview() }
    func popoverDidClose(_ notification: Notification) { store.popoverClosed() }
    /// Detaching would leave an empty window behind; a test in progress stays in the popover.
    func popoverShouldDetach(_ popover: NSPopover) -> Bool { false }
    private func resizeSummary() {
        guard summary.isShown, let hosted = summary.contentViewController?.view else { return }
        hosted.layoutSubtreeIfNeeded()
        summary.contentSize = hosted.fittingSize
    }
    @objc private func toggleSummary() {
        if summary.isShown { summary.performClose(nil); return }
        panel.orderFrontRegardless()
        if let view = panel.contentView {
            if let hosted = summary.contentViewController?.view { hosted.layoutSubtreeIfNeeded(); summary.contentSize = hosted.fittingSize }
            summary.show(relativeTo: NSRect(x: 16, y: 14, width: 88, height: 86), of: view, preferredEdge: .maxY)
        }
    }
    private func makePetMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ selector: Selector) { menu.addItem(withTitle: title, action: selector, keyEquivalent: "").target = self }
        add("Get color back", #selector(showQuiz))
        add(store.demoJuice == nil ? "Preview colors…" : "Exit demo", store.demoJuice == nil ? #selector(showPreview) : #selector(exitPreview))
        if store.session != nil {
            add(store.paused ? "Resume capture" : "Pause capture", #selector(toggleCapture))
        }
        menu.addItem(.separator())
        let follow = NSMenuItem(title: "Follow latest project", action: #selector(toggleFollow), keyEquivalent: "")
        follow.target = self; follow.state = store.data.followLatestProject ? .on : .off; menu.addItem(follow)
        add("Pin a project…", #selector(chooseProject))
        add("Setup guide…", #selector(showSetup))
        add("Settings…", #selector(showSettings))
        let pin = NSMenuItem(title: "Keep on top", action: #selector(togglePin), keyEquivalent: "")
        pin.target = self; pin.state = store.data.alwaysOnTop ? .on : .off; menu.addItem(pin)
        menu.addItem(.separator())
        add("Hide pet", #selector(hideBuddy))
        menu.addItem(withTitle: "Quit Meatcheck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }
    @objc private func showSettings() { showDetails(.settings) }
    @objc private func showSetup() { showDetails(.setup) }
    @objc private func showHistory() { showDetails(.history) }
    @objc private func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            statusItem.menu = makePetMenu(); statusItem.button?.performClick(nil); statusItem.menu = nil
        } else if panel.isVisible { hideBuddy() } else { showBuddy() }
    }

    /// The pet from the app icon as a menu bar silhouette: body and feet filled, eyes and mouth cut out.
    /// A template image, so macOS tints it for light and dark menu bars.
    static func menuBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            // Same shapes as scripts/make-icon.swift, cropped from its 512-point canvas.
            let crop = NSRect(x: 105, y: 100, width: 302, height: 302)
            let scale = rect.width / crop.width
            let transform = NSAffineTransform()
            transform.scale(by: scale); transform.translateX(by: -crop.minX, yBy: -crop.minY)
            transform.concat()
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 113, y: 126, width: 286, height: 264), xRadius: 103, yRadius: 103).fill()
            for x in [166, 303] { NSBezierPath(roundedRect: NSRect(x: x, y: 104, width: 42, height: 71), xRadius: 21, yRadius: 21).fill() }
            NSGraphicsContext.current?.compositingOperation = .clear
            for x in [193, 281] { NSBezierPath(roundedRect: NSRect(x: x, y: 248, width: 31, height: 50), xRadius: 15.5, yRadius: 15.5).fill() }
            NSBezierPath(roundedRect: NSRect(x: 234, y: 196, width: 46, height: 16), xRadius: 8, yRadius: 8).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Meatcheck"
        return image
    }

    func showDetails(_ tab: DetailTab) {
        // Get color back opens inside the pet's popover instead of a window.
        if tab == .quiz {
            details?.close()
            store.quizExpanded = true
            if !summary.isShown { toggleSummary() }
            return
        }
        summary.performClose(nil)
        store.selectedTab = tab
        if details == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Meatcheck"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: MeatTheme.windowMinWidth, height: MeatTheme.windowMinHeight)
            window.setFrameAutosaveName("MeatcheckSimpleWindow")
            window.contentView = NSHostingView(rootView: DetailsView(store: store))
            window.center(); details = window
        }
        switch tab {
        case .settings: details?.title = "Meatcheck — Settings"
        case .projects: details?.title = "Choose project"
        case .setup: details?.title = "Welcome to Meatcheck"
        default: details?.title = "Get color back"
        }
        NSApp.activate(ignoringOtherApps: true); details?.makeKeyAndOrderFront(nil)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        store.pause(); return .terminateNow
    }
}
