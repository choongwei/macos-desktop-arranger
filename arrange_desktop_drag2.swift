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
