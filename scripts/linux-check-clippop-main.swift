import Foundation

func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    guard condition() else { fputs("FAIL: \(name)\n", stderr); exit(1) }
    print("PASS: \(name)")
}
let now = Date(timeIntervalSince1970: 1000)
let input = (0..<8).map { n in
    RecentClipboardModel.Entry(id: UUID(), date: now.addingTimeInterval(Double(n)), preview: "row\(n)", isRestorable: n != 6)
}
let rows = RecentClipboardModel.rows(input)
check(rows.count == 5, "five-row cap")
check(!rows.contains { $0.text == "row6" }, "restorable filter")
check(rows.map(\.text) == ["row7", "row5", "row4", "row3", "row2"], "newest first and preview text")

let c = HotkeyCommand.recentClipboard
let cKey = c.defaultKey
var map = HotkeyMap.defaults()
map.unbound.insert(c.rawValue); map.bindings.removeValue(forKey: c.rawValue)
let roundTrip = try JSONDecoder().decode(HotkeyMap.self, from: JSONEncoder().encode(map))
check(roundTrip.key(for: c) == nil && roundTrip.unbound.contains(c.rawValue), "unbound round trip")

var collision = HotkeyMap.defaults()
collision.assign(.regular(keyCode: 8, label: "C"), to: .command(.undo))
collision.bindings.removeValue(forKey: c.rawValue); collision.unbound.remove(c.rawValue)
collision.upgradeRecentClipboard()
check(collision.key(for: c) == nil && collision.key(for: .undo)?.code == 8, "C collision with built-in preserves owner")

var plainWake = HotkeyMap.defaults(); plainWake.wakeup = .regular(keyCode: 8, label: "C")
plainWake.bindings.removeValue(forKey: c.rawValue); plainWake.unbound.remove(c.rawValue); plainWake.upgradeRecentClipboard()
check(plainWake.key(for: c) == nil, "wakeup on C leaves command unbound")
var shiftWake = HotkeyMap.defaults(); shiftWake.wakeup = .regular(keyCode: 8, label: "⇧C", shift: true)
shiftWake.bindings.removeValue(forKey: c.rawValue); shiftWake.unbound.remove(c.rawValue); shiftWake.upgradeRecentClipboard()
check(shiftWake.key(for: c) == nil, "wakeup on Shift+C leaves command unbound")

var customPlain = HotkeyMap.defaults(); customPlain.bindings.removeValue(forKey: c.rawValue); customPlain.unbound.remove(c.rawValue)
customPlain.upgradeRecentClipboard(customKeys: [cKey])
check(customPlain.key(for: c) == nil, "custom mode on plain C leaves command unbound")
var customShift = HotkeyMap.defaults(); customShift.bindings.removeValue(forKey: c.rawValue); customShift.unbound.remove(c.rawValue)
customShift.upgradeRecentClipboard(customKeys: [.regular(keyCode: 8, label: "⇧C", shift: true)])
check(customShift.key(for: c) == cKey, "custom Shift+C does not block plain C")

var restore = HotkeyMap.defaults(); restore.bindings.removeValue(forKey: c.rawValue); restore.unbound.remove(c.rawValue)
restore.upgradeRecentClipboard(customKeys: [cKey])
check(restore.key(for: c) == nil && restore.key(for: .undo) == HotkeyCommand.undo.defaultKey, "restore with C occupied preserves owner and leaves unbound")

var legacy = HotkeyMap.defaults(); legacy.bindings.removeValue(forKey: c.rawValue); legacy.unbound.remove(c.rawValue)
let legacyJSON = try JSONEncoder().encode(legacy)
var oldObject = try JSONSerialization.jsonObject(with: legacyJSON) as! [String: Any]
oldObject.removeValue(forKey: "unbound")
let oldData = try JSONSerialization.data(withJSONObject: oldObject)
let oldMap = try JSONDecoder().decode(HotkeyMap.self, from: oldData)
check(oldMap.unbound.isEmpty && oldMap.bindings[c.rawValue] == nil, "legacy file without entry decodes as missing")
var upgraded = oldMap; upgraded.upgradeRecentClipboard()
check(upgraded.key(for: c) == cKey, "legacy missing entry upgrades to C")


