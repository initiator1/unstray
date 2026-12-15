import SwiftUI
import Combine
import Carbon.HIToolbox

/// The app itself: a small picture in the bar at the top of the screen that
/// stays out of the way until it is needed.
///
/// It checks at the moments that actually matter:
///   - when you open it
///   - when you press the key combination
///   - when a screen is plugged in or unplugged
///   - when the Mac wakes up
///   - after a macOS update, which is what silently broke things last time
/// It also checks the frontmost app for a fully covered window every two seconds.
/// That catches a repeated Dock click without watching the person's input.
@main
struct UnstrayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene { Settings { EmptyView() } }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var hotKeyRef: EventHotKeyRef?

    /// The key combination we actually got, for showing in the UI. nil when
    /// every candidate was already taken by another app.
    private(set) var hotKeyLabel: String? = "\u{2325}\u{2318}R"
    private var model = VerdictModel()
    private let emptyAppWatch = EmptyAppWatch()
    private var frameObservers: [NSObjectProtocol] = []
    private var isClamping = false
    private var automaticCoveredPanelPID: pid_t?

    /// Something for the panel to hang from when the menu-bar icon is hidden.
    /// Created once, on demand. See panelAnchor().
    private var standInAnchor: NSWindow?
    private var verdictObserver: AnyCancellable?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)   // no Dock icon, no menu bar menus

        buildStatusItem()
        buildPopover()
        registerHotKey()
        observeSystemEvents()

        // Whenever the answer changes, the picture in the bar changes with it.
        verdictObserver = model.$verdict.combineLatest(model.$selectedAppNeedsAttention)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusIcon() }

        // Keep note of which app the person is actually using, so the rescue
        // key knows what to go and find.
        ActivityWatch.shared.start()

        // Clicking an app IS the request to see it. When one comes forward with
        // nothing to show, fix it without asking; speak only if that fails.
        emptyAppWatch.onUnfixable = { [weak self] appName, pid, problem in
            guard let self else { return }
            self.model.noteUnusable(appName: appName, pid: pid, problem: problem)
            // Open by itself only to show the problem. The recheck above is the
            // one author of the verdict; if it no longer sees anything wrong,
            // opening would interrupt someone to say "Nothing looks out of
            // place", which is worse than staying quiet.
            guard case .somethingWrong = self.model.verdict else {
                RepairLog.write(event: "auto_open_skipped",
                                detail: ["reason": "recheck found nothing"])
                return
            }
            self.showPanel(sticky: true, keepVerdict: true)
        }
        emptyAppWatch.onStillCovered = { [weak self] appName, pid in
            guard let self else { return }
            self.model.noteStillCovered(appName: appName, pid: pid)
            let opensForThisWarning = !self.popover.isShown
            self.showPanel(sticky: true, keepVerdict: true)
            self.automaticCoveredPanelPID = opensForThisWarning && self.popover.isShown
                ? pid : nil
        }
        emptyAppWatch.onCoveredEpisodeEnded = { [weak self] pid in
            guard let self else { return }
            self.model.clearAutomaticCoveredAlert(pid: pid)
            if self.automaticCoveredPanelPID == pid {
                self.automaticCoveredPanelPID = nil
                switch self.model.verdict {
                case .allWell, .needsPermission: self.closePanel()
                case .somethingWrong: break
                }
            }
        }
        emptyAppWatch.start()

        Lifecycle.enableLaunchAtLoginOnce()

        // An OS update is a sensible moment to look, so check straight away.
        model.followsOSUpdate = Lifecycle.didOSUpdateSinceLastRun()
        model.recheck()

        // Only interrupt for something that is actually wrong NOW.
        //
        // Opening by itself is the rudest thing this app can do, so the bar has
        // to be high. A `willBiteLater` finding does not clear it: the
        // single-screen version of the black-screens panel literally says
        // "nothing is wrong right now", and interrupting someone to tell them
        // nothing is wrong is worse than staying quiet. Those wait until they
        // open the app themselves, and the menu bar icon carries the hint.
        if model.followsOSUpdate, model.hasUrgentProblem {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.showPanel(sticky: true)
            }
        }

        RepairLog.write(event: "launched", detail: [
            "os": Lifecycle.currentOSVersion,
            "afterUpdate": model.followsOSUpdate,
            "launchesAtLogin": Lifecycle.launchesAtLogin
        ])
    }

    // MARK: - The picture in the bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            b.action = #selector(togglePopover)
            b.target = self
        }
        updateStatusIcon()
    }

    /// The picture in the bar says what we know, without being opened.
    ///
    /// Quiet by default: a plain outline that reads as "nothing to do", drawn as
    /// a template so it follows light and dark menu bars. When something needs
    /// attention it fills in and takes on the same amber used inside the app, so
    /// the two are recognisably one thing. It never flashes, never animates, and
    /// never uses red — a menu bar that shouts is a menu bar people remove.
    fileprivate func updateStatusIcon() {
        guard let b = statusItem.button else { return }
        let needsAttention: Bool
        switch model.verdict {
        case .allWell:                         needsAttention = model.selectedAppNeedsAttention
        case .needsPermission, .somethingWrong: needsAttention = true
        }

        let name = needsAttention ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle"
        let img = NSImage(systemSymbolName: name, accessibilityDescription:
                            needsAttention ? "unstray — found something" : "unstray — all clear")
        if needsAttention {
            // Amber, so it matches the panel it opens. Not a template image,
            // because the colour is the message.
            img?.isTemplate = false
            b.image = img?.tinted(with: NSColor(red: 0.933, green: 0.702, blue: 0.400, alpha: 1))
        } else {
            img?.isTemplate = true
            b.image = img
        }
        b.toolTip = needsAttention
            ? "unstray found something — click to see"
            : "unstray — everything is where it should be"
    }

    private func buildPopover() {
        popover = NSPopover()
        // Closes when you click elsewhere — right for a panel you opened on
        // purpose. When the app opens itself to tell you something, this is
        // switched to .applicationDefined so the message cannot vanish before
        // it has been read. See showPanel(sticky:).
        popover.behavior = .transient
        popover.animates = true
        let host = NSHostingController(
            rootView: VerdictHost(
                model: model,
                onDismiss: { [weak self] in
                    self?.automaticCoveredPanelPID = nil
                    self?.popover.behavior = .transient
                    self?.popover.performClose(nil)
                    self?.model.acknowledgeSelectedAppFailure()
                },
                onQuit: { NSApp.terminate(nil) },
                onChooseApp: { [weak self] pid in
                    self?.automaticCoveredPanelPID = nil
                    // Keep the answer open while bringing another app forward.
                    self?.popover.behavior = .applicationDefined
                    self?.model.findSelectedApp(pid: pid)
                },
                visibleHeight: targetVisibleHeight()
            )
        )
        popover.contentViewController = host

        // A transient panel closes by itself when you click elsewhere, and that
        // path goes through none of the buttons — so tidy up here or the frame
        // watchers outlive the window they were watching.
        NotificationCenter.default.addObserver(
            forName: NSPopover.didCloseNotification, object: popover, queue: .main
        ) { [weak self] _ in
            self?.automaticCoveredPanelPID = nil
            self?.stopWatchingPanelFrame()
        }
    }

    /// Escape always closes the panel, in every state. A keyboard way out is
    /// the backstop for any sticky panel — buttons can be missed, Escape cannot.
    fileprivate func closePanel() {
        guard popover.isShown else { return }
        stopWatchingPanelFrame()
        popover.behavior = .transient
        popover.performClose(nil)
    }

    @objc private func togglePopover() {
        guard statusItem.button != nil else { return }
        if popover.isShown {
            stopWatchingPanelFrame()
            popover.behavior = .transient
            popover.performClose(nil)
        } else {
            model.recheck()
            // A panel showing a problem must not vanish when the person clicks
            // the very app they are trying to rescue. Only the all-clear panel
            // is safe to dismiss by clicking away — losing that costs nothing.
            let hasProblem: Bool
            if case .allWell = model.verdict { hasProblem = false } else { hasProblem = true }
            popover.behavior = hasProblem ? .applicationDefined : .transient
            guard let (view, rect) = panelAnchor() else { return }
            popover.show(relativeTo: rect, of: view, preferredEdge: .minY)
            clampPanel()
            watchPanelFrame()
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - The key combination
    //
    // ⌥⌘R — "rescue". Pressing it makes this app frontmost, which is exactly the
    // state macOS requires before one app is allowed to bring another forward.
    // That is why a key press works where a background watcher cannot.

    private func registerHotKey() {
        var handler: EventHandlerRef?
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            guard let ctx else { return noErr }
            Unmanaged<AppDelegate>.fromOpaque(ctx)
                .takeUnretainedValue()
                .rescuePressed()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)

        // Try ⌥⌘R first, then a fallback, because plenty of window tools already
        // own ⌥⌘R. If registration fails and we ignore it, the rescue key does
        // nothing for ever and never says why — which is the exact silent
        // failure this app exists to correct. So we check, and we report.
        let candidates: [(UInt32, UInt32, String)] = [
            (UInt32(kVK_ANSI_R), UInt32(optionKey | cmdKey),            "\u{2325}\u{2318}R"),
            (UInt32(kVK_ANSI_R), UInt32(optionKey | cmdKey | shiftKey), "\u{2325}\u{21E7}\u{2318}R"),
            (UInt32(kVK_ANSI_W), UInt32(optionKey | cmdKey | shiftKey), "\u{2325}\u{21E7}\u{2318}W")
        ]

        for (i, c) in candidates.enumerated() {
            let id = EventHotKeyID(signature: OSType(0x464D4143), id: UInt32(i + 1))
            let err = RegisterEventHotKey(c.0, c.1, id,
                                          GetApplicationEventTarget(), 0, &hotKeyRef)
            if err == noErr, hotKeyRef != nil {
                hotKeyLabel = c.2
                if i > 0 {
                    RepairLog.write(event: "hotkey_fallback",
                                    detail: ["using": c.2, "reason": "preferred key taken"])
                }
                return
            }
        }

        // Nothing worked. Say so in the log and remember it, so the app can be
        // honest about it rather than pretending it has a rescue key.
        hotKeyLabel = nil
        RepairLog.write(event: "hotkey_unavailable",
                        detail: ["reason": "every candidate combination is taken"])
    }

    fileprivate func rescuePressed() {
        // Never fail quietly. Silently doing nothing is the exact bug this app
        // exists to fix, so if we cannot help we say so on screen.
        guard WindowRescue.hasPermission else {
            RepairLog.write(event: "hotkey", detail: ["blocked": "no permission"])
            showPanel(sticky: true)
            return
        }
        // Whatever the person was trying to reach is the app that was in front
        // before we became frontmost.
        let didSomething = WindowRescue.gatherFrontmostApp()
        RepairLog.write(event: "hotkey", detail: ["movedSomething": didSomething])
        if !didSomething { showPanel(sticky: true) }
    }

    /// Visible height of the screen the panel belongs on, not the main screen.
    private func targetVisibleHeight() -> CGFloat {
        let displays = PanelPlacement.displays()
        if let i = PanelPlacement.targetDisplay(anchor: statusItem?.button?.window?.frame,
                                                pointer: NSEvent.mouseLocation,
                                                displays: displays) {
            return displays[i].visible.height
        }
        return NSScreen.main?.visibleFrame.height ?? 800
    }

    /// Opens the panel.
    ///
    /// `sticky` is for the times the app speaks first — after a macOS update,
    /// or when the rescue key could not help. Those messages must survive the
    /// person clicking on whatever they were reaching for; a notice that
    /// vanishes before it is read is the same silent failure this app exists
    /// to correct. Sticky panels close only via their own buttons.
    /// Keeps the panel fully on screen, and keeps it there.
    ///
    /// NSPopover anchors to its button, does not clamp to the screen, and actively
    /// repositions itself to track that anchor. With the menu-bar icon near a
    /// corner the panel runs off the edge and the text is cut off mid-sentence —
    /// a bad look for an app about windows ending up where you cannot read them.
    ///
    /// Three things went wrong in the first attempt at this, and all three are
    /// why it only misbehaved "occasionally":
    ///   - it clamped immediately after `show()`, while the popover was still
    ///     animating, so it read a frame that was not final;
    ///   - it only clamped horizontally, and a problem panel can be 600pt tall;
    ///   - it clamped once, so any later resize (the panel height is driven by
    ///     its content) or any repositioning by AppKit undid it.
    /// So this now runs after the animation AND on every move or resize while
    /// the panel is open.
    private func clampPanel() {
        guard !isClamping,
              let win = popover.contentViewController?.view.window
        else { return }

        let displays = PanelPlacement.displays()
        guard let i = PanelPlacement.targetDisplay(anchor: statusItem.button?.window?.frame,
                                                   pointer: NSEvent.mouseLocation,
                                                   displays: displays)
        else { return }

        // Resize and move notifications can arrive during an interaction.
        // Replacing the root view needlessly can discard transient view state.
        // Only update it when the screen height actually changes.
        if let host = popover.contentViewController as? NSHostingController<VerdictHost>,
           host.rootView.visibleHeight != displays[i].visible.height {
            host.rootView = VerdictHost(
                model: model,
                onDismiss: host.rootView.onDismiss,
                onQuit: host.rootView.onQuit,
                onChooseApp: host.rootView.onChooseApp,
                visibleHeight: displays[i].visible.height
            )
        }

        let target = PanelPlacement.clamp(win.frame,
                                          into: displays[i].visible,
                                          shadow: panelShadowInset(win))
        guard target.origin != win.frame.origin || target.size != win.frame.size else { return }

        isClamping = true
        win.setFrame(target, display: true)
        isClamping = false
    }

    /// The transparent border NSPopover draws around the panel — 13pt a side on
    /// this Mac. Asked for rather than assumed, because it is AppKit's number and
    /// AppKit is free to change it. Treating it as part of the panel is what made
    /// an earlier version shove a correctly placed panel 3pt down the screen every
    /// time it opened.
    private func panelShadowInset(_ win: NSWindow) -> CGFloat {
        guard let content = popover.contentViewController?.view else { return 0 }
        let onScreen = win.convertToScreen(content.convert(content.bounds, to: nil))
        return max(0, onScreen.minX - win.frame.minX)
    }

    /// What the panel hangs from.
    ///
    /// Normally the menu-bar icon. But a menu-bar manager, or macOS running out
    /// of room up there, hides an icon by parking its window off the left edge of
    /// every screen — measured at x ≈ -10094 on this Mac, drifting a little
    /// between runs — while still reporting it as visible. Hanging the panel off
    /// that point makes AppKit drop the panel
    /// against the left edge of the leftmost monitor, which is how it ends up on a
    /// screen the person is not even looking at.
    ///
    /// So when the icon is not really anywhere, we pick the spot ourselves: under
    /// the menu bar of the screen the pointer is on, where the panel would have
    /// appeared if the icon had been visible.
    private func panelAnchor() -> (NSView, NSRect)? {
        let displays = PanelPlacement.displays()
        let iconFrame = statusItem.button?.window?.frame

        if PanelPlacement.isUsableAnchor(iconFrame, displays: displays),
           let b = statusItem.button {
            hideStandInAnchor()
            return (b, b.bounds)
        }

        // No screens at all, or nothing to hang from: fall back to the icon
        // rather than quietly declining to open. A panel that does not appear is
        // the exact silent failure this app exists to correct.
        let stand = standInAnchorWindow()
        guard let i = PanelPlacement.targetDisplay(anchor: iconFrame,
                                                   pointer: NSEvent.mouseLocation,
                                                   displays: displays),
              let cv = stand.contentView
        else {
            RepairLog.write(event: "panel_anchor_fallback",
                            detail: ["reason": "no display to place the panel on"])
            return statusItem.button.map { ($0, $0.bounds) }
        }

        stand.setFrame(PanelPlacement.fallbackAnchor(on: displays[i]), display: false)
        stand.orderFront(nil)
        return (cv, cv.bounds)
    }

    /// A one-point invisible window, used only as something for the panel to hang
    /// from when the menu-bar icon is hidden. Too small and too high a layer to be
    /// mistaken for a real window by anything, including this app's own scan.
    private func standInAnchorWindow() -> NSWindow {
        if let w = standInAnchor { return w }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.backgroundColor = .clear
        w.isOpaque = false
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .statusBar
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        standInAnchor = w
        return w
    }

    private func hideStandInAnchor() {
        standInAnchor?.orderOut(nil)
    }

    /// Re-clamps for as long as the panel is open, since it can be moved or
    /// resized after it appears.
    private func watchPanelFrame() {
        guard let win = popover.contentViewController?.view.window else { return }
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            let token = NotificationCenter.default.addObserver(
                forName: name, object: win, queue: .main
            ) { [weak self] _ in self?.clampPanel() }
            frameObservers.append(token)
        }
        // One more pass after the show animation finishes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.clampPanel()
        }
    }

    private func stopWatchingPanelFrame() {
        frameObservers.forEach { NotificationCenter.default.removeObserver($0) }
        frameObservers.removeAll()
        hideStandInAnchor()
    }

    /// `keepVerdict` is for the times we already know what to say — rechecking
    /// would scan for settings and stray windows and overwrite it with a cheerful
    /// "all clear", which is how this panel first shipped saying the opposite of
    /// what it had just detected.
    private func showPanel(sticky: Bool = false, keepVerdict: Bool = false) {
        guard statusItem.button != nil, !popover.isShown else { return }
        if !keepVerdict { model.recheck() }
        popover.behavior = sticky ? .applicationDefined : .transient
        guard let (view, rect) = panelAnchor() else { return }
        popover.show(relativeTo: rect, of: view, preferredEdge: .minY)
        clampPanel()
        watchPanelFrame()
        if sticky {
            // Bring ourselves forward so the panel is not buried behind the
            // window the person clicks next.
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    // MARK: - When to look again

    private func observeSystemEvents() {
        let nc = NSWorkspace.shared.notificationCenter
        // Waking up is when stranded things appear.
        nc.addObserver(forName: NSWorkspace.didWakeNotification,
                       object: nil, queue: .main) { [weak self] _ in
            self?.model.recheck()
        }
        // Plugging or unplugging a screen is the single biggest cause of things
        // being left somewhere unreachable.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            // Give macOS a moment to finish rearranging before judging it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                self?.model.recheck(reason: "screens changed")
            }
        }
    }
}

