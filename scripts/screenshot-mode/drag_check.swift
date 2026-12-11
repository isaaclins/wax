// Drags songs out of a playlist onto sidebar playlists with the real pointer, several in a row,
// and checks what each drop added (#1134).
//
// A drag that lands in another view only runs with the pointer itself: macOS tracks the drag
// session from the real mouse, so this can't run in the unit tests. It moves the pointer, clicks
// and drags in the app's main window, so leave the mouse alone while it runs.
//
// usage: drag_check <pid> <mock-base-url>
// Needs screenshot mode's fresh sample library (`stop`, then `start`). Sizes the main window so
// Night Drive's eight songs fit, opens Night Drive, then, without clicking anywhere in between:
//   - drags four songs, one at a time, onto three playlists,
//   - selects three songs and drags them onto Gym together,
//   - presses one row once,
//   - drops Home's cards in the Library's gaps, on a row and as a reorder (#1147).
// After each drop it reads the playlists back from the stand-in: the dropped songs, and only those,
// must have been added, and no other playlist (Night Drive's order included) may have changed. The
// press must select only the row pressed and change no playlist. Exits 1 at the first drop or press that went wrong.
import AppKit
import ApplicationServices
import Foundation

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write("drag_check: \(message)\n".data(using: .utf8)!)
    exit(code)
}

let arguments = CommandLine.arguments
guard arguments.count == 3, let pid = pid_t(arguments[1]), let base = URL(string: arguments[2]) else {
    fail("usage: drag_check <pid> <mock-base-url>", code: 2)
}

// MARK: The stand-in's playlists

func get(_ path: String) -> [String: Any] {
    var request = URLRequest(url: base.appendingPathComponent(path))
    request.setValue("Bearer screenshot-mode", forHTTPHeaderField: "Authorization")
    let done = DispatchSemaphore(value: 0)
    var body: Data?
    URLSession.shared.dataTask(with: request) { data, _, _ in
        body = data
        done.signal()
    }.resume()
    done.wait()
    guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
        fail("no answer from the stand-in for \(path)")
    }
    return json
}

let playlistIDs: [String: String] = {
    let items = get("v1/me/playlists").items
    return Dictionary(uniqueKeysWithValues: items.compactMap { item in
        guard let name = item["name"] as? String, let id = item["id"] as? String else { return nil }
        return (name, id)
    })
}()

func songs(in playlist: String) -> [String] {
    guard let id = playlistIDs[playlist] else { fail("the stand-in has no playlist \(playlist)") }
    return get("v1/playlists/\(id)/items").items.compactMap { ($0["track"] as? [String: Any])?["name"] as? String }
}

extension Dictionary where Key == String, Value == Any {
    var items: [[String: Any]] { self["items"] as? [[String: Any]] ?? [] }
}

// MARK: The app's window, through Accessibility

func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

func role(_ element: AXUIElement) -> String { value(element, kAXRoleAttribute) as? String ?? "" }

func frame(_ element: AXUIElement) -> CGRect {
    var origin = CGPoint.zero, size = CGSize.zero
    if let position = value(element, kAXPositionAttribute) { AXValueGetValue(position as! AXValue, .cgPoint, &origin) }
    if let extent = value(element, kAXSizeAttribute) { AXValueGetValue(extent as! AXValue, .cgSize, &size) }
    return CGRect(origin: origin, size: size)
}

func texts(in element: AXUIElement) -> [String] {
    let own = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].compactMap { value(element, $0) as? String }
    return own + children(element).flatMap(texts(in:))
}

func outlines(in element: AXUIElement) -> [AXUIElement] {
    role(element) == kAXOutlineRole ? [element] : children(element).flatMap(outlines(in:))
}

func rows(of outline: AXUIElement) -> [AXUIElement] { children(outline).filter { role($0) == kAXRowRole } }

let app = AXUIElementCreateApplication(pid)
guard AXIsProcessTrusted() else { fail("Accessibility isn't allowed for this terminal") }