// Judge regressions: exercise existing entry points before the repair.
var restoredOwner = HotkeyMap.defaults()
restoredOwner.assign(cKey, to: .command(.undo))
restoredOwner.restoreDefault(.command(.recentClipboard))
check(restoredOwner.key(for: c) == nil, "M8 restore clipboard respects existing C owner")
var wakeConflict = HotkeyMap.defaults()
wakeConflict.wakeup = cKey
check(wakeConflict.conflict(of: .regular(keyCode: 8, label: "⇧C", shift: true), assigningTo: .command(c)) == .wakeup, "M7 wakeup owns shifted physical key")
var allRestore = HotkeyMap.defaults()
allRestore.assign(cKey, to: .command(.undo))
allRestore.restoreAll()
check(allRestore.key(for: .undo) == cKey && allRestore.key(for: c) == nil, "M1 Restore All preserves built-in C owner")
allRestore.wakeup = .regular(keyCode: 8, label: "⇧C", shift: true)
allRestore.restoreAll()
check(allRestore.wakeup.code == 8 && allRestore.key(for: c) == nil, "M1 Restore All preserves wakeup C owner")
var rebound = HotkeyMap.defaults()
rebound.assign(.regular(keyCode: 3, label: "F"), to: .command(.undo))
rebound.assign(HotkeyCommand.undo.defaultKey, to: .command(c))
check(!rebound.restoreDefault(.command(.undo)) && rebound.key(for: c) == HotkeyCommand.undo.defaultKey && rebound.key(for: .undo)?.code == 3, "M8 Restore One preserves rebound clipboard owner")
check(map.recentClipboardInstruction() == "Not set. Pick a key in Settings, Hotkeys.", "M3 unbound instruction is plain text")
let suite = UserDefaults(suiteName: "clippop-repair-tests")!
suite.removePersistentDomain(forName: "clippop-repair-tests")
let customOnly = HotkeyMap.load(suite, customKeys: [cKey])
check(customOnly.key(for: c) == nil, "M6 custom-only fresh load respects C owner")
var savedLegacy = HotkeyMap.defaults(); savedLegacy.bindings.removeValue(forKey: c.rawValue); savedLegacy.save(suite)
check(HotkeyMap.load(suite, customKeys: [cKey]).key(for: c) == nil, "M6 saved legacy load respects C owner")
var blankPromptOwner = HotkeyMap.defaults()
blankPromptOwner.restoreAll(customKeys: [cKey])
check(blankPromptOwner.key(for: c) == nil, "M9 bound custom owner blocks restore irrespective of dispatchability")
check(!HotkeyMap.shouldDispatchChord(c, autorepeat: true) && HotkeyMap.shouldDispatchChord(c, autorepeat: false), "R2 M1 clipboard repeats swallowed, new physical press dispatches")
check(HotkeyCommand.allCases.filter { $0 != c }.allSatisfy {
    HotkeyMap.shouldDispatchChord($0, autorepeat: true) && HotkeyMap.shouldDispatchChord($0, autorepeat: false)
}, "R2 M1 every existing built-in keeps repeat dispatch")


struct OwnershipFixture { let key: KeySpec; let prompt: String }
let unfinishedModes = [OwnershipFixture(key: cKey, prompt: ""),
                       OwnershipFixture(key: .regular(keyCode: -1, label: "set a key"), prompt: "")]
let unfinishedKeys = HotkeyMap.ownedCustomKeys(unfinishedModes, chord: { $0.key })
check(unfinishedKeys == [cKey], "M9 blank-prompt C owns chord; unbound sentinel does not")
var unfinishedRestore = HotkeyMap.defaults()
unfinishedRestore.restoreAll(customKeys: unfinishedKeys)
check(unfinishedRestore.key(for: c) == nil, "M9 visible unfinished mode survives Restore All")

print("CLIPPOP SELFTEST PASS (25 checks)")