/// Keeps the current answer, and knows how to work it out again.
final class VerdictModel: ObservableObject {
    @Published var verdict: Verdict = .allWell(lastCheckedDescription: "Checked just now")
    @Published var selectedAppStatus: (headline: String, detail: String)?
    @Published var selectedAppNeedsAttention = false
    private var selectedAppPID: pid_t?
    private var selectedAppCheckID: UUID?
    private var preferredFrozenAppPID: pid_t?
    private var automaticCoveredPID: pid_t?

    /// True between asking for permission and being given it, so the panel can
    /// say "your Mac is asking you now" instead of repeating the request.
    @Published var awaitingPermission = false

    private var permissionPoll: Timer?

    /// Re-asks while a problem is on screen, so wording that ages actually ages.
    ///
    /// Every other recheck is an event — a screen change, a click, a button.
    /// Measured 2026-08-22: a frozen app was on the panel for 155 s and the
    /// panel still carried its first sentence, because nothing had asked again.
    /// The same silence meant the app recovering went unnoticed. This drops
    /// nothing: each tick is a plain recheck() and ProblemFate decides, exactly
    /// as for any other trigger. Unlogged, so a long problem does not fill the
    /// log with ticks.
    private var ageRefresh: Timer?

    /// What the last recheck found, so the log records a change and not a tick.
    /// With the 30 s re-ask, logging every recheck wrote one `found` line per
    /// tick — 120 an hour for as long as one frozen app stayed frozen.
    private var lastFoundIDs: [String] = []