func mainWindow() -> AXUIElement {
    guard let window = value(app, kAXMainWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() else {
        fail("no main window (is the app running and its main window open?)")
    }
    return window as! AXUIElement
}

/// The sidebar's list and the page's song list.
func lists() -> (sidebar: AXUIElement, songs: AXUIElement?) {
    let all = outlines(in: mainWindow())
    guard let sidebar = all.first(where: { value($0, kAXDescriptionAttribute) as? String == "Sidebar" }) else {
        fail("no sidebar in the main window")
    }
    return (sidebar, all.first { !CFEqual($0, sidebar) })
}

/// The middle of the sidebar row of `playlist` ("Gym, 6 tracks").
func sidebarRow(_ playlist: String) -> CGPoint {
    guard let row = rows(of: lists().sidebar).first(where: { texts(in: $0).contains { $0.hasPrefix(playlist + ",") } })
    else { fail("no sidebar row for \(playlist)") }
    let box = frame(row)
    return CGPoint(x: box.minX + min(80, box.width / 2), y: box.midY)
}

/// The song list's rows, in Night Drive's order.
func songRows(count: Int) -> [AXUIElement] {
    guard let list = lists().songs else { fail("no song list on the page") }
    let all = rows(of: list)
    guard all.count >= count else { fail("the song list shows \(all.count) rows, not Night Drive's \(count)") }
    let visible = frame(list)
    let songs = Array(all.prefix(count))
    guard songs.allSatisfy({ frame($0).maxY <= visible.maxY }) else {
        fail("not all of Night Drive's songs are on screen: make the window taller")
    }
    return songs
}

/// Where a press on a song row lands: the empty middle of the row, clear of the title, artist
/// and album links.
func songPoint(_ name: String, order: [String]) -> CGPoint {
    guard let index = order.firstIndex(of: name) else { fail("Night Drive has no \(name)") }
    let box = frame(songRows(count: order.count)[index])
    return CGPoint(x: box.minX + box.width * 0.55, y: box.midY)
}

// MARK: The pointer

let source = CGEventSource(stateID: .hidSystemState)
var pointer = CGPoint.zero

func post(_ type: CGEventType, _ point: CGPoint, flags: CGEventFlags = [], clicks: Int64 = 1) {
    guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    else { fail("couldn't make a mouse event") }
    event.setIntegerValueField(.mouseEventDeltaX, value: Int64((point.x - pointer.x).rounded()))
    event.setIntegerValueField(.mouseEventDeltaY, value: Int64((point.y - pointer.y).rounded()))
    if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: clicks) }
    event.flags = flags
    event.post(tap: .cghidEventTap)
    pointer = point
}

func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

func click(_ point: CGPoint, flags: CGEventFlags = []) {
    post(.mouseMoved, point)
    pause(0.15)
    post(.leftMouseDown, point, flags: flags)
    pause(0.08)
    post(.leftMouseUp, point, flags: flags)
    pause(0.4)
}

/// A drag as a hand makes it: press, a small move past the drag threshold, a short hold while the
/// drag starts, a glide to the target, a moment over it so it lights up, release.
func drag(from start: CGPoint, to end: CGPoint) {
    post(.mouseMoved, start)
    pause(0.25)
    post(.leftMouseDown, start)
    pause(0.3)
    let side = CGPoint(x: start.x - 14, y: start.y)
    for step in 1...14 {
        post(.leftMouseDragged, CGPoint(x: start.x - CGFloat(step), y: start.y))
        pause(0.02)
    }
    for _ in 1...25 {
        post(.leftMouseDragged, side)
        pause(0.025)
    }
    for step in 1...80 {
        let t = CGFloat(step) / 80
        post(.leftMouseDragged, CGPoint(x: side.x + (end.x - side.x) * t, y: side.y + (end.y - side.y) * t))
        pause(0.015)
    }
    for wiggle in 0..<16 {
        post(.leftMouseDragged, CGPoint(x: end.x + CGFloat(wiggle % 2), y: end.y))
        pause(0.025)
    }
    post(.leftMouseUp, end)
    pause(0.4)
    post(.mouseMoved, CGPoint(x: end.x + 3, y: end.y))
}

// MARK: The run

func waitFor(_ what: @autoclosure () -> String, timeout: Double = 6, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { fail(what()) }
        pause(0.2)
    }
}

let order = songs(in: "Night Drive")
guard order.count == 8 else { fail("Night Drive has \(order.count) songs: run stop, then start, for the sample library") }
/// Every playlist as it must be now: what it held at the start, plus what each drop added.
var expected = Dictionary(uniqueKeysWithValues: playlistIDs.keys.map { ($0, songs(in: $0)) })

