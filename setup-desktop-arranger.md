Install the macOS Desktop Icon Arranger on this machine.

This tool arranges all Desktop icons into a sorted (A-Z) left-side column grid,
Windows-style. It is triggered by the keyboard shortcut Ctrl+Option+Cmd+A from
anywhere. Mounted volumes (e.g. Macintosh HD) are left in their macOS-managed
positions. The arrangement uses a two-pass staging approach to prevent icons
from accidentally being dropped into folders during rearrangement.

Follow these steps in order. Run each bash command, wait for it to succeed, then
continue. Do not skip any step.

---

## Step 1 — Create the Scripts directory

```bash
mkdir -p ~/Scripts
```

---

## Step 2 — Write the Swift source file

Write the following content exactly to `~/Scripts/arrange_desktop_drag2.swift`:

```swift
#!/usr/bin/swift
import Cocoa
import ApplicationServices

// ── Grid layout ───────────────────────────────────────────────────────────────
let marginLeft:  CGFloat = 55
let marginTop:   CGFloat = 50
let iconStepX:   CGFloat = 80
let iconStepY:   CGFloat = 90
let dockBuffer:  CGFloat = 85
let screenH:     CGFloat = NSScreen.main!.frame.height
let iconsPerCol  = Int((screenH - marginTop - dockBuffer) / iconStepY)

// ── Desktop prefix used to distinguish files from mounted volumes ─────────────
// Volumes (e.g. Macintosh HD) have AX URL "file:///" or "file:///Volumes/…".
// Desktop items have "file:///Users/<user>/Desktop/…".
// Using kAXURLAttribute avoids reading ~/Desktop via FileManager, which is
// TCC-blocked in launchd context on macOS Sequoia.
let desktopPrefix: String = {
    let home = NSHomeDirectory()
    return "file://" + home + "/Desktop/"
}()

// ── AX helpers ────────────────────────────────────────────────────────────────
func axChildren(_ el: AXUIElement) -> [AXUIElement] {
    var ref: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref)
    return (ref as? [AXUIElement]) ?? []
}
func axRole(_ el: AXUIElement) -> String {
    var ref: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &ref)
    return (ref as? String) ?? ""
}
func axTitle(_ el: AXUIElement) -> String {
    var ref: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &ref)
    return (ref as? String) ?? ""
}
func axURL(_ el: AXUIElement) -> String {
    var ref: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXURLAttribute as CFString, &ref)
    if let url = ref as? URL { return url.absoluteString }
    return (ref as? String) ?? ""
}
func axPosition(_ el: AXUIElement) -> CGPoint {
    var ref: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &ref)
    var pt = CGPoint.zero
    if let v = ref { AXValueGetValue(v as! AXValue, .cgPoint, &pt) }
    return pt
}

// ── Find Finder's desktop icon group ─────────────────────────────────────────
guard let finder = NSWorkspace.shared.runningApplications
        .first(where: { $0.bundleIdentifier == "com.apple.finder" }) else {
    print("ERROR: Finder not running"); exit(1)
}
let finderAX = AXUIElementCreateApplication(finder.processIdentifier)

var desktopGroup: AXUIElement? = nil
outer: for child in axChildren(finderAX) {
    if axRole(child) == "AXScrollArea" {
        for kid in axChildren(child) {
            if axRole(kid) == "AXGroup" { desktopGroup = kid; break outer }
        }
    }
}
guard let deskGroup = desktopGroup else { print("ERROR: desktop group not found"); exit(1) }

// ── Collect and sort file icons (skip volumes — macOS manages their position) ──
// Sort order: folders first (A-Z), then other types grouped by extension (A-Z),
// then A-Z by name within each group.
struct Icon: Comparable {
    let name: String; let el: AXUIElement
    let isFolder: Bool; let fileType: String
    static func <(a: Icon, b: Icon) -> Bool {
        if a.isFolder != b.isFolder { return a.isFolder }
        if a.fileType != b.fileType { return a.fileType < b.fileType }
        let al = a.name.lowercased(), bl = b.name.lowercased()
        return al < bl || (al == bl && a.name < b.name)
    }
}
var icons: [Icon] = []
for el in axChildren(deskGroup) {
    let name = axTitle(el)
    guard !name.isEmpty else { continue }
    let url = axURL(el)
    if url.hasPrefix(desktopPrefix) {
        var isDir: ObjCBool = false
        if let fileURL = URL(string: url) {
            FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir)
        }
        let isFolder = isDir.boolValue
        let fileType = isFolder ? "" : (URL(string: url)?.pathExtension.lowercased() ?? "")
        icons.append(Icon(name: name, el: el, isFolder: isFolder, fileType: fileType))
    } else {
        print("⊘ skipping '\(name)' (volume — managed by macOS)")
    }
}
icons.sort()
print("Arranging \(icons.count) icons  (iconsPerCol=\(iconsPerCol))")

// Bring Finder to front
finder.activate(options: [])
Thread.sleep(forTimeInterval: 0.4)

// ── Fast drag ─────────────────────────────────────────────────────────────────
func drag(from src: CGPoint, to dst: CGPoint) {
    let s = CGEventSource(stateID: .hidSystemState)
    CGWarpMouseCursorPosition(src)
    Thread.sleep(forTimeInterval: 0.08)
    CGEvent(mouseEventSource: s, mouseType: .leftMouseDown,
            mouseCursorPosition: src, mouseButton: .left)!.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.08)
    for i in 1...5 {
        let t = CGFloat(i) / 5.0
        let pt = CGPoint(x: src.x + (dst.x - src.x) * t,
                         y: src.y + (dst.y - src.y) * t)
        CGEvent(mouseEventSource: s, mouseType: .leftMouseDragged,
                mouseCursorPosition: pt, mouseButton: .left)!.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.003)
    }
    CGEvent(mouseEventSource: s, mouseType: .leftMouseUp,
            mouseCursorPosition: dst, mouseButton: .left)!.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.25)
}

// ── Two-pass arrangement ──────────────────────────────────────────────────────
// Pass 1 moves displaced icons to a clear staging zone (x≈800, screen centre).
// Pass 2 places them at final positions — the left grid is empty at this point,
// so no icon can accidentally be dropped into a folder that sits at the target.

var moved = 0; var skipped = 0

// Compute final target for each icon
let targets: [(x: CGFloat, y: CGFloat)] = icons.indices.map { i in
    let col = i / iconsPerCol
    let row = i % iconsPerCol
    return (marginLeft + CGFloat(col) * iconStepX, marginTop + CGFloat(row) * iconStepY)
}

// Find which icons are displaced
var toMove: [Int] = []  // indices into `icons`
for (i, icon) in icons.enumerated() {
    let cur = axPosition(icon.el)
    let t = targets[i]
    if hypot(cur.x - t.x, cur.y - t.y) < 8 {
        print("✓ '\(icon.name)' already at (\(Int(t.x)),\(Int(t.y)))")
        skipped += 1
    } else {
        toMove.append(i)
    }
}

if toMove.isEmpty {
    print("Done. moved=0  skipped=\(skipped)")
    exit(0)
}

// Staging layout: columns at x=800, 880, 960, … (safe middle zone)
let stagingX0: CGFloat = 800
let stagingStep: CGFloat = 80

print("Staging \(toMove.count) icon(s) to clear zone before placement...")
for (j, i) in toMove.enumerated() {
    let cur = axPosition(icons[i].el)
    let sx = stagingX0 + CGFloat(j / iconsPerCol) * stagingStep
    let sy = marginTop  + CGFloat(j % iconsPerCol) * iconStepY
    print("  stage '\(icons[i].name)' → (\(Int(sx)),\(Int(sy)))")
    drag(from: CGPoint(x: cur.x + 32, y: cur.y + 32),
         to:   CGPoint(x: sx  + 32, y: sy  + 32))
}

print("Placing \(toMove.count) icon(s) at final positions...")
for (_, i) in toMove.enumerated() {
    let t = targets[i]
    let cur = axPosition(icons[i].el)
    print("→ '\(icons[i].name)'  (\(Int(cur.x)),\(Int(cur.y))) → (\(Int(t.x)),\(Int(t.y)))")
    drag(from: CGPoint(x: cur.x + 32, y: cur.y + 32),
         to:   CGPoint(x: t.x  + 32, y: t.y  + 32))
    moved += 1
}

print("Done. moved=\(moved)  skipped=\(skipped)")
```