    /// Set once at launch when macOS has changed version since we last ran.
    /// Timing only — see Finding.followsOSUpdate.
    var followsOSUpdate = false

    /// True only when something is broken right now. Anything merely waiting to
    /// bite does not earn an interruption.
    var hasUrgentProblem: Bool {
        guard case .somethingWrong(let primary, _) = verdict else { return false }
        return primary.severity == .nowBroken
    }

    func recheck(reason: String? = nil) {
        var findings = SettingsCheck.runAll()
        var windowFindings: [Finding] = []
        if WindowRescue.hasPermission {
            if let stranded = WindowScan.check() { windowFindings.append(stranded) }
            if let offEdge = WindowScan.checkOffTheEdge() { windowFindings.append(offEdge) }
        }
        let observations = OpenProblems.shared.stillTrue(preferredPID: preferredFrozenAppPID)
        let permitted = WindowRescue.hasPermission
        if permitted { findings.append(contentsOf: windowFindings) }
        if !permitted {
            selectedAppNeedsAttention = false
            automaticCoveredPID = nil
        }
        if selectedAppNeedsAttention,
           let pid = selectedAppPID,
           NSRunningApplication(processIdentifier: pid)?.isTerminated != false {
            selectedAppNeedsAttention = false
            automaticCoveredPID = nil
        }
        if !selectedAppNeedsAttention {
            selectedAppStatus = nil
            selectedAppPID = nil
            selectedAppCheckID = nil
        }
        if permitted {
            awaitingPermission = false
            stopPolling()
        }

        for (appName, kind, since, rechecked) in observations {
            let current = permitted && rechecked
            guard current || kind == .notResponding else { continue }
            findings.append(WindowScan.unusable(appName: appName,
                                                kind: kind,
                                                since: since,
                                                canRecheck: current))
        }

        // Note that an update happened, so the panel can mention the timing.
        // Timing only — we cannot know the update caused anything, and claiming
        // it did would be making something up.
        if followsOSUpdate, !findings.isEmpty {
            for i in findings.indices
            where findings[i].kind != .strandedWindows
                && findings[i].kind != .windowOffTheEdge
                && findings[i].kind != .appShowsNothing
                && findings[i].kind != .appNotResponding
                && findings[i].kind != .titleBarOutOfReach {
                findings[i].followsOSUpdate = true
            }
        }

        if !findings.isEmpty {
            // A problem we can fix outranks asking for permission — fixing the
            // settings needs no permission, so get on with it.
            // Two sources can name the same thing. A window the watcher tried
            // and failed to slide back is recorded here AND found by the scan,
            // and without this the same problem is counted twice. Findings are
            // identified by their id, so keep the first of each and let the
            // ordering above decide which one that is.
            var alreadyNamed = Set<String>()
            let sorted = findings
                .sorted(by: Finding.shownFirst)
                .filter { alreadyNamed.insert($0.id).inserted }
            verdict = .somethingWrong(primary: sorted[0], alsoFound: Array(sorted.dropFirst()))
            let ids = sorted.map(\.id)
            if ids != lastFoundIDs { RepairLog.found(sorted) }
            lastFoundIDs = ids
        } else if !permitted {
            // Nothing wrong that we can see — but without permission we cannot
            // see everything, and could not rescue anything. Say so honestly
            // rather than claiming an all-clear we have not earned.
            verdict = .needsPermission
            lastFoundIDs = []
        } else {
            verdict = .allWell(lastCheckedDescription: "Checked just now")
            lastFoundIDs = []
        }
        if let reason { RepairLog.write(event: "rechecked", detail: ["reason": reason]) }
        keepWordsCurrent()
    }