/// Fails when any playlist differs from `expected`: a drop or press that added or moved a song it
/// shouldn't have.
func checkEveryPlaylist(after what: String) {
    for (playlist, wanted) in expected.sorted(by: { $0.key < $1.key }) {
        let now = songs(in: playlist)
        guard now == wanted else { fail("after \(what), \(playlist) is \(now), not \(wanted)") }
    }
}

NSRunningApplication(processIdentifier: pid)?.activate()
pause(1)
// Room for all of Night Drive's songs. A full-screen window keeps its size, and that is room enough.
// The first size a window gets after launch can come back clamped, so it is set until it holds.
// At the right edge of the screen, clear of alerts macOS centers or leaves at the left.
var size = CGSize(width: 1320, height: 860)
var origin = CGPoint(x: max(0, (NSScreen.main?.frame.width ?? 1440) - size.width - 20), y: 60)
for _ in 1...5 where frame(mainWindow()) != CGRect(origin: origin, size: size) {
    AXUIElementSetAttributeValue(mainWindow(), kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
    AXUIElementSetAttributeValue(mainWindow(), kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    pause(0.5)
}
click(sidebarRow("Night Drive"))
waitFor("Night Drive's songs never showed") { (lists().songs.map(rows(of:))?.count ?? 0) >= order.count }
pause(0.5)

/// Drags `dragged` (pressing on `from`, with the songs already selected) onto `playlist` and checks
/// the drop added exactly those songs, in Night Drive's order.
func dropAndCheck(_ dragged: [String], from: String, onto playlist: String) {
    let before = songs(in: playlist)
    if let already = dragged.first(where: before.contains) {
        fail("\(playlist) already has \(already): run stop, then start, for a fresh sample library")
    }
    let added = before + order.filter(dragged.contains)
    drag(from: songPoint(from, order: order), to: sidebarRow(playlist))
    waitFor("dragging \(dragged) onto \(playlist) left it with \(songs(in: playlist)), not \(added)") {
        songs(in: playlist) == added
    }
    expected[playlist] = added
    checkEveryPlaylist(after: "the drop onto \(playlist)")
    print("  \(dragged.joined(separator: " + ")) -> \(playlist): added")
}

print("drags, one after another:")
dropAndCheck(["Instant Crush"], from: "Instant Crush", onto: "Deep Focus")
dropAndCheck(["Let It Happen"], from: "Let It Happen", onto: "Late Night Coding")
dropAndCheck(["Lisztomania"], from: "Lisztomania", onto: "Sunday Reset")
dropAndCheck(["Heat Waves"], from: "Heat Waves", onto: "Deep Focus")

let selected = ["Nightcall", "Instant Crush", "Let It Happen"]
click(songPoint(selected[0], order: order))
for name in selected.dropFirst() { click(songPoint(name, order: order), flags: .maskCommand) }
dropAndCheck(selected, from: selected[1], onto: "Gym")

// A press right after a drop is a new click: it selects the row pressed and nothing else.
click(songPoint("D.A.N.C.E", order: order))
pause(0.5)
guard let list = lists().songs else { fail("no song list on the page") }
let picked = (value(list, kAXSelectedRowsAttribute) as? [AXUIElement]) ?? []
let rowIndex = rows(of: list).firstIndex { row in picked.count == 1 && CFEqual(row, picked[0]) }
guard picked.count == 1, rowIndex == order.firstIndex(of: "D.A.N.C.E") else {
    fail("a press on D.A.N.C.E after the drops selected \(picked.count) rows, not that row alone")
}
// A press that finished a drag left over would add or move a song a moment later.
pause(1.5)
checkEveryPlaylist(after: "the press on D.A.N.C.E")
print("  press on D.A.N.C.E: selects that row alone, adds and moves nothing")

// MARK: Pins dropped in the Library section (#1147)

/// The Library section's rows, top to bottom: between the Library and Playlists headings, under
/// Search (which stays first and takes no pins).
func libraryRows() -> [AXUIElement] {
    let all = rows(of: lists().sidebar)
    guard let library = all.firstIndex(where: { texts(in: $0).contains("Library") }),
        let playlists = all.firstIndex(where: { texts(in: $0).contains("Playlists") }), library < playlists
    else { fail("no Library section in the sidebar") }
    return all[(library + 1)..<playlists].filter { !texts(in: $0).contains("Search") }
}

/// What the Library rows show: "Home", or a pin's name ("Pinned playlist: Gym, Isaac" is "Gym").
func libraryNames() -> [String] {
    libraryRows().map { row in
        let text = texts(in: row).first { !$0.isEmpty } ?? ""
        guard let colon = text.range(of: ": ") else { return text }
        return String(text[colon.upperBound...].prefix { $0 != "," })
    }
}

/// The Library row showing `name`.
func libraryRow(_ name: String) -> CGRect {
    guard let index = libraryNames().firstIndex(of: name) else { fail("the Library shows no \(name)") }
    return frame(libraryRows()[index])
}

/// The middle of Home's card for `playlist`; nil while Home doesn't show it.
func findHomeCard(_ playlist: String) -> CGPoint? {
    func find(_ element: AXUIElement) -> AXUIElement? {
        if role(element) == kAXButtonRole, value(element, kAXDescriptionAttribute) as? String == playlist
            || value(element, kAXTitleAttribute) as? String == playlist
        {
            return element
        }
        return children(element).lazy.compactMap(find).first
    }
    guard let card = find(mainWindow()) else { return nil }
    let box = frame(card)
    return CGPoint(x: box.midX, y: box.midY)
}

func homeCard(_ playlist: String) -> CGPoint {
    guard let point = findHomeCard(playlist) else { fail("Home shows no card for \(playlist)") }
    return point
}

/// Drags from `start` to `end` and checks the Library then reads `wanted`.
func dropInLibrary(_ what: String, from start: CGPoint, at end: CGPoint, expecting wanted: [String]) {
    drag(from: start, to: end)
    waitFor("after \(what), the Library shows \(libraryNames()), not \(wanted)") { libraryNames() == wanted }
    print("  \(what): \(wanted.joined(separator: ", "))")
}

/// The gap under the Library row showing `name`: the line between it and the next row, or the
/// middle of the space above the Playlists heading when it's the last.
func gap(under name: String) -> CGPoint {
    let box = libraryRow(name)
    let below = rows(of: lists().sidebar).map(frame).filter { $0.minY >= box.maxY }.map(\.minY).min() ?? box.maxY
    return CGPoint(x: box.minX + min(80, box.width / 2), y: (box.maxY + below) / 2)
}

print("pins dropped in the Library:")
click(CGPoint(x: libraryRow("Home").midX, y: libraryRow("Home").midY))
waitFor("Home's cards never showed") { findHomeCard("Gym") != nil }
guard libraryNames() == ["Home"] else { fail("the Library shows \(libraryNames()): run stop, then start") }
dropInLibrary(
    "Late Night Coding in the gap under Home", from: homeCard("Late Night Coding"), at: gap(under: "Home"),
    expecting: ["Home", "Late Night Coding"])
dropInLibrary(
    "Gym in the gap between Home and Late Night Coding", from: homeCard("Gym"), at: gap(under: "Home"),
    expecting: ["Home", "Gym", "Late Night Coding"])
dropInLibrary(
    "Sunday Reset in the space under the last pin", from: homeCard("Sunday Reset"),
    at: gap(under: "Late Night Coding"), expecting: ["Home", "Gym", "Late Night Coding", "Sunday Reset"])
let home = libraryRow("Home")
dropInLibrary(
    "Deep Focus on the Home row", from: homeCard("Deep Focus"), at: CGPoint(x: home.minX + 80, y: home.midY),
    expecting: ["Home", "Gym", "Late Night Coding", "Sunday Reset", "Deep Focus"])
let deepFocus = libraryRow("Deep Focus")
dropInLibrary(
    "the Deep Focus pin moved up under Home", from: CGPoint(x: deepFocus.minX + 80, y: deepFocus.midY),
    at: gap(under: "Home"), expecting: ["Home", "Deep Focus", "Gym", "Late Night Coding", "Sunday Reset"])
// Something pinned already stays where it is.
drag(from: homeCard("Sunday Reset"), to: gap(under: "Home"))
pause(1)
guard libraryNames() == ["Home", "Deep Focus", "Gym", "Late Night Coding", "Sunday Reset"] else {
    fail("dropping Sunday Reset, pinned already, under Home left the Library at \(libraryNames())")
}
print("  Sunday Reset, pinned already, in the gap under Home: nothing moves")
checkEveryPlaylist(after: "the drops in the Library")
print("all drops landed")