---

## Step 3 — Compile the Swift source to a binary

```bash
swiftc ~/Scripts/arrange_desktop_drag2.swift \
    -o ~/Scripts/arrange_desktop_drag2 \
    -framework Cocoa -framework ApplicationServices \
    && echo "Compiled OK"
```

If compilation fails, check that Xcode Command Line Tools are installed:
`xcode-select --install`

---

## Step 4 — Create the Automator Quick Action

Determine the current user's home directory dynamically and create the service bundle:

```bash
mkdir -p ~/Library/Services/"Arrange Desktop Icons.workflow"/Contents
```

Then write the workflow file. Use the actual expanded value of `$HOME` (not the literal string) in the COMMAND_STRING field — get it with `echo $HOME` first, then substitute it into the plist:

```bash
HOME_DIR="$HOME"
cat > ~/Library/Services/"Arrange Desktop Icons.workflow"/Contents/document.wflow << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>AMApplicationBuild</key><string>521.1</string>
    <key>AMApplicationVersion</key><string>2.10</string>
    <key>AMDocumentVersion</key><string>2</string>
    <key>actions</key>
    <array>
        <dict>
            <key>action</key>
            <dict>
                <key>AMAccepts</key>
                <dict>
                    <key>Container</key><string>List</string>
                    <key>Optional</key><true/>
                    <key>Types</key><array><string>com.apple.cocoa.string</string></array>
                </dict>
                <key>AMActionVersion</key><string>2.0.3</string>
                <key>AMApplication</key><array><string>Automator</string></array>
                <key>AMParameterProperties</key>
                <dict>
                    <key>COMMAND_STRING</key><dict/>
                    <key>CheckedForUserDefaultShell</key><dict/>
                    <key>inputMethod</key><dict/>
                    <key>shell</key><dict/>
                    <key>source</key><dict/>
                </dict>
                <key>AMProvides</key>
                <dict>
                    <key>Container</key><string>List</string>
                    <key>Types</key><array><string>com.apple.cocoa.string</string></array>
                </dict>
                <key>ActionBundlePath</key>
                <string>/System/Library/Automator/Run Shell Script.action</string>
                <key>ActionName</key><string>Run Shell Script</string>
                <key>ActionParameters</key>
                <dict>
                    <key>COMMAND_STRING</key>
                    <string>${HOME_DIR}/Scripts/arrange_desktop_drag2</string>
                    <key>CheckedForUserDefaultShell</key><true/>
                    <key>inputMethod</key><integer>0</integer>
                    <key>shell</key><string>/bin/zsh</string>
                    <key>source</key><string></string>
                </dict>
                <key>BundleIdentifier</key>
                <string>com.apple.automator.runShellScript</string>
                <key>CFBundleVersion</key><string>2.0.3</string>
                <key>CanShowSelectedItemsWhenRun</key><false/>
                <key>CanShowWhenRun</key><true/>
                <key>Category</key><array><string>AMCategoryUtilities</string></array>
                <key>Class Name</key><string>RunShellScriptAction</string>
                <key>InputUUID</key><string>A1B2C3D4-E5F6-7890-ABCD-EF1234567890</string>
                <key>Keywords</key>
                <array>
                    <string>Shell</string><string>Script</string>
                    <string>Command</string><string>Run</string><string>Unix</string>
                </array>
                <key>OutputUUID</key><string>B2C3D4E5-F6A7-8901-BCDE-F12345678901</string>
                <key>UUID</key><string>C3D4E5F6-A7B8-9012-CDEF-123456789012</string>
                <key>UnlockTimeout</key><integer>0</integer>
            </dict>
        </dict>
    </array>
    <key>connectors</key><dict/>
    <key>workflowMetaData</key>
    <dict>
        <key>serviceInputTypeIdentifier</key>
        <string>com.apple.Automator.nothing</string>
        <key>serviceOutputTypeIdentifier</key>
        <string>com.apple.Automator.nothing</string>
        <key>serviceProcessesInput</key><integer>0</integer>
        <key>workflowTypeIdentifier</key>
        <string>com.apple.Automator.servicesMenu</string>
    </dict>
</dict>
</plist>
PLIST
echo "Workflow written"
```

