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
print("CLIPPOP SELFTEST PASS (12 cases)")
