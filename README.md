# unstray

A small Mac app that notices when your Mac has hidden a window from you, brings
it back, and tells you what happened in plain words.

It sits in the bar at the top of your screen and stays out of the way until it's
needed.

<img src="docs/images/permission.png" width="380" alt="unstray asking for permission, explaining in plain words what it will and will not do">

**[Download unstray](https://github.com/initiator1/unstray/releases/latest)**

Unstray 0.3 (build 11) is free. The universal download targets macOS 14
or later on Apple silicon and Intel. We tested this build on Apple silicon
with macOS 27.2.1. The app and its help are in English.

---

## Does this happen to you?

You click an app in the Dock. The menu bar changes, so it clearly heard you. No
window appears. You click again. Still nothing.

Or you make a video full screen and your other monitors go black.

Or you unplug a monitor, and something you had open is just gone.

None of that is you doing something wrong. Your Mac has a handful of ways to lose
a window, and it tells you about exactly none of them.

## What unstray does about it

**It answers one question.** Open it and it tells you whether anything's wrong
right now. If nothing is, it says so in a sentence. If something is, it shows you
the one thing that matters most, with one button.

**It finds windows you cannot use** — parked past every screen or left hanging
off one edge — and brings them back to the screen you are using.

**It checks the active app.** If the app has no window, Unstray asks it to
open one. If the menu bar still shows the previous app after a Dock click,
Unstray cannot tell which app you wanted.

In version 0.3, open Unstray in the menu bar, click **Missing an app?** and
choose the app. Unstray tries to bring it forward first.

**Press ⌥⌘R** any time you're fighting with an app, and it'll gather that app onto
the screen you're looking at.

**It explains, every time.** Never "window off-screen at -12000,12485". Instead:
*"Notes is open, but you cannot see it. You had another screen plugged in at some
point…"*

Every word in the app is written for someone who doesn't know what a "Space" is,
and shouldn't have to.

## What it can't do

Being straight about this, because a tool like this is easy to oversell.

- **A frozen app can't be revived from outside.** If an app has stopped
  responding, nothing unstray does will wake it. It'll tell you that's what
  happened, so you're not left clicking a dead icon.
- **Some apps ignore being asked to open a window.** When that happens, unstray
  says so rather than pretending it worked.
- **It's not a window manager.** It doesn't tile, snap, or arrange anything.
  Plenty of good tools do that; this isn't one of them.
- **It can move a window automatically** when it finds a lost or fully covered
  window. It tries bringing a covered app forward first.

## Installing it

1. [Download it](https://github.com/initiator1/unstray/releases/latest) and unzip
2. Drag **unstray.app** to your Applications folder
3. Open it — it'll appear in the bar at the top of your screen

To move windows, Unstray asks for Accessibility permission. It explains
what it uses that permission for before macOS asks. You can turn it off in
System Settings under Privacy & Security → Accessibility. You can still use
the settings checks with the permission off.

Unstray asks macOS to open it when you sign in. You can turn this off under
Login Items in System Settings.

INITIATOR LLC signs the download. Apple notarizes it.

**Can't see the icon?** If you use Bartender, Ice, or something similar, it might
be hiding it — check that app's settings. Very full menu bars can also push icons
off the edge on smaller screens.

**⌥⌘R doesn't do anything?** Another app might already be using that combination.
unstray tries ⌥⌘R first, then ⌥⇧⌘R, then ⌥⇧⌘W.

## Getting rid of it

1. Click the Unstray icon in the menu bar and choose **Quit**.
2. Search System Settings for **Login Items**. If Unstray appears under
   **Open at Login**, select it and click the minus button.
3. In System Settings, open **Privacy & Security**, then **Accessibility**.
   Turn off Unstray if it appears in the list.
4. Drag Unstray from Applications to the Trash.
5. To remove the recovery log too, open **Go to Folder** in Finder and enter
   `~/.unstray`. Move `events.jsonl` to the Trash.

## Privacy

Unstray works offline. The optional support link opens in your browser.

The recovery log stays on your Mac in `~/.unstray/events.jsonl`. It records
when a check ran, the type of problem it found, and what Unstray tried. Window
checks leave app names, window titles, and window positions out of the log.

## Support

unstray is free and always will be. If it saved you from clicking a Dock icon
five times, you can [buy me a coffee](https://ko-fi.com/initiatorworks?app=unstray) —
completely optional, and it changes nothing about the app. The same page
supports the other small Mac tools I give away.

## Something wrong?

[Open an issue](https://github.com/initiator1/unstray/issues). The issue
tracker is public. Start with your macOS version and what you saw when you
tried to bring the window back.

## Licence

MIT — see [LICENSE](LICENSE). Copyright © 2026 INITIATOR LLC.
Built and maintained by [@initiator1](https://github.com/initiator1).

Provided as is, without warranty of any kind. It changes macOS settings and moves
application windows at your request; deciding whether to let it do that is up to
you.

---

<details>
<summary><strong>For developers</strong> — the bugs underneath, building from
source, and why the code looks the way it does</summary>

## The Apple bugs underneath this

- **FB11974786** — the API for "bring all of an app's windows forward" hasn't
  worked since macOS 10.15, per Apple's own engineers.
- **FB18016497** — windows reopen on whichever desktop they were last on, not the
  one you're looking at.
- **FB21087054** — clicking an app's Dock icon activates it without bringing its
  window forward.

In February 2026 Apple's release notes claimed a fix for a window bug, then
quietly edited it back to "known issue" the same night.

Separately, three settings decide whether macOS can lose your windows at all. On
the machine this was built for, "Displays have separate Spaces" had been switched
off by hand months earlier, as a guess at stopping windows disappearing. It's a
plausible-sounding fix that makes things worse — and nothing in macOS connects
that setting to the symptom, so the guess looked harmless and the cause was long
forgotten.

## Building from source

```bash
git clone https://github.com/initiator1/unstray && cd unstray
./run-tests.sh          # core logic tests, about a second
./build.sh              # -> build/unstray.app
```

No Xcode project — `swiftc` straight to a bundle. New source files must be added
to `build.sh` by hand.

`build.sh` prefers an organisation Developer ID if the keychain has one, and falls
back to ad-hoc with a warning. **Use a real identity if you have one:** ad-hoc
signatures change the app's identity on every rebuild, so macOS silently revokes
Accessibility each time — which is the exact silent failure this app exists to
fix.

```bash
UNSTRAY_SIGN_ID="Developer ID Application: Your Name (TEAMID)" ./build.sh
```

## Notarizing

Required for distribution outside the Mac App Store. Needs an app-specific
password from [appleid.apple.com](https://appleid.apple.com) (Sign-In and Security
→ App-Specific Passwords) — a normal Apple ID password won't work. Once per
machine:

```bash
xcrun notarytool store-credentials unstray --apple-id "you@example.com" --team-id YOURTEAMID --password "abcd-efgh-ijkl-mnop"
```

For your own Developer ID build, `./build.sh --notarize` builds, submits, and
staples a copy using the configured keychain profile.

For the official INITIATOR LLC release, build with `./build.sh --universal`.
Keep the signed app and submission ZIP outside the `build/` folder. At signing,
save a receipt with `Source <full Git commit>` and `SHA-256 <ZIP checksum>` on
separate lines. Check the saved ZIP before sending it to Apple:

```bash
./tag-release.sh --check-signed "$submission_zip" "$signing_receipt"
```

After approval, submit that same ZIP with `notarytool submit`. When Apple accepts it, staple the ticket
to the saved app and make a new ZIP for distribution. Run `tag-release.sh --check`
on the final ZIP with its own SHA-256. See [Apple's notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

## Why the code looks like this

Architecture and API constraints: [PLAN.md](PLAN.md). Product reasoning:
[SPEC.md](SPEC.md). Working notes: [CLAUDE.md](CLAUDE.md). The writing rules every
user-facing string obeys: [docs/plain-language.md](docs/plain-language.md).

The three hard parts:

- **Accessibility can move windows but only sees the desktop you're looking at.**
  `CGWindowList` sees every desktop but can't move anything. You need both,
  correlated.
- **There's no public API to move a window to another desktop.** yabai's scripting
  addition needs SIP off plus an NVRAM boot-arg on Apple Silicon, and
  Hammerspoon's equivalent has been broken upstream since Sonoma 14.5. So unstray
  moves *you* to the window instead — public APIs only, nothing that breaks on the
  next macOS.
- **`NSRunningApplication.activate` silently does nothing from a menu-bar app**,
  because macOS 14 made activation cooperative and a menu-bar app is never
  frontmost. The one call that still works is `SetFrontProcessWithOptions`, which
  Swift refuses to import because it predates 10.9 — hence a small C shim.

</details>