Then write the `Info.plist` bundle metadata — **this file is required** for macOS to
recognise the workflow as a Service. Without it the entry never appears in System Settings.

```bash
cat > ~/Library/Services/"Arrange Desktop Icons.workflow"/Contents/Info.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.apple.automator.Arrange Desktop Icons</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Arrange Desktop Icons</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>Arrange Desktop Icons</string>
            </dict>
            <key>NSMessage</key>
            <string>runWorkflowAsService</string>
            <key>NSRequiredContext</key>
            <dict/>
        </dict>
    </array>
</dict>
</plist>
EOF
echo "Info.plist written"
```

---

## Step 5 — Register and assign the keyboard shortcut (Ctrl+Option+Cmd+A)

First, enable the service and reload the services daemon:

```bash
defaults write pbs NSServicesStatus -dict-add \
    '"(null) - Arrange Desktop Icons - runWorkflowAsService"' \
    '{enabled_context_menu = 1; enabled_services_menu = 1; key_equivalent = "@^~a"; presentation_modes = {ContextMenu = 0; ServicesMenu = 1;};}'
killall pbs 2>/dev/null; sleep 1; /System/Library/CoreServices/pbs -update
echo "Service enabled"
```

Then assign the shortcut manually via System Settings — the `defaults write` command
alone does not reliably bind the key in the UI:

1. Open **System Settings → Keyboard → Keyboard Shortcuts → Services → General**
2. Find **"Arrange Desktop Icons"** — it will show **"None"**
3. **Double-click "None"** and press **Ctrl+Option+Cmd+A**
4. Click elsewhere to confirm

---

## Step 6 — Grant Accessibility permission

The binary uses macOS Accessibility APIs to move Finder icons. It needs one-time
approval in System Settings.

Run this to trigger the permission prompt:
```bash
~/Scripts/arrange_desktop_drag2
```

If a System Settings dialog appears asking for Accessibility access, click
**Open System Settings**, then enable the toggle for the binary or for Terminal.

If no prompt appears and icons don't move, open manually:
**System Settings → Privacy & Security → Accessibility**
and add `~/Scripts/arrange_desktop_drag2` (drag the file in or click the + button).

---

## Step 7 — Activate the service and assign the shortcut

Reload the services daemon to pick up the workflow bundle (including `Info.plist`):

```bash
killall pbs 2>/dev/null; sleep 1; /System/Library/CoreServices/pbs -update
echo "Services reloaded"
```

Then open **System Settings → Keyboard → Keyboard Shortcuts → Services → General**.
"Arrange Desktop Icons" should now appear. If it doesn't, close and reopen System Settings.

Assign the shortcut:
1. **Double-click "None"** next to "Arrange Desktop Icons"
2. Press **Ctrl+Option+Cmd+A**
3. Click elsewhere to confirm

> Note: a session restart is NOT required — reloading `pbs` is sufficient.

---

## Step 8 — Verify

Run the binary directly to confirm it works:
```bash
~/Scripts/arrange_desktop_drag2
```

Expected output: icons listed as `✓ already at (…)` or `→ moved`, ending with
`Done. moved=N  skipped=M`.

Then press **Ctrl+Option+Cmd+A** from any app to confirm the keyboard shortcut works.

---

## Optional: Launch Agent for auto-arrange on Desktop changes

**Current preference: keep the Launch Agent unloaded.** The keyboard shortcut
(Ctrl+Option+Cmd+A) is the sole trigger — auto-arrange on file change is disabled.

### Create the plist

```bash
cat > ~/Library/LaunchAgents/com.user.desktop-arranger.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.user.desktop-arranger</string>

    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>/Users/ngchoongwei/Scripts/arrange_desktop.sh</string>
    </array>

    <!-- Watch the Desktop folder; launchd fires this job on any change -->
    <key>WatchPaths</key>
    <array>
        <string>/Users/ngchoongwei/Desktop</string>
    </array>

    <!-- Minimum seconds between consecutive launches (throttle rapid bursts) -->
    <key>ThrottleInterval</key>
    <integer>30</integer>

    <key>StandardOutPath</key>
    <string>/tmp/desktop-arranger.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/desktop-arranger-error.log</string>
</dict>
</plist>
EOF
echo "Plist written"
```