    private func keepWordsCurrent() {
        guard case .somethingWrong = verdict else {
            ageRefresh?.invalidate()
            ageRefresh = nil
            return
        }
        guard ageRefresh == nil else { return }
        ageRefresh = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.recheck()
        }
    }

    /// Gives watcher evidence to the one function that owns the verdict.
    func noteUnusable(appName: String, pid: pid_t, problem: Usability.Problem) {
        automaticCoveredPID = nil
        if selectedAppCheckID == nil {
            selectedAppNeedsAttention = false
        }
        OpenProblems.shared.record(appName: appName, pid: pid, problem: problem)
        recheck()
    }

    func noteStillCovered(appName: String, pid: pid_t) {
        guard selectedAppCheckID == nil else { return }
        automaticCoveredPID = pid
        selectedAppPID = pid
        selectedAppStatus = ("I still can't show \(appName).",
                             "Its window is open, but another app is covering it. Choose \(appName) below to try again.")
        selectedAppNeedsAttention = true
    }

    /// An automatic warning describes the current covered episode. It expires
    /// when the app is reachable again or the person moves to another app.
    func clearAutomaticCoveredAlert(pid: pid_t) {
        guard automaticCoveredPID == pid else { return }
        automaticCoveredPID = nil
        selectedAppNeedsAttention = false
        recheck(reason: "covered app visible again")
    }

    func acknowledgeSelectedAppFailure() {
        guard selectedAppNeedsAttention || preferredFrozenAppPID != nil else { return }
        automaticCoveredPID = nil
        selectedAppCheckID = nil
        preferredFrozenAppPID = nil
        selectedAppNeedsAttention = false
        recheck(reason: "covered app acknowledged")
    }

    func recheckFromPanel() {
        if selectedAppNeedsAttention, let pid = selectedAppPID {
            findSelectedApp(pid: pid)
        } else {
            recheck(reason: "asked")
        }
    }

    /// The person named the app they cannot see. Use the same targeted rescue
    /// as the hotkey, even when a repeated Dock click caused no activation event.
    func findSelectedApp(pid: pid_t) {
        selectedAppCheckID = nil
        preferredFrozenAppPID = nil
        automaticCoveredPID = nil
        selectedAppNeedsAttention = false
        selectedAppPID = pid
        selectedAppStatus = nil
        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, app.activationPolicy == .regular,
              !WindowlessByDesign.applies(to: app) else {
            selectedAppStatus = ("That app has closed.", "Choose it again after you open it.")
            return
        }
        guard WindowRescue.hasPermission else {
            recheck(reason: "selected app needs permission")
            return
        }

        let name = app.localizedName ?? "That app"
        let gathered = WindowRescue.gather(pid: pid)
        let check = SelectedAppCheck(app: app, name: name, moved: gathered)
        selectedAppCheckID = check.id
        // Gathering raises the app. Give the window server time to reflect the
        // new order before interpreting a remaining cover as a reason to move.
        if WindowOcclusion.coveredWindow(pid: pid) != nil {
            selectedAppNeedsAttention = true
            DispatchQueue.main.asyncAfter(deadline: .now() + EmptyAppWatch.raiseSettleDelay) { [weak self] in
                guard let self, self.selectedAppCheckID == check.id, self.selectedAppPID == pid else { return }
                var settled = check
                if !app.isTerminated, EmptyAppWatch.frontPID == pid,
                   WindowRescue.centerChosenWindow(pid: pid) {
                    settled.moved = true
                }
                self.completeSelection(settled)
            }
        } else {
            completeSelection(check)
        }
    }

    private func completeSelection(_ check: SelectedAppCheck) {
        RepairLog.write(event: "selected_app", detail: ["movedWindow": check.moved])
        finishSelectedAppCheck(check)
    }

    private struct SelectedAppCheck {
        let id = UUID()
        let app: NSRunningApplication
        let name: String
        var moved: Bool
        var reopenAccepted: Bool?
        var confirmingFreeze = false
    }

    private func checkSelectedAppAgain(_ check: SelectedAppCheck) {
        selectedAppCheckID = check.id
        selectedAppNeedsAttention = true
        DispatchQueue.main.asyncAfter(deadline: .now() + EmptyAppWatch.repairSettleDelay) { [weak self] in
            self?.finishSelectedAppCheck(check)
        }
    }

    private func finishSelectedAppCheck(_ pending: SelectedAppCheck) {
        var check = pending
        let app = check.app
        let name = check.name
        guard selectedAppCheckID == check.id, selectedAppPID == app.processIdentifier else { return }
        selectedAppCheckID = nil
        selectedAppNeedsAttention = false
        guard !app.isTerminated else {
            selectedAppStatus = ("\(name) has closed.", "Open it and choose it again here.")
            return
        }
        guard WindowRescue.hasPermission else {
            recheck(reason: "selected app needs permission")
            return
        }
        if let problem = Usability.problem(for: app) {
            switch problem {
            case .nothingToShow where check.reopenAccepted == nil:
                // The request can return before the app opens a window.
                let asked = AppReopen.ask(app)
                check.reopenAccepted = asked
                selectedAppStatus = ("Looking for \(name)…",
                                     asked ? "I asked it to open a window." : "I could not ask it to open a window.")
                checkSelectedAppAgain(check)
                return
            case .nothingToShow where check.reopenAccepted == false:
                selectedAppStatus = ("I still can't show \(name).",
                                     "I could not ask it to show a window. Try the app's Window menu in the bar at the top.")
                selectedAppNeedsAttention = true
                return
            case .notResponding where !check.confirmingFreeze:
                selectedAppStatus = ("\(name) is taking a moment.",
                                     "I'll check again in a second.")
                check.confirmingFreeze = true
                checkSelectedAppAgain(check)
                return
            default:
                if problem.kind == .notResponding {
                    preferredFrozenAppPID = app.processIdentifier
                }
                OpenProblems.shared.record(appName: name, pid: app.processIdentifier,
                                           problem: problem)
                recheck(reason: "selected app still missing")
                return
            }
        }

        recheck(reason: "selected app found")
        if WindowOcclusion.coveredWindow(pid: app.processIdentifier) != nil {
            noteStillCovered(appName: name, pid: app.processIdentifier)
        } else {
            selectedAppStatus = check.moved
                ? ("I moved \(name) back onto a screen.", "Can you see it now?")
                : ("\(name) has an open window.",
                   "I tried to bring it forward. If it is still missing, it may be in another set of windows.")
        }
    }

    func repair(_ f: Finding) {
        RepairLog.repaired(f, outcome: f.repair())
        recheck()
        // Some repairs ask another app to act after their call returns. One
        // settled look confirms the answer after that app has had time to move.
        DispatchQueue.main.asyncAfter(
            deadline: .now() + EmptyAppWatch.repairSettleDelay
        ) { [weak self] in
            self?.recheck()
        }
    }

    // MARK: - Permission

    /// Lets macOS ask its own question, then watches for the answer.
    ///
    /// macOS never tells an app that it has been trusted, so the only way to
    /// notice is to keep looking. This stops as soon as permission arrives.
    func requestPermission() {
        awaitingPermission = true
        RepairLog.write(event: "permission_requested")
        WindowRescue.requestPermission()
        startPolling()
    }

    private func startPolling() {
        stopPolling()
        permissionPoll = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if WindowRescue.hasPermission {
                RepairLog.write(event: "permission_granted")
                self.recheck(reason: "permission granted")
            }
        }
    }

    private func stopPolling() {
        permissionPoll?.invalidate()
        permissionPoll = nil
    }

    /// Opens the exact page in System Settings, so nobody has to hunt for it.
    func openPrivacySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }
}

/// Bridges the model into the view.
private struct VerdictHost: View {
    @ObservedObject var model: VerdictModel
    let onDismiss: () -> Void
    let onQuit: () -> Void
    let onChooseApp: (pid_t) -> Void
    var visibleHeight: CGFloat

    var body: some View {
        VerdictView(
            verdict: model.verdict,
            selectedAppStatus: model.selectedAppStatus,
            awaitingPermission: model.awaitingPermission,
            onRepair: { model.repair($0) },
            onRecheck: { model.recheckFromPanel() },
            onChooseApp: onChooseApp,
            onGrantPermission: { model.requestPermission() },
            onOpenPrivacySettings: { model.openPrivacySettings() },
            onDismiss: onDismiss,
            onQuit: onQuit,
            visibleHeight: visibleHeight
        )
    }
}
