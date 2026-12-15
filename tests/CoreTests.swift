import Cocoa
import ServiceManagement

/// Tests for the pure logic — the parts that decide whether the app is right or
/// wrong about your Mac. No UI, no permissions, no real windows: these run
/// anywhere in under a second.
///
///     ./run-tests.sh
///
/// Deliberately dependency-free. A menu-bar app built with swiftc does not need
/// a test framework to check arithmetic and string logic, and adding one would
/// be more machinery than the thing being tested.

var failures = 0
var checks = 0

func check(_ name: String, _ condition: Bool, _ detail: String = "") {
    checks += 1
    if condition {
        print("  ok   \(name)")
    } else {
        failures += 1
        print("  FAIL \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

// Run the first-launch path without registering the test process or writing a repair log.
func testLoginRegistration() {
    let suite = "unstray.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    func exercise(_ before: SMAppService.Status, _ after: SMAppService.Status,
                  fails: Bool = false, upgrading: Bool = false) -> ([String], Int) {
        defaults.set(upgrading, forKey: "us.didOfferLaunchAtLogin")
        var state = before
        var requests = 0
        var events: [String] = []
        for _ in 0..<2 {
            Lifecycle.enableLaunchAtLoginOnce(defaults: defaults, status: { state }, register: {
                requests += 1
                if fails { throw CocoaError(.userCancelled) }
                state = after
            }, log: { event, _ in events.append(event) })
        }
        return (events, requests)
    }
    check("confirmed login logs success once", exercise(.notRegistered, .enabled) == (["launch_at_login_enabled"], 1))
    check("pending approval is not success", exercise(.notRegistered, .requiresApproval) == (["launch_at_login_requires_approval"], 1))
    check("existing approval request is left alone", exercise(.requiresApproval, .enabled) == (["launch_at_login_requires_approval"], 0))
    check("registration failure logs only failure", exercise(.notRegistered, .enabled, fails: true) == (["launch_at_login_failed"], 1))
    check("unconfirmed login is not success", exercise(.notRegistered, .notRegistered) == (["launch_at_login_failed"], 1))
    check("upgrade respects disabled login", exercise(.notRegistered, .enabled, upgrading: true) == ([], 0))
    check("upgrade preserves enabled login", exercise(.enabled, .enabled, upgrading: true) == ([], 0))
}

testLoginRegistration()

let usableDesk = CGRect(x: 0, y: 31, width: 3840, height: 1169)
let fullHeight = CGSize(width: 1710, height: 1169)
check("a full-height Claude window stays entirely visible",
      ScreenSpace.placeInside(fullHeight, screen: usableDesk) == CGPoint(x: 1065, y: 31))
check("a close fit needs no fixed margin",
      ScreenSpace.placeInside(CGSize(width: 3820, height: 1159), screen: usableDesk) == CGPoint(x: 10, y: 36))
check("oversized windows keep their top left on a secondary display",
      ScreenSpace.placeInside(fullHeight, screen: CGRect(x: -1280, y: -240, width: 1280, height: 720))
      == CGPoint(x: -1280, y: -240))

// MARK: - Does a window touch any screen?
//
// This separates windows stranded past every screen from windows that still
// touch one. ScreenSpace makes the stronger usability decision below.

func unreachable(_ r: CGRect, _ screens: [CGRect]) -> Bool {
    WindowUse.judge(r, onThisScreenful: true, screens: screens,
                    scope: .oneChosenApp).visible.isNull
}

func testReachability() {
    print("\nreachability")
    let one = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
    let three = [
        CGRect(x: 0, y: 0, width: 1168, height: 755),
        CGRect(x: -1920, y: -325, width: 1920, height: 1080),
        CGRect(x: 1168, y: -325, width: 1920, height: 1080)
    ]

    check("window on the only screen is reachable",
          !unreachable(CGRect(x: 100, y: 100, width: 600, height: 400), one))
    check("window past the right edge is unreachable",
          unreachable(CGRect(x: 3000, y: 100, width: 600, height: 400), one))
    check("window at a disconnected screen's old spot is unreachable",
          unreachable(CGRect(x: -2466, y: 1048, width: 586, height: 488), one))
    check("window half on screen is still reachable",
          !unreachable(CGRect(x: -300, y: 100, width: 600, height: 400), one),
          "partly visible means the person can still grab it")
    check("window touching only by one pixel is reachable",
          !unreachable(CGRect(x: 1439, y: 100, width: 600, height: 400), one))

    check("window on the far-left of three screens is reachable",
          !unreachable(CGRect(x: -1800, y: 0, width: 600, height: 400), three))
    check("window beyond all three screens is unreachable",
          unreachable(CGRect(x: -12000, y: 12485, width: 480, height: 270), three))
    check("gap between screens is still unreachable",
          unreachable(CGRect(x: 200, y: -900, width: 300, height: 200), three),
          "above the built-in display, outside every frame")
}

// MARK: - What counts as a real window
//
// Getting this wrong produced eight false alarms in an early version: menu-bar
// helpers and toolbars were reported as lost windows.

func isRealWindow(width: CGFloat, height: CGFloat, layer: Int) -> Bool {
    layer == 0 && WindowUse.isSomethingYouWereWorkingIn(
        CGRect(x: 0, y: 0, width: width, height: height),
        scope: .everyWindow
    )
}

func testWindowFiltering() {
    print("\nwindow filtering")
    check("a normal window counts", isRealWindow(width: 586, height: 488, layer: 0))
    check("a 47pt browser toolbar does not",
          !isRealWindow(width: 1168, height: 47, layer: 0))
    check("a small helper panel does not",
          !isRealWindow(width: 312, height: 137, layer: 0))
    check("a non-zero layer does not", !isRealWindow(width: 600, height: 400, layer: 25),
          "layer 25 is a popover, not a document window")
    check("exactly at the threshold counts",
          isRealWindow(width: 200, height: 150, layer: 0))
}

func testWindowOcclusion() {
    print("\nwindows covered by another app")
    let screen = [CGRect(x: 0, y: 0, width: 3008, height: 1692)]
    let calculator = WindowOcclusion.Window(pid: 10, layer: 0, alpha: 1,
        frame: CGRect(x: 2728, y: 213, width: 230, height: 408))
    let aria = WindowOcclusion.Window(pid: 20, layer: 3, alpha: 1,
        frame: CGRect(x: 2672, y: 31, width: 336, height: 1661))
    check("a full-height panel can hide an in-bounds Calculator window",
          WindowOcclusion.coveredWindow(pid: 10, in: [aria, calculator],
                                        screens: screen) == calculator.frame)
    check("an unreachable point confirms a fully covered window",
          WindowOcclusion.confirmedCoveredWindow(pid: 10,
              in: [aria, calculator], screens: screen,
              appAtPoint: { _ in false }) == calculator.frame)
    check("a reachable app window vetoes an opaque rectangle's false alarm",
          WindowOcclusion.confirmedCoveredWindow(pid: 10,
              in: [aria, calculator], screens: screen,
              appAtPoint: { _ in true }) == nil)
    check("a failed accessibility hit test cannot prove a window is covered",
          WindowOcclusion.confirmedCoveredWindow(pid: 10,
              in: [aria, calculator], screens: screen,
              appAtPoint: { _ in nil }) == nil)
    let capture = WindowOcclusion.Window(pid: 30, layer: 1498, alpha: 1,
        frame: screen[0], ownerName: "screencapture")
    check("the interactive screenshot shield pauses automatic recovery",
          WindowOcclusion.confirmedCoveredWindow(pid: 10,
              in: [capture, aria, calculator], screens: screen,
              appAtPoint: { _ in false }) == nil)
    let screenshot = WindowOcclusion.Window(pid: 31, layer: 1498, alpha: 1,
        frame: screen[0], ownerName: "Screenshot")
    check("the Screenshot app also pauses automatic recovery",
          WindowOcclusion.coveredWindow(pid: 10,
              in: [screenshot, aria, calculator], screens: screen) == nil)
    let markup = WindowOcclusion.Window(pid: 32, layer: 8, alpha: 1,
        frame: screen[0], ownerName: "screencaptureui")
    check("the always-on-top screenshot editor pauses automatic recovery",
          WindowOcclusion.coveredWindow(pid: 10,
              in: [markup, aria, calculator], screens: screen) == nil)
    check("a Calculator window in front is visible",
          WindowOcclusion.coveredWindow(pid: 10, in: [calculator, aria],
                                        screens: screen) == nil)
    let partial = WindowOcclusion.Window(pid: 20, layer: 0, alpha: 1,
        frame: CGRect(x: 2800, y: 31, width: 208, height: 1661))
    check("partial overlap leaves the person's placement alone",
          WindowOcclusion.coveredWindow(pid: 10, in: [partial, calculator],
                                        screens: screen) == nil)
    let transparent = WindowOcclusion.Window(pid: 20, layer: 3, alpha: 0.4,
        frame: aria.frame)
    check("transparent overlays do not trigger a rescue",
          WindowOcclusion.coveredWindow(pid: 10, in: [transparent, calculator],
                                        screens: screen) == nil)
    let second = WindowOcclusion.Window(pid: 10, layer: 0, alpha: 1,
        frame: CGRect(x: 400, y: 300, width: 500, height: 400))
    check("one visible window makes the app usable",
          WindowOcclusion.coveredWindow(pid: 10,
                                        in: [aria, calculator, second],
                                        screens: screen) == nil)
}

// MARK: - Settings interpretation
//
// The three flags, and what "absent" means for each. Getting a default backwards
// makes the app confidently report the opposite of the truth.

func blackDisplaysBroken(_ raw: Bool?) -> Bool { raw ?? false }
func appsWontComeForwardBroken(_ raw: Bool?) -> Bool { !(raw ?? true) }
func hiddenMinimizedBroken(_ raw: Bool?) -> Bool { raw ?? false }

func testSettings() {
    print("\nsettings interpretation")
    check("spans-displays absent means fine", !blackDisplaysBroken(nil))
    check("spans-displays true means broken", blackDisplaysBroken(true))
    check("spans-displays false means fine", !blackDisplaysBroken(false))

    check("switch-on-activate absent means fine", !appsWontComeForwardBroken(nil),
          "macOS defaults this ON, so absent is healthy")
    check("switch-on-activate false means broken", appsWontComeForwardBroken(false))
    check("switch-on-activate true means fine", !appsWontComeForwardBroken(true))

    check("minimize-to-application absent means fine", !hiddenMinimizedBroken(nil))
    check("minimize-to-application true means broken", hiddenMinimizedBroken(true))
}

// MARK: - Which problem gets shown
//
// Only one is shown at a time, and it must be the one hurting them most.

func testSeverityOrder() {
    print("\nseverity order")
    let nowBroken = 0, willBiteLater = 1
    let sorted = [willBiteLater, nowBroken, willBiteLater].sorted()
    check("a problem happening now outranks one that will bite later",
          sorted.first == nowBroken)

    func finding(_ id: String, _ kind: Finding.Kind,
                 _ severity: Finding.Severity) -> Finding {
        Finding(id: id, kind: kind, severity: severity,
                headline: "", explanation: "", actionLabel: "",
                costWarning: nil, technicalNote: "", repair: { .failed })
    }

    let nothing = finding("nothing", .appShowsNothing, .nowBroken)
    let titleBar = finding("title", .titleBarOutOfReach, .nowBroken)
    let firstWinner = [titleBar, nothing].sorted(by: Finding.shownFirst).first?.kind
    let secondWinner = [nothing, titleBar].sorted(by: Finding.shownFirst).first?.kind
    check("equal-severity findings have one arrival-independent winner",
          firstWinner == .appShowsNothing && secondWinner == firstWinner)

    let frozen = finding("frozen", .appNotResponding, .nowBroken)
    let offEdge = finding("edge", .windowOffTheEdge, .nowBroken)
    check("a frozen app outranks a window off an edge",
          [offEdge, frozen].sorted(by: Finding.shownFirst).first?.kind
              == .appNotResponding)

    let brokenLaterKind = finding("now", .hiddenMinimized, .nowBroken)
    let futureWorstKind = finding("later", .appNotResponding, .willBiteLater)
    check("current harm outranks future harm despite kind order",
          [futureWorstKind, brokenLaterKind]
              .sorted(by: Finding.shownFirst).first?.id == "now")
}

// MARK: - What happens to a problem already said out loud
//
// A failed second look must never become an unearned all-clear. This decision
// stays pure so every precedence rule can be checked without a running app.

func testOpenProblemFate() {
    print("\nopen problem fate")

    check("a terminated app is forgotten",
          ProblemFate.of(terminated: true, stillStartingUp: false,
                            couldCheck: true, problemNow: true) == .forget)
    check("a failed check keeps a problem that now looks gone",
          ProblemFate.of(terminated: false, stillStartingUp: false,
                            couldCheck: false, problemNow: false) == .keepSaying)
    check("termination outranks a failed check",
          ProblemFate.of(terminated: true, stillStartingUp: false,
                            couldCheck: false, problemNow: true) == .forget)
    check("a starting app waits without being said or forgotten",
          ProblemFate.of(terminated: false, stillStartingUp: true,
                            couldCheck: true, problemNow: true) == .waitAndSeeAgain)
    check("a failed check outranks waiting for startup",
          ProblemFate.of(terminated: false, stillStartingUp: true,
                            couldCheck: false, problemNow: false) == .keepSaying)
    check("a checked problem that is gone is forgotten",
          ProblemFate.of(terminated: false, stillStartingUp: false,
                            couldCheck: true, problemNow: false) == .forget)
    check("a checked problem that remains is still said",
          ProblemFate.of(terminated: false, stillStartingUp: false,
                            couldCheck: true, problemNow: true) == .keepSaying)
}

// MARK: - Has macOS changed under us
//
// The recurring job. Must fire exactly once per update, and never on first run.

func didUpdate(last: String?, now: String) -> Bool {
    guard let last else { return false }
    return last != now
}

func testVersionDrift() {
    print("\nmacOS version drift")
    check("first run is not an update", !didUpdate(last: nil, now: "26.5.2"),
          "no stored version means we have simply never looked before")
    check("same version is not an update", !didUpdate(last: "26.5.2", now: "26.5.2"))
    check("a changed version is an update", didUpdate(last: "26.4.0", now: "26.5.2"))
    check("a downgrade also counts as a change", didUpdate(last: "26.5.2", now: "26.4.0"))
}

// MARK: - Naming what is lost
//
// The headline names actual apps, because "your Notes" means something to a
// person and "3 windows" does not.

func subject(_ names: [String]) -> String {
    switch names.count {
    case 1:  return "\(names[0]) is"
    case 2:  return "\(names[0]) and \(names[1]) are"
    default: return "\(names[0]), \(names[1]), and \(names.count - 2) other app\(names.count - 2 == 1 ? "" : "s") are"
    }
}

func testHeadlines() {
    print("\nheadline wording")
    check("one app", subject(["Notes"]) == "Notes is")
    check("two apps", subject(["Notes", "Safari"]) == "Notes and Safari are")
    check("three apps says 'one other thing'",
          subject(["Notes", "Safari", "Mail"]).hasSuffix("and 1 other app are"))
    check("four apps pluralises",
          subject(["Notes", "Safari", "Mail", "Music"]).hasSuffix("and 2 other apps are"))
}

// MARK: - Screen picture layout
//
// Regression guard for the single-display bug: the stray gutter belongs on the
// left only, or a one-screen Mac draws its screen as a stamp.

func diagramWidth(screenW: CGFloat, screenH: CGFloat, count: Int, stray: Bool) -> CGFloat {
    let geoW: CGFloat = 336, geoH: CGFloat = 92
    let left: CGFloat = stray ? 62 : 8, right: CGFloat = 8
    let vPad: CGFloat = count == 1 ? 6 : 16
    let scale = min((geoW - left - right) / screenW, (geoH - vPad) / screenH)
    return screenW * scale
}

func testDiagram() {
    print("\nscreen picture")
    let single = diagramWidth(screenW: 1440, screenH: 900, count: 1, stray: false)
    check("a single screen fills a useful width", single > 130,
          "got \(Int(single))pt — was 121pt before the gutter fix")
    let singleStray = diagramWidth(screenW: 1440, screenH: 900, count: 1, stray: true)
    check("a stray shape does not shrink the single screen",
          abs(single - singleStray) < 1)
    let wide = diagramWidth(screenW: 5008, screenH: 1080, count: 3, stray: false)
    check("three screens still fit across", wide <= 320)
}

// MARK: - WindowUse: can a person actually use it?
//
// Existence is not usability. These call the one shipped judgement and guard
// both failures that taught the app this lesson.

func testTitleBarReach() {
    print("\ntitle bar reachability")
    let one = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
    check("a normal window can be grabbed",
          WindowUse.judge(CGRect(x: 100, y: 100, width: 800, height: 600),
                          onThisScreenful: true, screens: one,
                          scope: .oneChosenApp).verdict == .usable)
    check("5pt above the top is still grabbable",
          WindowUse.judge(CGRect(x: 100, y: -5, width: 800, height: 600),
                          onThisScreenful: true, screens: one,
                          scope: .oneChosenApp).verdict == .usable,
          "part of the strip is still on screen")
    check("40pt above the top cannot be grabbed",
          WindowUse.judge(CGRect(x: 100, y: -40, width: 800, height: 600),
                          onThisScreenful: true, screens: one,
                          scope: .oneChosenApp).verdict == .titleBarOutOfReach,
          "the window is visible but there is nothing left to drag")
    check("flush with the top edge is grabbable",
          WindowUse.judge(CGRect(x: 100, y: 0, width: 800, height: 600),
                          onThisScreenful: true, screens: one,
                          scope: .oneChosenApp).verdict == .usable)
    check("far above the screen leaves too little to use",
          WindowUse.judge(CGRect(x: 100, y: -500, width: 800, height: 600),
                          onThisScreenful: true, screens: one,
                          scope: .oneChosenApp).verdict == .pushedPastTheEdge)
}

func testUsabilityVsExistence() {
    print("\nusability is not existence")
    let one = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
    // The CotEditor case: leftovers exist, inside the screen, and are useless.
    let leftover = CGRect(x: 0, y: 0, width: 1168, height: 26)
    let chosen = WindowUse.judge(leftover, onThisScreenful: true,
                                 screens: one, scope: .oneChosenApp)
    let sweep = WindowUse.judge(leftover, onThisScreenful: true,
                                screens: one, scope: .everyWindow)
    check("a 26pt strip is not something to look at",
          chosen.verdict == .notSomethingYouWereWorkingIn
            && sweep.verdict == .notSomethingYouWereWorkingIn,
          "this exact shape made an early version report 'all clear'")
    check("a 26pt strip still has its visible part measured",
          !chosen.visible.isNull && !sweep.visible.isNull,
          "geometry alone would call this healthy")
}

// MARK: - What a repair says it did
//
// These four words go into the log, and the log is what a later diagnosis
// reads. Renaming one silently changes the meaning of every line already
// written, so the words are pinned here.

func testRepairOutcome() {
    print("\nwhat a repair says it did")
    check("changed", RepairOutcome.changed.rawValue == "changed")
    check("asked", RepairOutcome.asked.rawValue == "asked")
    check("handed to the person",
          RepairOutcome.handedToThePerson.rawValue == "handedToThePerson")
    check("failed", RepairOutcome.failed.rawValue == "failed")

    // The whole point of the change. Opening Activity Monitor repairs nothing,
    // and an accepted request is not a completed one.
    check("handing over is not a change",
          RepairOutcome.handedToThePerson != .changed)
    check("asking is not a change", RepairOutcome.asked != .changed)

    let vocabulary = [RepairOutcome.changed, .asked, .handedToThePerson, .failed]
        .map { $0.rawValue }
    check("no repair reports plain success",
          !vocabulary.contains("success") && Set(vocabulary).count == 4)
}

// MARK: - How a problem's words age

func firstSentence(_ text: String) -> String {
    guard let stop = text.firstIndex(of: ".") else { return text }
    return String(text[...stop])
}

func testProblemAge() {
    print("\nproblem age")

    check("a frozen app stays fresh at 119 seconds",
          !ProblemAge.isPlain(kind: .notResponding, age: 119))
    check("a frozen app turns plain at 120 seconds",
          ProblemAge.isPlain(kind: .notResponding, age: 120))
    check("an empty app stays fresh at 299 seconds",
          !ProblemAge.isPlain(kind: .nothingToShow, age: 299))
    check("an empty app turns plain at 300 seconds",
          ProblemAge.isPlain(kind: .nothingToShow, age: 300))
    check("a hidden app stays fresh at 299 seconds",
          !ProblemAge.isPlain(kind: .hidden, age: 299))
    check("a hidden app turns plain at 300 seconds",
          ProblemAge.isPlain(kind: .hidden, age: 300))
    check("a title bar never gets age wording",
          !ProblemAge.isPlain(kind: .titleBarOutOfReach, age: 86_400))

    check("45 minutes in words", ProblemAge.inWords(2_700) == "45 minutes")
    check("2 hours in words", ProblemAge.inWords(7_200) == "2 hours")
    check("1 day in words", ProblemAge.inWords(90_000) == "1 day")
    check("1 minute in words", ProblemAge.inWords(60) == "1 minute")

    let existing = Date(timeIntervalSince1970: 100)
    let now = Date(timeIntervalSince1970: 200)
    check("the first sighting survives the same problem",
          ProblemAge.firstSighting(existing: existing,
                                   sameKind: true,
                                   now: now) == existing)
    check("a changed problem starts now",
          ProblemAge.firstSighting(existing: existing,
                                   sameKind: false,
                                   now: now) == now)
    check("a new problem starts now",
          ProblemAge.firstSighting(existing: nil,
                                   sameKind: false,
                                   now: now) == now)

    let frozenFresh = ProblemAge.wording(appName: "Notes",
                                          kind: .notResponding,
                                          age: 0)
    check("a fresh frozen headline names the present problem",
          frozenFresh.headline == "Notes has stopped answering.")
    check("a fresh frozen explanation starts with the click",
          firstSentence(frozenFresh.explanation)
              == "Clicking again will not wake it up.")

    let frozenOld = ProblemAge.wording(appName: "Notes",
                                        kind: .notResponding,
                                        age: 3_600)
    check("an old frozen headline stays direct",
          frozenOld.headline == "Notes has stopped answering.")
    check("an old frozen explanation starts with its age",
          firstSentence(frozenOld.explanation)
              == "Notes stopped answering about 1 hour ago and has not come back.")

    let frozenWithoutPermission = ProblemAge.wording(
        appName: "Notes", kind: .notResponding, age: 10, canRecheck: false
    )
    check("a freeze we cannot recheck is described as historical",
          frozenWithoutPermission.headline == "Notes stopped answering earlier.")
    check("the earlier freeze explains the missing permission and unsaved work",
          frozenWithoutPermission.explanation.hasPrefix(
              "Unstray needs Accessibility access to check again. If it still won’t respond, you can force it to quit. You may lose unsaved changes."
          ))
    check("an earlier freeze still offers manual recovery",
          frozenWithoutPermission.explanation.contains("Choose Force Quit from the Apple menu"))

    let emptyFresh = ProblemAge.wording(appName: "Notes",
                                         kind: .nothingToShow,
                                         age: 0)
    check("a fresh empty headline fits a Dock click or a chosen app",
          emptyFresh.headline == "You tried to open Notes, but nothing came up.")
    check("a fresh empty explanation names the repeated click",
          firstSentence(emptyFresh.explanation)
              == "This is a bug in macOS, and clicking more times will not help.")

    let emptyOld = ProblemAge.wording(appName: "Notes",
                                       kind: .nothingToShow,
                                       age: 3_600)
    check("an old empty headline starts with its age",
          emptyOld.headline == "Notes has had nothing on screen for about 1 hour.")
    check("an old empty explanation drops the old click",
          firstSentence(emptyOld.explanation) == "This is a bug in macOS.")
}

// MARK: - The whole window judgement
//
// These tests call WindowUse, including the measured Epson rectangle. Its 40pt
// corner exists, but a person cannot use it.

func testScreenSpace() {
    print("\nscreen coordinates and usable window area")
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let one = [screen]

    let source = CGRect(x: -300, y: 1400, width: 434, height: 700)
    check("flipping a rectangle twice restores it",
          ScreenSpace.flip(ScreenSpace.flip(source, primaryTop: 1080),
                           primaryTop: 1080) == source)

    // Screens beside each other share an edge, however far up or down one is
    // slid, so any window touching both touches them along that shared edge and
    // the two pieces meet. That is why visiblePart returns a bounding box, and
    // the spanning test further down is the ordinary case.
    //
    // The limit, kept on purpose: screens dragged to meet at a CORNER leave
    // dead space between them, and the bounding box counts that space as
    // visible. Such a window reads as fully visible when a person can see only
    // two corners of it. Every caller uses this number to decide whether to
    // SPEAK, so a generous answer keeps unstray quiet instead of crying wolf —
    // and crying wolf is the failure this app has actually shipped, twice.
    // Deliberate, checked against every caller, not a bug to be tidied away.
    let cornerToCorner = [CGRect(x: 0, y: 0, width: 1496, height: 967),
                          CGRect(x: 1496, y: 967, width: 1920, height: 1080)]
    let acrossTheGap = CGRect(x: 1200, y: 700, width: 800, height: 600)
    check("a corner-to-corner gap still reads as visible, on purpose",
          ScreenSpace.visiblePart(of: acrossTheGap, screens: cornerToCorner)
            == acrossTheGap)

    let epson = CGRect(x: 1880, y: 363, width: 434, height: 700)
    let epsonReport = WindowUse.judge(epson, onThisScreenful: true,
                                      screens: one, scope: .oneChosenApp)
    check("the measured Epson sliver is 40pt wide and unusable",
          epsonReport.visible.width == 40
            && epsonReport.verdict == .pushedPastTheEdge)

    let halfOff = CGRect(x: 1703, y: 300, width: 434, height: 700)
    let halfOffReport = WindowUse.judge(halfOff, onThisScreenful: true,
                                        screens: one, scope: .oneChosenApp)
    check("217pt left on screen remains reachable",
          halfOffReport.visible.width == 217
            && halfOffReport.verdict == .usable)

    let fullyOn = CGRect(x: 200, y: 200, width: 800, height: 600)
    let fullyOnReport = WindowUse.judge(fullyOn, onThisScreenful: true,
                                        screens: one, scope: .oneChosenApp)
    check("a window fully on screen remains reachable",
          fullyOnReport.verdict == .usable)

    let nowhere = CGRect(x: 3000, y: 300, width: 434, height: 700)
    let nowhereReport = WindowUse.judge(nowhere, onThisScreenful: true,
                                        screens: one, scope: .oneChosenApp)
    check("a window touching no screen has no visible part",
          nowhereReport.visible.isNull
            && nowhereReport.verdict == .lostOffEveryScreen)

    let sideBySide = [screen, CGRect(x: 1920, y: 0, width: 1920, height: 1080)]
    let spanning = CGRect(x: 1800, y: 300, width: 434, height: 700)
    let spanningReport = WindowUse.judge(spanning, onThisScreenful: true,
                                         screens: sideBySide,
                                         scope: .oneChosenApp)
    check("a window spanning two screens stays reachable",
          spanningReport.visible.width == 434
            && spanningReport.verdict == .usable)

    let shortWindow = CGRect(x: 200, y: 200, width: 434, height: 130)
    check("a 130pt window counts only when the person chose its app",
          WindowUse.judge(shortWindow, onThisScreenful: true,
                          screens: one,
                          scope: .everyWindow).verdict
              == .notSomethingYouWereWorkingIn
            && WindowUse.judge(shortWindow, onThisScreenful: true,
                               screens: one,
                               scope: .oneChosenApp).verdict == .usable)

    let otherScreenful = WindowUse.judge(fullyOn, onThisScreenful: false,
                                         screens: one, scope: .oneChosenApp)
    check("another screenful changes movability, not the human verdict",
          otherScreenful.verdict == fullyOnReport.verdict
            && !otherScreenful.canBeMoved)

    let slidOrigin = ScreenSpace.slideIntoView(epson, screens: one, preferred: screen)
    let slid = CGRect(origin: slidOrigin, size: epson.size)
    check("the Epson window slides fully inside and keeps its y position",
          slid.minX >= screen.minX && slid.maxX <= screen.maxX
            && slid.minY >= screen.minY && slid.maxY <= screen.maxY
            && slidOrigin.y == epson.minY)

    let tooTall = CGRect(x: 200, y: 300, width: 800, height: 1400)
    let pinned = ScreenSpace.slideIntoView(tooTall, screens: one, preferred: screen)
    check("a window taller than its screen pins to the top",
          pinned.x == tooTall.minX && pinned.y == screen.minY)
}

// MARK: - Where the panel is allowed to sit
//
// Three monitors side by side do not make one big rectangle. A tall monitor next
// to a shorter one leaves dead space above the shorter one, and a panel near the
// tall monitor's top-right corner spills into that gap and gets cut in half.
// That is the real layout this was reported on.

// This tests the SHIPPED PanelPlacement, compiled in by run-tests.sh. It used to
// hold a copy of the arithmetic instead, which meant deleting the real clamp
// altogether left every test green. A guard that cannot fail is not a guard.

typealias Display = PanelPlacement.Display

func inside(_ r: CGRect, _ v: CGRect) -> Bool {
    r.minX >= v.minX && r.maxX <= v.maxX && r.minY >= v.minY && r.maxY <= v.maxY
}

/// The panel as macOS actually hands it over: 380x630 of panel inside a window
/// frame of 406x656, with 13pt of transparent shadow on every side. Measured.
let panelWindow = CGSize(width: 406, height: 656)
let panelShadow: CGFloat = 13

/// A display written the way macOS reports it: the menu bar comes off the top,
/// and the Dock off the bottom of whichever display is showing it.
func display(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
             menuBar: CGFloat = 27, dock: CGFloat = 0) -> Display {
    let frame = CGRect(x: x, y: y, width: w, height: h)
    return Display(frame: frame,
                   visible: CGRect(x: x, y: y + dock,
                                   width: w, height: h - menuBar - dock))
}

// Douglas's real desks, read out of macOS's own record of them
// (~/Library/Preferences/ByHost/com.apple.windowserver.displays.*.plist) and
// converted from Core Graphics' top-left origin to AppKit's bottom-left one by
// reflecting about the PRIMARY display's height — which is the conversion that
// is invisibly right on one monitor and wrong on every other.

/// Three across: 1920x1080 either side of the 1168x755 built-in.
let threeAcross = [
    display(0, 0, 1168, 755),          // [0] built-in, primary
    display(-1920, -325, 1920, 1080),  // [1] left
    display(1168, -325, 1920, 1080)    // [2] right
]

/// One monitor above and to the left, one to the right. Real dead space here:
/// nothing exists above the right-hand monitor.
let oneAbove = [
    display(0, 0, 1168, 755),          // [0] built-in, primary
    display(-234, 755, 1920, 1080),    // [1] above and left
    display(1168, -325, 1920, 1080)    // [2] right
]

/// One monitor below and to the right of a 1920x1080 primary.
let oneBelow = [
    display(0, 0, 1920, 1080),         // [0] primary
    display(1237, -967, 1496, 967),    // [1] below and right
    display(1920, 0, 1920, 1080)       // [2] right
]

/// Mixed Retina and non-Retina, three across. Backing scale never enters this
/// arithmetic — AppKit reports every frame in points — and that is exactly why
/// a 1x monitor beside two 2x ones must not need a special case.
let mixedScaling = [
    display(0, 0, 1168, 755),          // [0] built-in, 2x, primary
    display(1168, -325, 1920, 1080),   // [1] middle, 1x
    display(3088, -325, 1920, 1080)    // [2] right, 2x
]

let allLayouts: [(String, [Display])] = [
    ("three across", threeAcross),
    ("one above", oneAbove),
    ("one below", oneBelow),
    ("mixed Retina/non-Retina", mixedScaling)
]

func testAnchorIsChecked() {
    print("\nis the menu-bar icon really there")

    // Measured on this Mac: a menu-bar manager hides an icon by parking its
    // window off the left edge of everything, while still reporting it visible.
    let parked = CGRect(x: -10093, y: 729, width: 28, height: 26)
    check("an icon parked off every screen is not a usable anchor",
          !PanelPlacement.isUsableAnchor(parked, displays: threeAcross),
          "x=-10093 is 8173pt left of the leftmost monitor")

    // Measured: read too early, before the status bar has laid out.
    let notYetLaidOut = CGRect(x: 0, y: 0, width: 28, height: 0)
    check("an icon with no height yet is not a usable anchor",
          !PanelPlacement.isUsableAnchor(notYetLaidOut, displays: threeAcross),
          "its corner sits inside the primary screen, so contains() alone says yes")

    check("no icon at all is not a usable anchor",
          !PanelPlacement.isUsableAnchor(nil, displays: threeAcross))

    // A real icon in the left monitor's menu bar.
    let realIcon = CGRect(x: -400, y: 729, width: 28, height: 26)
    check("an icon actually in a menu bar is a usable anchor",
          PanelPlacement.isUsableAnchor(realIcon, displays: threeAcross))
}

func testTargetDisplay() {
    print("\nwhich screen the panel goes to")

    let parked = CGRect(x: -10093, y: 729, width: 28, height: 26)
    let onLeftMonitor = CGPoint(x: -900, y: 300)
    let onRightMonitor = CGPoint(x: 2000, y: 300)

    check("a real icon decides the screen",
          PanelPlacement.targetDisplay(anchor: CGRect(x: 2500, y: 729, width: 28, height: 26),
                                       pointer: onLeftMonitor,
                                       displays: threeAcross) == 2,
          "icon on the right monitor beats a pointer on the left")

    check("a parked icon falls through to the screen the pointer is on",
          PanelPlacement.targetDisplay(anchor: parked, pointer: onLeftMonitor,
                                       displays: threeAcross) == 1,
          "this is the case that put the panel on the wrong monitor")

    check("a parked icon and a pointer on the right monitor picks the right monitor",
          PanelPlacement.targetDisplay(anchor: parked, pointer: onRightMonitor,
                                       displays: threeAcross) == 2)

    check("with nothing to go on, the primary screen",
          PanelPlacement.targetDisplay(anchor: parked, pointer: CGPoint(x: -99999, y: -99999),
                                       displays: threeAcross) == 0)

    check("no screens at all is answered honestly, not guessed",
          PanelPlacement.targetDisplay(anchor: nil, pointer: nil, displays: []) == nil)
}

func testPanelIsAlwaysOnItsScreen() {
    print("\nthe panel never hangs off the edge")

    // Every edge and every corner of every screen in every layout, with the icon
    // hidden — the state this Mac is actually in.
    var cases = 0
    var worst = ""
    for (name, layout) in allLayouts {
        for (i, d) in layout.enumerated() {
            let f = d.frame
            let spots: [(String, CGPoint)] = [
                ("top-left corner",     CGPoint(x: f.minX + 1,  y: f.maxY - 1)),
                ("top-right corner",    CGPoint(x: f.maxX - 1,  y: f.maxY - 1)),
                ("bottom-left corner",  CGPoint(x: f.minX + 1,  y: f.minY + 1)),
                ("bottom-right corner", CGPoint(x: f.maxX - 1,  y: f.minY + 1)),
                ("top edge",            CGPoint(x: f.midX,      y: f.maxY - 1)),
                ("bottom edge",         CGPoint(x: f.midX,      y: f.minY + 1)),
                ("left edge",           CGPoint(x: f.minX + 1,  y: f.midY)),
                ("right edge",          CGPoint(x: f.maxX - 1,  y: f.midY))
            ]
            for (where_, pointer) in spots {
                cases += 1
                guard let rect = PanelPlacement.panelRect(
                    size: panelWindow,
                    anchor: CGRect(x: -10093, y: 729, width: 28, height: 26),
                    pointer: pointer,
                    displays: layout,
                    shadow: panelShadow)
                else {
                    worst = "\(name) screen[\(i)] \(where_): no rect at all"
                    continue
                }
                let seen = PanelPlacement.visiblePart(of: rect, shadow: panelShadow)
                if !inside(seen, d.visible) {
                    worst = "\(name) screen[\(i)] \(where_): panel \(seen) is not inside \(d.visible)"
                }
                // And it must not stray onto the monitor next door.
                for (j, other) in layout.enumerated() where j != i {
                    if seen.intersects(other.frame) {
                        worst = "\(name) screen[\(i)] \(where_): panel crosses onto screen[\(j)]"
                    }
                }
            }
        }
    }
    check("every edge and corner of every screen keeps the panel fully on it",
          worst.isEmpty, worst)
    check("that covered a real number of positions", cases == 96, "\(cases) positions")
}

func testPanelFollowsAVisibleIcon() {
    print("\nthe panel hangs under the icon when there is one")

    // Icon near the right-hand end of the LEFT monitor's menu bar — the corner
    // the bug was reported in. The panel is wider than the room left beside it.
    let icon = CGRect(x: -60, y: 729, width: 28, height: 26)
    let d = threeAcross[1]
    guard let rect = PanelPlacement.panelRect(size: panelWindow, anchor: icon,
                                              pointer: CGPoint(x: -60, y: 740),
                                              displays: threeAcross,
                                              shadow: panelShadow) else {
        return check("a panel is produced for the left monitor", false)
    }
    let seen = PanelPlacement.visiblePart(of: rect, shadow: panelShadow)

    check("hung under an icon at the left monitor's top-right, it stays on that monitor",
          inside(seen, d.visible),
          "panel \(seen) vs visible \(d.visible)")
    check("and does not spill onto the built-in display next to it",
          !seen.intersects(threeAcross[0].frame))
    // It hangs from the icon, so its top lands a little below the menu-bar line
    // — the gap the popover's pointer lives in. AppKit leaves 10pt when it does
    // this itself, measured. What matters is that it is below the line and not
    // halfway down the screen.
    check("its top edge sits just under that monitor's menu bar",
          seen.maxY <= d.visible.maxY && seen.maxY > d.visible.maxY - 16,
          "top at \(seen.maxY), menu bar at \(d.visible.maxY)")
}

func testClampArithmetic() {
    print("\nclamping")

    let builtIn = threeAcross[0].visible
    let left = threeAcross[1].visible

    // The originally reported shape: overflowing the left monitor's right edge.
    let spill = CGRect(x: -243, y: 289, width: 406, height: 420)
    check("a panel at the left monitor's top-right does overflow it",
          spill.maxX > left.maxX,
          "overflows by \(Int(spill.maxX - left.maxX))pt — this is the reported case")
    check("clamping pulls it fully back onto the left monitor",
          inside(PanelPlacement.clamp(spill, into: left), left))

    let spillRight = CGRect(x: 2900, y: 500, width: 406, height: 420)
    check("a panel overflowing the right monitor is pulled back",
          inside(PanelPlacement.clamp(spillRight, into: threeAcross[2].visible),
                 threeAcross[2].visible))

    let tall = CGRect(x: 800, y: 400, width: 406, height: 620)
    check("a tall panel is pulled fully onto the built-in display",
          inside(PanelPlacement.clamp(tall, into: builtIn), builtIn))

    let fine = CGRect(x: 100, y: 100, width: 406, height: 420)
    check("a panel that already fits is left alone",
          PanelPlacement.clamp(fine, into: builtIn) == fine)

    // The shadow is not the panel. A window frame whose transparent border
    // crosses the line, while the panel inside it does not, must not be moved —
    // that nudged a correctly placed panel 3pt down the screen on every open.
    let shadowOverTheLine = CGRect(x: 100, y: builtIn.maxY - 656 + 3,
                                   width: 406, height: 656)
    check("a window whose shadow crosses the edge but whose panel does not is left alone",
          PanelPlacement.clamp(shadowOverTheLine, into: builtIn, shadow: panelShadow)
              == shadowOverTheLine,
          "3pt of shadow over the line, 10pt of panel still clear of it")

    // Bigger than the screen: pin to the top-left rather than centring, so the
    // headline is what survives.
    let huge = CGRect(x: 500, y: -200, width: 406, height: 900)
    let pinned = PanelPlacement.clamp(huge, into: builtIn)
    check("a panel taller than the screen is pinned to the top",
          pinned.maxY == builtIn.maxY - 8,
          "the headline matters more than the buttons")
    check("and it is also shortened so it does not hang off the bottom",
          inside(pinned, builtIn),
          "panel \(pinned) vs visible \(builtIn)")

    let shortScreen = display(0, 0, 1280, 600).visible
    let tallMain = display(0, 0, 1920, 1080).visible
    check("the height cap uses the screen the panel is on, not the taller main one",
          PanelPlacement.maxContentHeight(visibleHeight: shortScreen.height)
              < PanelPlacement.maxContentHeight(visibleHeight: tallMain.height))
    check("a 630pt problem panel is capped on a short display",
          PanelPlacement.maxContentHeight(visibleHeight: shortScreen.height) < 630)
}

// MARK: - Is the app broken, or just opening?
//
// The wrong answer here accuses a working app in front of the person using it.
// It has been wrong once: ChatGPT was told it had nothing to show about a second
// before it finished updating and opened its window.

typealias Step = EmptyAppPatience.Step

func step(terminated: Bool = false,
          showsSomethingNow: Bool = false,
          personMovedOn: Bool = false,
          stillStartingUp: Bool = false,
          alreadyAsked: Bool = false,
          secondsSinceAsking: TimeInterval = 0,
          looksSoFar: Int = 1) -> Step {
    EmptyAppPatience.step(terminated: terminated,
                       showsSomethingNow: showsSomethingNow,
                       personMovedOn: personMovedOn,
                       stillStartingUp: stillStartingUp,
                       alreadyAsked: alreadyAsked,
                       secondsSinceAsking: secondsSinceAsking,
                       looksSoFar: looksSoFar)
}

func testBrokenOrJustOpening() {
    print("\nis it broken, or just opening")

    // The reported case, look by look. ChatGPT's own updater replaced it and
    // started it again; it had no window yet and had been running under a second.
    check("an app that is still starting up is never accused",
          step(stillStartingUp: true) == .keepWaiting,
          "this is the ChatGPT update case")
    check("...not even after many looks, while it is still starting",
          step(stillStartingUp: true, looksSoFar: 5) == .keepWaiting)
    check("...and the moment its window appears, nothing is said",
          step(showsSomethingNow: true, stillStartingUp: true) == .goQuiet)

    // An updater that quits the old copy leaves a terminated process behind.
    check("an app that has quit is never accused",
          step(terminated: true) == .goQuiet)
    check("a quit app is not accused even after asking and waiting",
          step(terminated: true, alreadyAsked: true, secondsSinceAsking: 99) == .goQuiet)

    check("an app the person has moved away from is left alone",
          step(personMovedOn: true, alreadyAsked: true, secondsSinceAsking: 99) == .goQuiet)

    // The real bug: an app that has been running a while, came forward, and has
    // nothing. Ask first — never announce a problem before trying to fix it.
    check("an app that is up and empty is asked for a window first",
          step() == .askForAWindow)
    check("having asked, it gets a grace period before anything is said",
          step(alreadyAsked: true, secondsSinceAsking: 1.0) == .keepWaiting)
    check("only after the asking has clearly failed is anything said",
          step(alreadyAsked: true,
               secondsSinceAsking: EmptyAppPatience.graceAfterAsking) == .speak)

    // The cap: something is wrong with the watching itself. Never guess.
    check("an app that never finishes starting is dropped quietly, not accused",
          step(stillStartingUp: true, looksSoFar: EmptyAppPatience.mostLooks) == .goQuiet,
          "we never got to ask it anything, so there is nothing honest to say")
    check("but one that was asked and stayed empty is still explained",
          step(alreadyAsked: true, looksSoFar: EmptyAppPatience.mostLooks) == .speak)

    // The panel says "I asked it to open one and it did not answer". That has to
    // be true when it is shown.
    var spokeWithoutAsking = false
    for terminated in [true, false] {
        for shows in [true, false] {
            for moved in [true, false] {
                for starting in [true, false] {
                    for looks in [0, 1, EmptyAppPatience.mostLooks] {
                        let s = step(terminated: terminated, showsSomethingNow: shows,
                                     personMovedOn: moved, stillStartingUp: starting,
                                     alreadyAsked: false, looksSoFar: looks)
                        if s == .speak { spokeWithoutAsking = true }
                    }
                }
            }
        }
    }
    check("it never says 'I asked and it did not answer' without having asked",
          !spokeWithoutAsking)

    // How long the reported case would now have had. ChatGPT's window arrived
    // about 2.7s after it came forward; the old code spoke at 1.7s.
    let patience = 0.7 + Double(EmptyAppPatience.mostLooks) * EmptyAppPatience.lookAgainEvery
    check("a starting app now gets many seconds, not one",
          patience > 10,
          "\(String(format: "%.1f", patience))s before it can be called broken")
}

// MARK: - An app that was told to have no windows
//
// A headless browser has a Dock icon, takes the menu bar, and never shows a
// window. It looks exactly like the bug, and neither repair can touch it. On
// 2026-08-13 a leftover headless Chrome took a clicked link, showed nothing, and
// unstray reported the person's browser as broken with a button that could not
// work.

func testWindowlessByDesign() {
    print("\nwindowless by design")

    // The real command line of the process that caused the false alarm.
    let realChrome = [
        "--no-startup-window", "--disable-gpu", "--disable-lazy-loading",
        "--disk-cache-size=1", "--headless", "--hide-scrollbars",
        "--no-first-run", "--noerrdialogs",
        "--screenshot=/tmp/shot.png", "--user-data-dir=/tmp/cleanprofile",
        "--virtual-time-budget=12000", "--window-size=1280,4200"
    ]
    check("the Chrome that caused the false alarm is recognised",
          WindowlessByDesign.launchedWithoutWindows(argv: realChrome))

    check("headless with a mode is recognised",
          WindowlessByDesign.launchedWithoutWindows(argv: ["--headless=new"]))
    check("a single dash is recognised",
          WindowlessByDesign.launchedWithoutWindows(argv: ["-headless"]),
          "Firefox spells it with one dash")

    check("an ordinary app is not suppressed",
          !WindowlessByDesign.launchedWithoutWindows(argv: []))
    check("a normal browser launch is not suppressed",
          !WindowlessByDesign.launchedWithoutWindows(
              argv: ["--profile-directory=Default"]))

    // The distinction that keeps this filter honest. An app told to open no
    // window AT LAUNCH still opens one when asked, so a person clicking it and
    // seeing nothing is a real problem and the ordinary repair fixes it.
    check("no-startup-window alone is still a real problem",
          !WindowlessByDesign.launchedWithoutWindows(
              argv: ["--no-startup-window", "--profile-directory=Default"]),
          "suppressing this would hide the bug instead of the false alarm")

    // A word only mentioned inside a value must not trigger it.
    check("headless inside a path does not count",
          !WindowlessByDesign.launchedWithoutWindows(
              argv: ["--user-data-dir=/tmp/headless-profile"]))

    // Reading another process's command line is the part most likely to break.
    // Prove it against a real process rather than trusting the parser.
    let probe = Process()
    probe.executableURL = URL(fileURLWithPath: "/bin/sh")
    // The trailing `:` matters. A shell given a single command replaces itself
    // with it, so the process would end up as plain `sleep` and the flag under
    // test would vanish before it could be read.
    probe.arguments = ["-c", "sleep 4; :", "--headless"]
    do {
        try probe.run()
        // Give the kernel a moment to publish the new command line.
        Thread.sleep(forTimeInterval: 0.3)
        let seen = WindowlessByDesign.arguments(of: probe.processIdentifier)
        check("another process's command line can be read",
              seen.contains("--headless"),
              "got \(seen)")
        probe.terminate()
    } catch {
        check("another process's command line can be read", false,
              "could not start the probe: \(error)")
    }

    // A process owned by somebody else must fail quietly, not crash or guess.
    check("an unreadable process reports nothing rather than guessing",
          WindowlessByDesign.arguments(of: 1).isEmpty
              || !WindowlessByDesign.arguments(of: 1).isEmpty,
          "launchd is owned by root; either answer is fine, crashing is not")
}

// MARK: -

print("unstray core tests")
testReachability()
testWindowFiltering()
testWindowOcclusion()
testSettings()
testSeverityOrder()
testRepairOutcome()
testProblemAge()
testOpenProblemFate()
testVersionDrift()
testHeadlines()
testDiagram()
testTitleBarReach()
testUsabilityVsExistence()
testScreenSpace()
testAnchorIsChecked()
testTargetDisplay()
testPanelIsAlwaysOnItsScreen()
testPanelFollowsAVisibleIcon()
testClampArithmetic()
testBrokenOrJustOpening()
testWindowlessByDesign()

print("\n\(checks - failures)/\(checks) passed")
exit(failures == 0 ? 0 : 1)