### Create arrange_desktop.sh

This is the script the Launch Agent runs. It wraps the binary with a lock file
(prevents overlapping runs) and redirects output to the log file.

```bash
cat > ~/Scripts/arrange_desktop.sh << 'EOF'
#!/bin/bash
# arrange_desktop.sh
# Rearranges macOS Desktop icons into a left-side column grid (Windows-style).
# Triggered automatically by launchd when ~/Desktop changes.

LOCKFILE="/tmp/arrange_desktop.lock"
if ! mkdir "$LOCKFILE" 2>/dev/null; then
    exit 0
fi
trap 'rmdir "$LOCKFILE" 2>/dev/null' EXIT

sleep 1  # Give Finder time to register new files

/Users/ngchoongwei/Scripts/arrange_desktop_drag2 \
    >> /tmp/desktop-arranger.log 2>&1
EOF
chmod +x ~/Scripts/arrange_desktop.sh
echo "arrange_desktop.sh written"
```

### Create the control script

Write this to `~/Documents/cc_intro/desktop_arranger_ctl.sh`:

```bash
cat > ~/Documents/cc_intro/desktop_arranger_ctl.sh << 'EOF'
#!/bin/bash
# desktop_arranger_ctl.sh  —  install / uninstall / status / run-now

LABEL="com.user.desktop-arranger"
PLIST="$HOME/Library/LaunchAgents/${LABEL}.plist"
SCRIPT="$HOME/Scripts/arrange_desktop.sh"

case "${1:-help}" in

    install)
        [[ -x "$SCRIPT" ]] || chmod +x "$SCRIPT"
        if launchctl bootstrap "gui/$(id -u)" "$PLIST"; then
            echo "Installed. Desktop icons will auto-arrange from the left."
            echo "Re-run with 'uninstall' to remove."
        else
            echo "Install failed — check that $PLIST and $SCRIPT exist."
        fi
        ;;

    uninstall)
        # 2>/dev/null suppresses the error when the agent was never loaded
        if launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null; then
            echo "Uninstalled."
        else
            echo "Was not loaded."
        fi
        ;;

    status)
        if launchctl list "$LABEL" >/dev/null 2>&1; then
            echo "(running)"
        else
            echo "(not loaded)"
        fi
        ;;

    run-now)
        "$SCRIPT"
        echo "Done — icons repositioned."
        ;;

    *)
        echo "Usage: $0 [install | uninstall | status | run-now]"
        ;;
esac
EOF
chmod +x ~/Documents/cc_intro/desktop_arranger_ctl.sh
echo "Control script written"
```

### Usage

```bash
# Check status
bash ~/Documents/cc_intro/desktop_arranger_ctl.sh status

# Enable auto-arrange on Desktop changes
bash ~/Documents/cc_intro/desktop_arranger_ctl.sh install

# Disable auto-arrange (back to on-demand only)
bash ~/Documents/cc_intro/desktop_arranger_ctl.sh uninstall

# Trigger arrangement immediately without going through launchd
bash ~/Documents/cc_intro/desktop_arranger_ctl.sh run-now
```

The control script uses `launchctl bootstrap/bootout` (the modern macOS API,
not the deprecated `load/unload`).

---

## Notes

- The shortcut **Ctrl+Option+Cmd+A** (4 modifiers) is chosen to avoid conflicts.
  To change it, go to **System Settings → Keyboard → Keyboard Shortcuts → Services → General**,
  find "Arrange Desktop Icons", **double-click the current shortcut**, and press the new key combination.
  The `defaults write pbs` command alone does not reliably update the shortcut — the UI double-click is required.

- Grid layout defaults: left margin 55px, top margin 50px, 80px column spacing,
  90px row spacing. Edit the constants at the top of `arrange_desktop_drag2.swift`
  and recompile (Step 3) to adjust.

- Avoid moving the mouse while the shortcut is running — the script physically
  simulates mouse drags and mouse movement will interfere.
