import Foundation
import Dispatch
func check(_ condition: @autoclosure () -> Bool, _ name: String) { if !condition() { fputs("FAIL \(name)\n", stderr); exit(1) } }
@main struct Main { static func main() {
TrayStateMachineChecks.run()
// Slice 11: Custom includes reserved bands; corners retain their historical numbers.
let dockFull=ScreenshotTrayModel.Rect(x:-1000,y:-200,width:1000,height:800)
let dockSize=ScreenshotTrayModel.Size(width:72,height:36)
let bandDisplays: [ScreenshotTrayModel.Display] = [
    .init(identity:UUID(),visible:.init(x:-1000,y:-100,width:1000,height:680),frame:dockFull,isMain:true),
    .init(identity:UUID(),visible:.init(x:-900,y:-200,width:900,height:780),frame:dockFull,isMain:false),
    .init(identity:UUID(),visible:dockFull,frame:dockFull,isMain:false)
]
for (index,display) in bandDisplays.enumerated() {
    let area=ScreenshotTrayModel.customArea(size:dockSize,visible:display.visible,frame:display.frame)
    check(area.x == -992 && area.y == -192 && area.width == 984 && area.height == (index == 2 ? 776 : 756), "D area bottom/side/no band")
    let dropped=ScreenshotTrayModel.Rect(x:-980,y:-190,width:72,height:36)
    let point=ScreenshotTrayModel.inverseDrop(rest:dropped,visible:display.visible,frame:display.frame,display:display.identity)!
    let restored=ScreenshotTrayModel.customFrame(size:dockSize,visible:display.visible,frame:display.frame,point:point)
    check(abs(restored.x-dropped.x)<1e-9 && abs(restored.y-dropped.y)<1e-9,"D band u/v roundtrip")
    let hover=ScreenshotTrayModel.customHover(rest:restored,size:.init(width:300,height:150),intrinsicSize:dockSize,display:display)
    check(hover.x == area.x && hover.y == area.y && hover.width == 300,"D hover center then clamp in band")
    let centered=ScreenshotTrayModel.Rect(x:-600,y:100,width:72,height:36)
    let centerHover=ScreenshotTrayModel.customHover(rest:centered,size:.init(width:200,height:100),intrinsicSize:dockSize,display:display)
    check(centerHover.x + centerHover.width/2 == centered.x + 36 && centerHover.y + centerHover.height/2 == centered.y + 18,"D hover keeps center away from edges")
}
for (corner,x,y) in [(ScreenshotTrayModel.Corner.lowerLeft,-984.0,-84.0),(.lowerRight,-88.0,-84.0),(.upperLeft,-984.0,528.0),(.upperRight,-88.0,528.0)] {
    let result=ScreenshotTrayModel.placement(size:dockSize,visible:bandDisplays[0].visible,corner:corner)
    check(result.x == x && result.y == y && result.width == 72 && result.height == 36,"D corners unchanged")
}
for moving in [false,true] {
    for position in ScreenshotTrayModel.Position.allCases {
        check(ScreenshotTrayModel.presentationLevel(moving:moving,position:position) == (moving || position == .custom ? .dockPlusOne : .floating),"D level Move/Custom/corners independent of bands")
    }
}
check(ScreenshotTrayModel.presentationLevel(moving:false,position:.lowerRight) == .floating,"D cancel back to corner")
let tinyFull=ScreenshotTrayModel.Rect(x:0,y:0,width:80,height:60)
let moveStartDisplay=ScreenshotTrayModel.Display(identity:UUID(),visible:.init(x:0,y:0,width:80,height:100),isMain:true)
let cornerStart=ScreenshotTrayModel.placement(size:dockSize,visible:moveStartDisplay.visible,corner:.upperRight)
let moveStart=ScreenshotTrayModel.movePreview(proposal:cornerStart,pointer:.init(x:40,y:80,width:0,height:0),size:dockSize,displays:[moveStartDisplay])!.frame
check(cornerStart.y + cornerStart.height == 96,"M1 corner starts at top 96")
check(moveStart.x == 4 && moveStart.y == 56 && moveStart.width == 72 && moveStart.height == 36,"M1 initial Move fits Custom with top 92")
let moveStartPoint=ScreenshotTrayModel.inverseDrop(rest:moveStart,visible:moveStartDisplay.visible,frame:moveStartDisplay.frame,display:moveStartDisplay.identity,intrinsicSize:dockSize)!
let moveStartRestored=ScreenshotTrayModel.customFrame(size:dockSize,visible:moveStartDisplay.visible,frame:moveStartDisplay.frame,point:moveStartPoint)
check(moveStartRestored.x == moveStart.x && moveStartRestored.y == moveStart.y && moveStartRestored.width == moveStart.width && moveStartRestored.height == moveStart.height,"M1 initial preview agrees with drop")
let tinyArea=ScreenshotTrayModel.customArea(size:dockSize,visible:tinyFull,frame:tinyFull)
check(tinyArea.x == 4 && tinyArea.y == 4 && tinyArea.width == 72 && tinyArea.height == 48,"D tiny margins reduced before fitting")
let miniature=ScreenshotTrayModel.Rect(x:0,y:0,width:10,height:5)
let miniatureTile=ScreenshotTrayModel.customFrame(size:dockSize,visible:miniature,frame:miniature,point:.init(u:1,v:1))
check(miniatureTile.width == 10 && miniatureTile.height == 5 && miniatureTile.x == 0 && miniatureTile.y == 0,"D tiny full frame scales after margins reach zero")
let across: [ScreenshotTrayModel.Display] = [
    .init(identity:UUID(),visible:.init(x:0,y:80,width:500,height:400),frame:.init(x:0,y:0,width:500,height:500),isMain:true),
    .init(identity:UUID(),visible:.init(x:500,y:0,width:36,height:80),frame:.init(x:500,y:0,width:36,height:100),isMain:false)
]
let proposed=ScreenshotTrayModel.Rect(x:490,y:8,width:72,height:36)
let preview=ScreenshotTrayModel.movePreview(proposal:proposed,pointer:.init(x:10,y:10,width:0,height:0),size:dockSize,displays:across)!
check(preview.displayIndex == 1 && preview.frame.width == 36 && preview.frame.height == 18,"D raw proposal chooses small destination before fitting")
let destination=across[preview.displayIndex]
let previewPoint=ScreenshotTrayModel.inverseDrop(rest:preview.frame,visible:destination.visible,frame:destination.frame,display:destination.identity,intrinsicSize:dockSize)!
let afterDrop=ScreenshotTrayModel.customFrame(size:dockSize,visible:destination.visible,frame:destination.frame,point:previewPoint)
check(abs(afterDrop.x-preview.frame.x)<1e-9 && abs(afterDrop.y-preview.frame.y)<1e-9 && afterDrop.width == preview.frame.width,"D released preview matches restored tile")
check(ScreenshotTrayModel.Position.allCases.map(\.rawValue) == ["lowerRight","lowerLeft","upperRight","upperLeft","custom"],"D five positions; dock never offered")
// Repair B: ownership includes reserved bands; normalization still uses safe areas.
let ownershipDisplays: [ScreenshotTrayModel.Display] = [
    .init(identity:UUID(),visible:.init(x:0,y:100,width:1000,height:700),frame:.init(x:0,y:0,width:1000,height:800),isMain:true),
    .init(identity:UUID(),visible:.init(x:1000,y:0,width:800,height:700),frame:.init(x:1000,y:0,width:800,height:800),isMain:false)
]
check(ScreenshotTrayModel.dropDisplay(rest:.init(x:100,y:10,width:72,height:72),pointer:.init(x:1500,y:50,width:0,height:0),displays:ownershipDisplays) == 0,"M4 center in reserved Dock band owns drop")
check(ScreenshotTrayModel.dropDisplay(rest:.init(x:970,y:10,width:72,height:72),pointer:.init(x:100,y:50,width:0,height:0),displays:ownershipDisplays) == 1,"M4 cross-display center precedes intersection and pointer")
check(ScreenshotTrayModel.dropDisplay(rest:.init(x:3000,y:3000,width:72,height:72),pointer:.init(x:100,y:20,width:0,height:0),displays:ownershipDisplays) == 0,"M4 pointer fallback uses full display")
let insetFrame=ScreenshotTrayModel.placement(size:.init(width:72,height:36),visible:.init(x:0,y:0,width:1000,height:800),corner:.lowerLeft,inset:30)
check(insetFrame.x == 30 && insetFrame.y == 30,"S1 explicit corner inset honored")
let reducedInset=ScreenshotTrayModel.placement(size:.init(width:72,height:36),visible:.init(x:0,y:0,width:80,height:40),corner:.lowerLeft,inset:30)
check(reducedInset.x == 2 && reducedInset.y == 2 && reducedInset.width == 72,"S1 margin reduced before scaling")
// Slice 10: persistent placement is pure and never saves temporary fallback screens.
let displayA = UUID(), displayB = UUID()
let safe = ScreenshotTrayModel.Rect(x: -1200, y: -500, width: 1000, height: 800)
let restSize = ScreenshotTrayModel.Size(width: 72, height: 36)
var locations = ScreenshotTrayModel.CustomLocations()
check(locations.commit(display: displayA, point: .init(u: 0.25, v: 0.75)), "custom commit")
let prior = locations
check(!locations.commit(display: nil, point: .init(u: 0, v: 0)) && locations == prior, "unresolvable drop preserves tuple")
for bad in [Double.nan, Double.infinity, -0.1, 1.1] {
    check(!locations.commit(display: displayB, point: .init(u: bad, v: 0.5)) && locations == prior, "invalid drop preserves tuple")
}
// M55/M56: mimic the Settings transaction; rejection preserves the raw tuple.
let validPayload: [String: Any] = ["version": 1, "displays": [displayA.uuidString: ["u": 0.2, "v": 0.3]]]
for (name, original, accepted) in [
    ("absent", nil, true),
    ("empty dictionary", [String: Any]() as Any?, true),
    ("valid v1", validPayload as Any?, true),
    ("version 2", ["version": 2, "displays": [displayA.uuidString: ["u": 0.2, "v": 0.3]]] as Any?, false),
    ("wrong type", "unreadable" as Any?, false),
    ("malformed entries", ["version": 1, "displays": ["bad": ["u": 0, "v": 0]]] as Any?, false)
] {
    var stored = original
    var selection = "lowerLeft", last = displayA.uuidString
    var candidate = ScreenshotTrayModel.CustomLocations(payload: stored, lastDisplay: last)
    let ok = candidate.commit(display: displayB, point: .init(u: 1, v: 0))
    if ok { stored = candidate.payload; last = candidate.lastDisplay!.uuidString; selection = "custom" }
    check(ok == accepted, "M55/M56 acceptance " + name)
    if accepted {
        var expected = name == "valid v1" ? ScreenshotTrayModel.CustomLocations(payload: validPayload, lastDisplay: displayA.uuidString) : ScreenshotTrayModel.CustomLocations()
        check(expected.commit(display: displayB, point: .init(u: 1, v: 0)), "M55 expected commit")
        check((try! JSONSerialization.data(withJSONObject: stored!, options: [.sortedKeys])) == (try! JSONSerialization.data(withJSONObject: expected.payload, options: [.sortedKeys])) && last == displayB.uuidString && selection == "custom", "M55 stored payload " + name)
    } else {
        check((try! JSONSerialization.data(withJSONObject: stored!, options: [.sortedKeys, .fragmentsAllowed])) == (try! JSONSerialization.data(withJSONObject: original!, options: [.sortedKeys, .fragmentsAllowed])) && last == displayA.uuidString && selection == "lowerLeft", "M55 preserved payload " + name)
    }
}
let frame = ScreenshotTrayModel.customFrame(size: restSize, visible: safe, point: .init(u: 0.25, v: 0.75))
let inverse = ScreenshotTrayModel.inverseDrop(rest: frame, visible: safe, display: displayA)!
check(abs(inverse.u - 0.25) < 0.000001 && abs(inverse.v - 0.75) < 0.000001, "negative desktop inverse roundtrip")
check(ScreenshotTrayModel.inverseDrop(rest: frame, visible: safe, display: nil) == nil, "no guessed drop identity")
let tiny = ScreenshotTrayModel.Rect(x: 0, y: 0, width: 10, height: 5)
let tinyFrame = ScreenshotTrayModel.customFrame(size: restSize, visible: tiny, point: .init(u: 1, v: 1))
check(tinyFrame.width == 10 && tinyFrame.height == 5, "tiny display scales after margin reduction")
check(ScreenshotTrayModel.inverseDrop(rest: tinyFrame, visible: tiny, display: displayA) == .init(u: 0, v: 0), "zero travel both axes")
let oneAxis = ScreenshotTrayModel.Rect(x: 0, y: 0, width: 72, height: 800)
let oneFrame = ScreenshotTrayModel.customFrame(size: restSize, visible: oneAxis, point: .init(u: 1, v: 0.5))
check(ScreenshotTrayModel.inverseDrop(rest: oneFrame, visible: oneAxis, display: displayA) == .init(u: 0, v: 0.5), "zero travel independent axis")
let outside = ScreenshotTrayModel.Rect(x: -99999, y: 99999, width: 72, height: 36)
check(ScreenshotTrayModel.inverseDrop(rest: outside, visible: safe, display: displayA) == .init(u: 0, v: 1), "drop clamps")
let screens: [ScreenshotTrayModel.Display] = [.init(identity: displayB, visible: safe, isMain: false), .init(identity: nil, visible: safe, isMain: true)]
check(ScreenshotTrayModel.customPlacement(size: restSize, locations: locations, displays: screens)?.displayIndex == 1, "absent display prefers CG main even unresolved")
check(ScreenshotTrayModel.customPlacement(size: restSize, locations: locations, displays: Array(screens.prefix(1)))?.displayIndex == 0, "main absent chooses first")
check(ScreenshotTrayModel.customPlacement(size: restSize, locations: locations, displays: []) == nil, "no screens hides")
let returned = screens + [.init(identity: displayA, visible: safe, isMain: false)]
check(ScreenshotTrayModel.customPlacement(size: restSize, locations: locations, displays: returned)?.displayIndex == 2 && locations == prior, "reconnect restores without fallback writes")
check(locations.commit(display: displayB, point: .init(u: 1, v: 0)) && locations.displays.count == 2 && locations.lastDisplay == displayB, "per display records retained")
let decoded = ScreenshotTrayModel.CustomLocations(payload: locations.payload, lastDisplay: displayB.uuidString)
check(decoded == locations, "property list roundtrip")
check(ScreenshotTrayModel.CustomLocations(payload: ["version": 2, "displays": [:]], lastDisplay: displayA.uuidString).displays.isEmpty, "reject unknown schema")
let mixed: [String: Any] = ["version": 1, "displays": [displayA.uuidString: ["u": 0.2, "v": 0.3], displayB.uuidString: ["u": Double.nan, "v": 0], "bad": ["u": 0, "v": 0]]]
check(ScreenshotTrayModel.CustomLocations(payload: mixed, lastDisplay: displayA.uuidString).displays.count == 1, "skip invalid records preserve valid")
check(ScreenshotTrayModel.position("custom") == .custom && ScreenshotTrayModel.position("dock") == .lowerRight && ScreenshotTrayModel.position("unknown") == .lowerRight, "position decoding excludes Dock slice")
check(ScreenshotTrayModel.dropDisplay(rest: frame, pointer: frame, displays: screens) == 0, "drop center wins")
let off = ScreenshotTrayModel.Rect(x: 10000, y: 10000, width: 72, height: 36)
check(ScreenshotTrayModel.dropDisplay(rest: off, pointer: frame, displays: screens) == 0, "drop pointer fallback")
check(ScreenshotTrayModel.dropDisplay(rest: off, pointer: off, displays: screens) == nil, "drop without any screen rejected")
let edge = ScreenshotTrayModel.Rect(x: safe.x - 60, y: safe.y, width: 72, height: 36)
check(ScreenshotTrayModel.dropDisplay(rest: edge, pointer: off, displays: screens) != nil, "drop intersection fallback")
let hoverDefaults = UserDefaults(suiteName: "test.vdmove.linux")!
hoverDefaults.removePersistentDomain(forName: "test.vdmove.linux")
hoverDefaults.register(defaults: ["screenshotTrayHoverEnlarge": false])
check(!hoverDefaults.bool(forKey: "screenshotTrayHoverEnlarge"), "untouched hover off")
for explicit in [true, false] {
    hoverDefaults.set(explicit, forKey: "screenshotTrayHoverEnlarge")
    hoverDefaults.register(defaults: ["screenshotTrayHoverEnlarge": false])
    check(hoverDefaults.bool(forKey: "screenshotTrayHoverEnlarge") == explicit, "explicit hover survives registration")
}
hoverDefaults.removePersistentDomain(forName: "test.vdmove.linux")

// Exhaust the focus / Secure Input / Bullseye gates for equal, unequal and unknown PIDs.
let pidPairs: [(Int32?, Int32?)] = [(42, 42), (42, 43), (nil, 42), (42, nil), (nil, nil)]
for (start, now) in pidPairs {
    for focusFound in [false, true] {
        for secure in [false, true] {
            for bullseye in [false, true] {
                let expected = !focusFound && !secure && !bullseye && start != nil && start == now
                check(PasteFallbackModel.shouldBlindPaste(
                    focusFound: focusFound, startFrontPid: start, nowFrontPid: now,
                    secureInputActive: secure, bullseyeTarget: bullseye) == expected,
                    "blind paste gates start=\(String(describing: start)) now=\(String(describing: now)) focus=\(focusFound) secure=\(secure) bullseye=\(bullseye)")
            }
        }
    }
}
print("PASS paste fallback model: 40 combinations")
let testHome=URL(fileURLWithPath:"/tmp/vdtray-home",isDirectory:true)
check(ScreenshotFolder.resolve(home:testHome,defaults:nil)?.path == "/tmp/vdtray-home/Desktop", "desktop fallback")
let suite="vdtray-model-\(UUID().uuidString)", defaults=UserDefaults(suiteName:suite)!
defaults.set("~/Pictures/Captures",forKey:"location")
check(ScreenshotFolder.resolve(home:testHome,defaults:defaults)?.path == "/tmp/vdtray-home/Pictures/Captures", "tilde expansion")
check(ScreenshotFolder.resolve(home:testHome,defaults:defaults,custom:"")?.path == "/tmp/vdtray-home/Pictures/Captures", "empty override follows macOS")
check(ScreenshotFolder.customFolder("relative/folder",home:testHome) == nil, "relative custom path rejected")
check(ScreenshotFolder.resolve(home:testHome,defaults:defaults,custom:"relative/folder") == nil, "relative override stays invalid with macOS location")
check(ScreenshotFolder.resolve(home:testHome,defaults:nil,custom:"relative/folder") == nil, "relative override stays invalid without macOS location")
check(ScreenshotFolder.status(custom:"relative/folder",enabled:true,readable:true) == "Screenshots folder path must be absolute", "invalid path status overrides stale readable state")
check(ScreenshotFolder.resolve(home:testHome,defaults:defaults,custom:"~/Shots/")?.path == "/tmp/vdtray-home/Shots", "custom tilde and trailing slash")
check(ScreenshotFolder.resolve(home:testHome,defaults:defaults,custom:"~")?.path == testHome.path, "custom home")
check(ScreenshotFolder.resolve(home:testHome,defaults:defaults,custom:"/absolute/Shots/")?.path == "/absolute/Shots", "custom absolute and trailing slash")
let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("tray-folders-" + UUID().uuidString)
try! FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: fixture) }
let missing = fixture.appendingPathComponent("missing")
let folderFixtureFile = fixture.appendingPathComponent("file")
try! Data([1]).write(to: folderFixtureFile)
for target in [missing, folderFixtureFile] {
    let resolved = ScreenshotFolder.resolve(home:testHome,defaults:defaults,custom:target.path)!
    check(resolved.path == target.path, "unavailable override never redirects to Desktop")
    check(ScreenshotTrayModel.fileIdentity(at:resolved,regularOnly:false) == nil, "unavailable override rejected as a directory before listing")
}
check(ScreenshotFolder.resolve(home:testHome,defaults:defaults,custom:fixture.path)?.path == fixture.path, "existing custom directory")
check((try? FileManager.default.contentsOfDirectory(at:fixture,includingPropertiesForKeys:nil)) != nil, "custom directory readable")
check(ScreenshotFolder.resolve(home:testHome,defaults:nil,custom:"")?.path == "/tmp/vdtray-home/Desktop", "automatic Desktop unchanged")
print("PASS custom screenshot folder resolution and unavailable listings")
defaults.removePersistentDomain(forName:suite)
// Swift escapes construct real Unicode characters, rather than regex/source spellings.
let narrowPM = "Screenshot 2026-12-16 at 5.21.02\u{202F}PM.png"
let narrowAM = "Screenshot 2026-12-16 at 5.21.02\u{202F}AM.png"
for name in [narrowPM, narrowAM,
             "Screenshot 2026-12-16 at 5.21.02 PM.png",
             "Screenshot 2026-12-16 at 5.21.02\u{00A0}PM.png",
             "Screenshot 2026-12-16 at 5.21.02\u{202F}PM (2).png",
             "Screenshot 2026-12-16 at 17.21.02.png"] {
    check(ScreenshotWatcherModel.accepts(name), "accepted separator variant: \(name)")
}
let narrowRecording = "Screen Recording 2026-12-16 at 5.21.02\u{202F}PM.mov"
check(ScreenshotWatcherModel.accepts(narrowRecording) && ScreenshotWatcherModel.isRecording(narrowRecording), "U+202F recording accepted and classified")
for name in ["Screenshot 2026-12-16 at 5.21.02XPM.png", narrowPM + "junk",
             "Screenshot 2026-12-16 at 5.21.02 PM.txt"] {
    check(!ScreenshotWatcherModel.accepts(name), "rejected invalid separator/suffix: \(name)")
}
print("PASS U+202F screenshot accepted: \(narrowPM) (AM, plain space, U+00A0, duplicate, 24-hour and recording also pass)")
check(ScreenshotWatcherModel.accepts("Screenshot 2026-12-11 at 4.35.12 PM.png"), "accepted screenshot")
check(ScreenshotWatcherModel.accepts("Screenshot 2026-12-11 at 4.35.12 PM (2).png"), "accepted numbered")
check(!ScreenshotWatcherModel.accepts("Screenshot notes.png"), "reject notes")
check(!ScreenshotWatcherModel.accepts("Screenshot 2026-12-11 at 4.35.12 PM.txt"), "reject txt")
check(!ScreenshotWatcherModel.accepts("Screen Recording 2026-12-11 at 4.35.12 PM.jpg"), "reject recording")
check(ScreenshotWatcherModel.accepts("Screen Recording 2026-12-11 at 4.40.01 PM.mov"), "accepted recording")
check(!ScreenshotWatcherModel.accepts("Screen Recording budget.mp4"), "reject non-date recording")
check(!ScreenshotWatcherModel.accepts("Screen Recording 2026-12-11 at 4.40.01 PM.mp4\n"), "reject recording trailing newline")
check(ScreenshotWatcherModel.isRecording("Screen Recording 2026-12-11 at 4.40.01 PM.mov") && !ScreenshotWatcherModel.isRecording("Screenshot 2026-12-11 at 4.35.12 PM.png"), "recording kind")
check(!ScreenshotWatcherModel.recordingStable(size:0,previousSize:0,unchangedFor:2) && !ScreenshotWatcherModel.recordingStable(size:5,previousSize:4,unchangedFor:2) && !ScreenshotWatcherModel.recordingStable(size:5,previousSize:5,unchangedFor:1.49) && ScreenshotWatcherModel.recordingStable(size:5,previousSize:5,unchangedFor:1.5), "recording monotonic stability threshold")
check(!ScreenshotWatcherModel.accepts("Screenshot 2026-12-11 at 4.35.12 PM.PNG"), "reject uppercase extension")
check(!ScreenshotWatcherModel.stable(size: 0, previousSize: 0, stableReads: 1), "zero size")
check(!ScreenshotWatcherModel.stable(size: 2, previousSize: 1, stableReads: 1), "growth")
check(ScreenshotWatcherModel.stable(size: 2, previousSize: 2, stableReads: 1), "stable")
let zero=Date(timeIntervalSince1970:0)
check(!ScreenshotWatcherModel.pendingExpired(firstSeen:zero,now:zero.addingTimeInterval(29.9)) && ScreenshotWatcherModel.pendingExpired(firstSeen:zero,now:zero.addingTimeInterval(30)), "pending 30 second window")
check(ScreenshotWatcherModel.eligibleFile(isRegular:true,isSymlink:false) && !ScreenshotWatcherModel.eligibleFile(isRegular:false,isSymlink:false) && !ScreenshotWatcherModel.eligibleFile(isRegular:true,isSymlink:true), "regular nonsymlink only")
let ids: Set<ScreenshotWatcherModel.Identity> = [.init(inode: 2, name: "b"), .init(inode: 1, name: "a")]
let baseline = ScreenshotWatcherModel.baseline(ids)
check(baseline.handled == ids && baseline.pending.isEmpty, "baseline")
let live = ScreenshotWatcherModel.reconcile(existing: ids, handled: [], pending: [])
check(live.pending == ids, "reconcile pending")
struct D { let date: Date; let name: String }
let tie = Date(timeIntervalSince1970: 5)
check(ScreenshotWatcherModel.latest([D(date:tie,name:"a"),D(date:tie,name:"z")], birth:{$0.date}, name:{$0.name})?.name == "z", "latest tie name")
let earlierNarrow = "Screenshot 2026-12-16 at 5.21.02\u{202F}AM.png"
let laterPlain = "Screenshot 2026-12-16 at 5.21.02 PM.png"
let earlierNBSP = "Screenshot 2026-12-16 at 5.21.02\u{00A0}AM.png"
for earlier in [earlierNarrow, earlierNBSP] {
    check(ScreenshotTrayModel.isNewer(birth:tie,name:laterPlain,than:tie,oldName:earlier), "mixed separator watermark ordering")
    check(!ScreenshotTrayModel.isNewer(birth:tie,name:earlier,than:tie,oldName:laterPlain), "mixed separator reverse watermark ordering")
    check(ScreenshotWatcherModel.latest([D(date:tie,name:earlier),D(date:tie,name:laterPlain)], birth:{$0.date}, name:{$0.name})?.name == laterPlain, "mixed separator latest ordering")
}
let size = ScreenshotTrayModel.hoverSize(width:1000,height:500,visibleWidth:1200,visibleHeight:800)
check(size.width == 480 && size.height == 240, "hover cap")
let rect = ScreenshotTrayModel.placement(size:.init(width:72,height:72), visible:.init(x:0,y:0,width:800,height:600), corner:.lowerRight)
check(rect.x == 712 && rect.y == 16, "corner inset")
let upperLeft = ScreenshotTrayModel.placement(size:.init(width:72,height:72),visible:.init(x:10,y:20,width:800,height:600),corner:.upperLeft)
let lowerLeft = ScreenshotTrayModel.placement(size:.init(width:72,height:72),visible:.init(x:10,y:20,width:800,height:600),corner:.lowerLeft)
let upperRight = ScreenshotTrayModel.placement(size:.init(width:72,height:72),visible:.init(x:10,y:20,width:800,height:600),corner:.upperRight)
check(upperLeft.x == 26 && upperLeft.y == 532 && lowerLeft.x == 26 && lowerLeft.y == 36 && upperRight.x == 722 && upperRight.y == 532, "all four corners")
check(ScreenshotTrayModel.duration(4000) == 60 && ScreenshotTrayModel.duration(0) == 0 && ScreenshotTrayModel.duration(5) == 5, "duration clamp")
check(ScreenshotTrayModel.duration(-1) == 60 && ScreenshotTrayModel.duration(3601) == 60, "duration invalid reset")
check(ScreenshotTrayModel.corner("bad") == .lowerRight, "corner fallback")
let now=Date(timeIntervalSince1970:1000)
check(ScreenshotTrayModel.expired(deadline:ScreenshotTrayModel.sidecarDeadline(now),now:now.addingTimeInterval(86400)), "sidecar expiry")
check(ScreenshotTrayModel.showLatestAvailable(true,true) && !ScreenshotTrayModel.showLatestAvailable(true,false), "latest availability")
check(ScreenshotTrayModel.isNewer(birth:Date(timeIntervalSince1970:6),name:"a",than:tie,oldName:"z"), "birth wins")
check(ScreenshotTrayModel.isNewer(birth:tie,name:"z",than:tie,oldName:"a"), "name breaks birth tie")
let itemToken=UUID(), replacementToken=UUID(), itemID=UUID()
check(ScreenshotTrayModel.expiryIsCurrent(itemID:itemID,expectedID:itemID,token:itemToken,expectedToken:itemToken) && !ScreenshotTrayModel.expiryIsCurrent(itemID:itemID,expectedID:UUID(),token:itemToken,expectedToken:replacementToken), "expiry tied to item token")
let dragDir=ScreenshotTrayModel.dragDirectory(home:URL(fileURLWithPath:"/home/test"),bundleID:"com.test.app",id:UUID())
check(dragDir.path.contains("Library/Caches/com.test.app/tray-drag/"), "drag staging path")
// Repair regression cases use the same policies as the live watcher/controller.
check(!ScreenshotWatcherModel.accepts("Screenshot 2026-12-11 at 4.35.12 PM.png\n"), "M16 reject trailing newline")
let candidate=ScreenshotWatcherModel.Identity(inode:99,name:"capture")
let expiredHandled=ScreenshotWatcherModel.markHandled(candidate,in:[])
let afterExpiry=ScreenshotWatcherModel.reconcile(existing:[candidate],handled:expiredHandled,pending:[])
check(afterExpiry.handled.contains(candidate) && afterExpiry.pending.isEmpty,"M1 expired candidate cannot restart")
let afterDeletion=ScreenshotWatcherModel.reconcile(existing:[],handled:expiredHandled,pending:[])
let reused=ScreenshotWatcherModel.reconcile(existing:[candidate],handled:afterDeletion.handled,pending:[])
check(afterDeletion.handled.isEmpty && reused.pending.contains(candidate),"M18 deleted identity reused")
let smallRest=ScreenshotTrayModel.restSize(width:32,height:32)
let smallHover=ScreenshotTrayModel.hoverSize(width:32,height:32,visibleWidth:1200,visibleHeight:800)
check(smallRest.width == 72 && smallRest.height == 72 && smallHover.width == 320 && smallHover.height == 320,"M14 upscale 32 pt")
check(size.width == 480 && size.height == 240,"M14 1000x500 on 1200x800")
var watermark=ScreenshotTrayModel.Watermark()
check(watermark.admit(birth:tie,name:"new"),"M15 initial arrival")
// Retiring the visible item does not reset this session's watermark.
check(!watermark.admit(birth:zero,name:"older") && !watermark.admit(birth:tie,name:"new"),"M15 older retry after retirement")
check(watermark.admit(birth:tie.addingTimeInterval(1),name:"fresh"),"M15 new capture after retirement")
let identityA=ScreenshotTrayModel.FileIdentity(inode:4,birth:zero)
let snapshot=ScreenshotTrayModel.Snapshot(identity:identityA,size:123,modified:tie)
check(ScreenshotTrayModel.unchanged(before:snapshot,after:snapshot,pathSnapshot:snapshot),"recording unchanged descriptor and path pass")
check(!ScreenshotTrayModel.unchanged(before:snapshot,after:snapshot,pathSnapshot:.init(identity:.init(inode:5,birth:zero),size:123,modified:tie)),"recording path replacement rejects decoded frame")
check(!ScreenshotTrayModel.unchanged(before:snapshot,after:snapshot,pathSnapshot:nil),"recording missing path rejects decoded frame")
check(!ScreenshotTrayModel.unchanged(before:snapshot,after:nil,pathSnapshot:snapshot),"recording failed fstat rejects frame")
for changed in [ScreenshotTrayModel.Snapshot(identity:.init(inode:5,birth:zero),size:123,modified:tie),
                .init(identity:.init(inode:4,birth:tie),size:123,modified:tie),
                .init(identity:identityA,size:124,modified:tie),
                .init(identity:identityA,size:122,modified:tie),
                .init(identity:identityA,size:123,modified:zero)] {
    check(!ScreenshotTrayModel.unchanged(before:snapshot,after:changed,pathSnapshot:snapshot),"recording identity size or mtime mutation restarts wait")
    check(!ScreenshotTrayModel.unchanged(before:snapshot,after:snapshot,pathSnapshot:changed),"R2 M3 final lstat identity size or mtime mutation restarts wait")
}
check(ScreenshotTrayModel.copyReadSize(remaining:0)==0 && ScreenshotTrayModel.copyReadSize(remaining:1)==1 && ScreenshotTrayModel.copyReadSize(remaining:1_048_577)==1_048_576 && ScreenshotTrayModel.copyReadSize(remaining:UInt64.max)==1_048_576,"stage planner bounds even huge recordings to 1 MiB")
check(identityA != ScreenshotTrayModel.FileIdentity(inode:5,birth:zero) && identityA != ScreenshotTrayModel.FileIdentity(inode:4,birth:tie),"M6 inode and birth both required")
let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try! Data("A".utf8).write(to:file)
let original=ScreenshotTrayModel.fileIdentity(at:file)
check(original != nil,"M6 read real identity")
try! FileManager.default.removeItem(at:file)
try! Data("B".utf8).write(to:file)
check(ScreenshotTrayModel.fileIdentity(at:file) != original,"M6 replaced path refuses old identity")
try! FileManager.default.removeItem(at:file)
check(ScreenshotTrayModel.remainingLifetime(deadline:ScreenshotTrayModel.sidecarDeadline(now),now:now.addingTimeInterval(3600)) == 23*3600,"M11 relaunch schedules remaining 23 hours")
check(ScreenshotTrayModel.remainingLifetime(deadline:now,now:now.addingTimeInterval(1)) == 0,"M11 overdue removal immediate")
let cleanID=UUID(), identity=ScreenshotCleanupModel.Identity(inode:41,birth:zero), dragStart=Date(timeIntervalSince1970:1000), oldMtime=dragStart.addingTimeInterval(-30)
func cleanupEvidence(trigger:ScreenshotCleanupModel.Trigger = .drag, operation:ScreenshotCleanupModel.Operation = .copy, endpoint:ScreenshotCleanupModel.Point = .init(x:50,y:50), app:[ScreenshotCleanupModel.Rect] = [], display:ScreenshotCleanupModel.Identity = identity, before:ScreenshotCleanupModel.Identity = identity, after:ScreenshotCleanupModel.Identity = identity, drop:ScreenshotCleanupModel.Identity? = identity, sizeBefore:UInt64 = 100, sizeAfter:UInt64 = 100, sizeDrop:UInt64? = 100, mtimeBefore:Date = oldMtime, mtimeAfter:Date = oldMtime, mtimeDrop:Date? = oldMtime, started:Date = dragStart, cleanup:Bool = true, tray:Bool = true) -> ScreenshotCleanupModel.Evidence {
    .init(itemID:cleanID,operation:operation,trigger:trigger,endpoint:endpoint,visibleViddyWindows:app,identityAtDisplay:display,identityBeforeStage:before,identityAfterStage:after,identityAtDrop:drop,sizeBeforeStage:sizeBefore,sizeAfterStage:sizeAfter,sizeAtDrop:sizeDrop,modifiedBeforeStage:mtimeBefore,modifiedAfterStage:mtimeAfter,modifiedAtDrop:mtimeDrop,dragStarted:started,cleanupEnabled:cleanup,trayEnabled:tray)
}
let viddyWindow=[ScreenshotCleanupModel.Rect(x:0,y:0,width:100,height:100)]
let foreignWindow=[ScreenshotCleanupModel.Rect(x:40,y:40,width:20,height:20)]
check(ScreenshotCleanupModel.shouldArm(cleanupEvidence()),"cleanup arms accepted external copy")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(operation:.move)) && !ScreenshotCleanupModel.shouldArm(cleanupEvidence(operation:.delete)) && !ScreenshotCleanupModel.shouldArm(cleanupEvidence(operation:.none)),"cleanup ignores non-copy drag endings")
for trigger in [ScreenshotCleanupModel.Trigger.show,.timeout,.dismiss,.replacement,.singleClick,.doubleClick,.showInFinder,.copyImage,.copyFilePath] {
    check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(trigger:trigger)),"cleanup never arms for \(trigger)")
}
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(app:viddyWindow)),"cleanup ignores ViddyDictate window drop")
check(foreignWindow[0].contains(.init(x:50,y:50)) && ScreenshotCleanupModel.shouldArm(cleanupEvidence()),"M2 external receiver window does not veto a copy outside ViddyDictate")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(app:viddyWindow)),"M2 overlapping ViddyDictate frame still vetoes external receiver")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(cleanup:false)) && !ScreenshotCleanupModel.shouldArm(cleanupEvidence(tray:false)),"cleanup setting and tray off never arm")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(display:.init(inode:42,birth:zero))),"cleanup requires displayed identity")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(before:.init(inode:42,birth:zero))),"cleanup requires pre-stage identity")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(after:.init(inode:42,birth:zero))),"cleanup requires post-stage identity")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(drop:nil)),"cleanup requires identity at drop")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(sizeBefore:99)),"cleanup requires pre-stage size match")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(sizeAfter:99)),"cleanup requires post-stage size match")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(sizeDrop:nil)),"cleanup requires current size")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(mtimeBefore:oldMtime.addingTimeInterval(1))),"cleanup requires pre-stage mtime match")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(mtimeAfter:oldMtime.addingTimeInterval(1))),"cleanup requires post-stage mtime match")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(mtimeDrop:nil)),"cleanup requires current mtime")
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(mtimeBefore:dragStart.addingTimeInterval(-29.999),mtimeAfter:dragStart.addingTimeInterval(-29.999),mtimeDrop:dragStart.addingTimeInterval(-29.999))),"cleanup requires at least 30 seconds age")
func tick(_ seconds: Double) -> DispatchTime { DispatchTime(uptimeNanoseconds:UInt64(seconds * 1_000_000_000)) }
var cleanupLedger=ScreenshotCleanupModel.Ledger()
let firstJob=cleanupLedger.arm(cleanID,at:tick(100))!
check(firstJob.deadline == tick(102),"M7 monotonic deadline is two elapsed seconds")
check(cleanupLedger.arm(cleanID,at:tick(100)) == nil,"cleanup allows one pending request per item")
check(!cleanupLedger.takeDue(cleanID,token:firstJob.token,now:tick(101.99),cleanupEnabled:true,trayEnabled:true) && cleanupLedger.pending[cleanID]?.token == firstJob.token,"M7 early callback preserves pending job")
// File timestamps use wall time; the request deadline has no Date input.
let backwardWallClock=dragStart.addingTimeInterval(-3600)
check(backwardWallClock < dragStart && cleanupLedger.takeDue(cleanID,token:firstJob.token,now:tick(102),cleanupEnabled:true,trayEnabled:true),"M7 backward wall clock cannot delay elapsed deadline")
check(!cleanupLedger.requested.contains(cleanID),"M5 taking due job does not claim a Trash request")
// Simulate a failed final metadata check: no Trash, so the next stable drag can arm.
let secondJob=cleanupLedger.arm(cleanID,at:tick(140))!
check(!cleanupLedger.takeDue(cleanID,token:firstJob.token,now:tick(200),cleanupEnabled:true,trayEnabled:true) && cleanupLedger.pending[cleanID]?.token == secondJob.token,"M8 old callback cannot consume later drag even past both deadlines")
check(cleanupLedger.takeDue(cleanID,token:secondJob.token,now:tick(142),cleanupEnabled:true,trayEnabled:true),"M5 later stable drag remains eligible after failed final check")
check(cleanupLedger.markRequested(cleanID) && cleanupLedger.requested.contains(cleanID),"M5 record request only when Trash is issued")
check(cleanupLedger.arm(cleanID,at:tick(150)) == nil && !cleanupLedger.markRequested(cleanID),"cleanup never requests twice including failed Trash")
let cancelID=UUID(), cancelled=cleanupLedger.arm(cancelID,at:tick(100))!
cleanupLedger.cancel(cancelID)
let rearmed=cleanupLedger.arm(cancelID,at:tick(110))!
check(cancelled.token != rearmed.token,"M8 cancellation removes old token; rearm gets unique token")
check(!cleanupLedger.takeDue(cancelID,token:cancelled.token,now:tick(200),cleanupEnabled:true,trayEnabled:true) && cleanupLedger.pending[cancelID]?.token == rearmed.token,"M8 cancelled closure cannot claim re-enabled job")
check(!cleanupLedger.takeDue(cancelID,token:rearmed.token,now:tick(111),cleanupEnabled:true,trayEnabled:true) && cleanupLedger.pending[cancelID] != nil,"M8 early firing does not consume later request")
check(cleanupLedger.takeDue(cancelID,token:rearmed.token,now:tick(112),cleanupEnabled:true,trayEnabled:true),"M8 current token can claim current job")
let trayCancelID=UUID(), trayJob=cleanupLedger.arm(trayCancelID,at:tick(100))!
cleanupLedger.cancelAll()
check(!cleanupLedger.takeDue(trayCancelID,token:trayJob.token,now:tick(103),cleanupEnabled:true,trayEnabled:true),"tray-off or quit cancellation removes pending requests")
let disabledID=UUID(), disabledJob=cleanupLedger.arm(disabledID,at:tick(100))!
check(!cleanupLedger.takeDue(disabledID,token:disabledJob.token,now:tick(102),cleanupEnabled:false,trayEnabled:true) && !cleanupLedger.requested.contains(disabledID),"M5 disabled callback never records a request")
// Stage real bytes, then let the writer change only the original mtime.
let stagingRoot=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try! FileManager.default.createDirectory(at:stagingRoot,withIntermediateDirectories:true)
let chunkSource=stagingRoot.appendingPathComponent("chunk-source"), chunkTarget=stagingRoot.appendingPathComponent("chunk-copy")
let chunkBytes=Data((0..<(2 * ScreenshotTrayModel.copyChunkSize + 17)).map { UInt8($0 % 251) })
try! chunkBytes.write(to:chunkSource)
let chunkFile=ScreenshotTrayModel.OpenFile(url:chunkSource)!
check(chunkFile.copyChunks(to:chunkTarget,sourceURL:chunkSource),"bounded stage copies multiple chunks plus short tail")
check((try! Data(contentsOf:chunkTarget))==chunkBytes,"bounded stage preserves bytes")
check(!chunkFile.copyChunks(to:chunkTarget,sourceURL:chunkSource),"bounded stage refuses existing destination")
let abandonedTarget=stagingRoot.appendingPathComponent("abandoned")
let cancellation=ScreenshotTrayModel.StageCancellation()
var cancelChecks=0
check(!chunkFile.copyChunks(to:abandonedTarget,sourceURL:chunkSource,cancelled:{
    cancelChecks += 1
    if cancelChecks == 4 { cancellation.cancel() }
    return cancellation.isCancelled
}),"R2 S1 abandon between chunks")
check(cancelChecks == 4 && !FileManager.default.fileExists(atPath:abandonedTarget.path),"R2 S1 abandoned partial output removed before next copy")
let nextTarget=stagingRoot.appendingPathComponent("next-drag")
check(chunkFile.copyChunks(to:nextTarget,sourceURL:chunkSource) && (try! Data(contentsOf:nextTarget)) == chunkBytes,"R2 S1 next drag succeeds after abandon")
let queuedTarget=stagingRoot.appendingPathComponent("queued-abandon")
check(!chunkFile.copyChunks(to:queuedTarget,sourceURL:chunkSource,cancelled:{ cancellation.isCancelled }) && !FileManager.default.fileExists(atPath:queuedTarget.path),"R2 S1 cancelled queued stage creates no output")
try! FileManager.default.setAttributes([.modificationDate:oldMtime],ofItemAtPath:chunkSource.path)
check(chunkFile.verifiedSnapshot(at:chunkSource)==nil,"same fd post-check detects same-size mtime change")
check(!chunkFile.copyChunks(to:stagingRoot.appendingPathComponent("changed-copy"),sourceURL:chunkSource),"bounded stage refuses changed source")
let stageSource=stagingRoot.appendingPathComponent("original"), stagedURL=stagingRoot.appendingPathComponent("staged")
try! Data("verified bytes".utf8).write(to:stageSource)
try! FileManager.default.setAttributes([.modificationDate:oldMtime],ofItemAtPath:stageSource.path)
let stageFile=ScreenshotTrayModel.OpenFile(url:stageSource)!, stageBefore=ScreenshotCleanupModel.Snapshot(stageFile)
check(stageFile.copyChunks(to:stagedURL,sourceURL:stageSource),"R2 M2 actual staging copy verified before writer changes")
let bytes=try! Data(contentsOf:stagedURL)
try! FileManager.default.setAttributes([.modificationDate:oldMtime.addingTimeInterval(1)],ofItemAtPath:stageSource.path)
let stageAfter=ScreenshotCleanupModel.Snapshot(ScreenshotTrayModel.OpenFile(url:stageSource)!)
let staged=ScreenshotCleanupModel.verifiedCopy(at:stagedURL,byteCount:bytes.count,before:stageBefore,after:stageAfter)
check(stageAfter.modified != stageBefore.modified && staged?.url == stagedURL && (try! Data(contentsOf:stagedURL)) == bytes,"M4 cleanup-off mtime change after complete copy keeps verified drag URL")
for cleanup in [false, true] {
    check(staged?.url == stagedURL && !ScreenshotCleanupModel.shouldArm(cleanupEvidence(mtimeAfter:stageAfter.modified,cleanup:cleanup)),"R2 M2 mtime change keeps drag and original with cleanup \(cleanup)")
}
check(ScreenshotCleanupModel.verifiedCopy(at:stagedURL,byteCount:bytes.count+1,before:stageBefore,after:stageAfter) == nil,"M4 incomplete staging still refuses drag")
let stableCopy=ScreenshotCleanupModel.verifiedCopy(at:stagedURL,byteCount:bytes.count,before:stageBefore,after:stageBefore)!
// Staging evidence is independent of the setting; only the live end value is passed.
var liveCleanup=false
check(!ScreenshotCleanupModel.shouldArm(cleanupEvidence(mtimeBefore:stableCopy.before.modified,mtimeAfter:stableCopy.after!.modified,mtimeDrop:stableCopy.before.modified,cleanup:liveCleanup)),"M6 disabled end setting keeps original")
liveCleanup=true
check(ScreenshotCleanupModel.shouldArm(cleanupEvidence(mtimeBefore:stableCopy.before.modified,mtimeAfter:stableCopy.after!.modified,mtimeDrop:stableCopy.before.modified,cleanup:liveCleanup)),"M6 evidence retained while off allows setting enabled at drag end")
try! FileManager.default.removeItem(at:stagingRoot)
// Slice 4 repair round 2: gesture validity has no expiry-token dependency.
let gestureID=UUID()
for expiryToken in [itemToken, replacementToken] {
    check(ScreenshotTrayModel.gestureIsCurrent(itemID:itemID,expectedID:itemID,gestureID:gestureID,expectedGestureID:gestureID),"R2 M1 gesture survives expiry token \(expiryToken)")
}
check(!ScreenshotTrayModel.gestureIsCurrent(itemID:UUID(),expectedID:itemID,gestureID:gestureID,expectedGestureID:gestureID),"R2 M1 replacement item invalidates gesture")
check(!ScreenshotTrayModel.gestureIsCurrent(itemID:itemID,expectedID:itemID,gestureID:UUID(),expectedGestureID:gestureID),"R2 M1 new same-item gesture invalidates old stage")
check(!ScreenshotTrayModel.gestureIsCurrent(itemID:itemID,expectedID:itemID,gestureID:nil,expectedGestureID:gestureID),"R2 M1 release invalidates stage")
for elapsed in [29.9, 30.0, 30.1, 31.6] {
    check(ScreenshotWatcherModel.inspection(ready:false,firstSeen:zero,modified:zero.addingTimeInterval(29.9),now:zero.addingTimeInterval(elapsed),elapsed:elapsed) == (elapsed < 30 ? .retry : .expire),"R2 M4 changed decode uses normal expiry at \(elapsed)")
}
check(ScreenshotWatcherModel.inspection(ready:false,firstSeen:zero,modified:zero.addingTimeInterval(29.9),now:zero.addingTimeInterval(10),elapsed:30.1) == .expire,"R2 M4 monotonic expiry survives wall rollback")
// Round 2: exercise policies used by the actual worker and panel.
watermark.resetForFolderChange()
check(watermark.admit(birth:zero,name:"only arrival"),"R2 M4 folder change resets watermark")
let folderURL=URL(fileURLWithPath:"/captures")
check(ScreenshotTrayModel.folderChanged(previousPath:folderURL,path:folderURL,previousIdentity:identityA,identity:.init(inode:8,birth:zero)),"R2 M4 same path directory replacement")
check(!ScreenshotTrayModel.folderChanged(previousPath:folderURL,path:folderURL,previousIdentity:identityA,identity:identityA),"R2 M4 unchanged directory keeps baseline")
check(ScreenshotWatcherModel.shouldDecode(stable:false,firstSeen:zero,modified:zero.addingTimeInterval(29),now:zero.addingTimeInterval(30)),"R2 M2 deadline attempts decode even after size change")
check(!ScreenshotWatcherModel.shouldDecode(stable:false,firstSeen:zero,modified:zero.addingTimeInterval(29),now:zero.addingTimeInterval(29.9)),"R2 M2 unstable before deadline waits")
check(ScreenshotWatcherModel.shouldDecode(stable:true,firstSeen:zero,modified:zero.addingTimeInterval(29),now:zero.addingTimeInterval(29.9)),"R2 M2 stable candidate inspected on tick")
check(ScreenshotWatcherModel.inspection(ready:true,firstSeen:zero,modified:zero.addingTimeInterval(29),now:zero.addingTimeInterval(30)) == .deliver,"R2 M2 final deadline decode wins")
check(ScreenshotWatcherModel.inspection(ready:false,firstSeen:zero,modified:zero.addingTimeInterval(29),now:zero.addingTimeInterval(30)) == .expire,"R2 M2 expire after final failed inspect")
check(ScreenshotWatcherModel.inspection(ready:false,firstSeen:zero,modified:zero.addingTimeInterval(29),now:zero.addingTimeInterval(29.5)) == .retry,"R2 M2 retry without directory event")
var clicks=ScreenshotTrayModel.Clicks()
let clickA=UUID(), clickB=UUID()
check(!clicks.down(id:clickA,clickCount:1) && !clicks.down(id:clickB,clickCount:2),"R3 M3 AppKit double count on different item stays single")
check(!clicks.down(id:clickB,clickCount:1) && !clicks.down(id:clickB,clickCount:1),"R3 M3 distant same-item clicks classified single stay independent")
check(clicks.down(id:clickB,clickCount:2),"R3 M3 AppKit same-item double reveals")
check(clicks.down(id:clickB,clickCount:3),"R3 M3 higher AppKit click count reveals same item")
check(!clicks.down(id:clickA,clickCount:3),"R3 M3 higher click count cannot reveal replacement")
clicks = .init()
check(!clicks.down(id:clickB,clickCount:2),"R3 M3 reset cannot reveal a stale sequence")
// The inspection clock is wall time: a suspended process does not gain a new window.
check(ScreenshotWatcherModel.inspection(ready:true,firstSeen:zero,modified:zero.addingTimeInterval(45),now:zero.addingTimeInterval(60)) == .expire,"R3 M4 same-size late completion after sleep expires")
check(!ScreenshotWatcherModel.shouldDecode(stable:true,firstSeen:zero,modified:zero.addingTimeInterval(45),now:zero.addingTimeInterval(60)),"R3 M4 late completion is not decoded")
check(ScreenshotWatcherModel.inspection(ready:true,firstSeen:zero,modified:zero.addingTimeInterval(29),now:zero.addingTimeInterval(60)) == .deliver,"R3 M4 in-window completion inspected after sleep delivers")
check(ScreenshotWatcherModel.inspection(ready:false,firstSeen:zero,modified:zero.addingTimeInterval(29),now:zero.addingTimeInterval(60)) == .expire,"R3 M4 in-window undecodable or unstable still expires")
check(ScreenshotWatcherModel.inspection(ready:true,firstSeen:zero,modified:zero.addingTimeInterval(-1),now:zero.addingTimeInterval(60)) == .expire,"R3 M4 old mtime is not evidence of in-window writing")
check(ScreenshotWatcherModel.inspection(ready:true,firstSeen:zero,modified:nil,now:zero.addingTimeInterval(60)) == .expire,"R3 M4 missing metadata expires")
check(ScreenshotWatcherModel.inspection(ready:true,firstSeen:zero,modified:zero.addingTimeInterval(30),now:zero.addingTimeInterval(30)) == .deliver,"R3 M4 exact window boundary delivers")
check(ScreenshotWatcherModel.inspection(ready:true,firstSeen:zero,modified:zero.addingTimeInterval(30.001),now:zero.addingTimeInterval(30.001)) == .expire,"R3 M4 just beyond window expires")
check(ScreenshotWatcherModel.inspection(ready:true,firstSeen:zero,modified:zero,now:zero.addingTimeInterval(29.9)) == .deliver,"R3 M4 normal stable decode before deadline")
let scratch=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let dirA=scratch.appendingPathComponent("a"), dirB=scratch.appendingPathComponent("b"), link=scratch.appendingPathComponent("link")
try! FileManager.default.createDirectory(at:dirA,withIntermediateDirectories:true)
try! FileManager.default.createDirectory(at:dirB,withIntermediateDirectories:true)
try! FileManager.default.createSymbolicLink(at:link,withDestinationURL:dirA)
check(ScreenshotFolder.realPath(link) == dirA.resolvingSymlinksInPath().standardizedFileURL,"R2 M6 resolves capture folder symlink")
try! FileManager.default.removeItem(at:link)
try! FileManager.default.createSymbolicLink(at:link,withDestinationURL:dirB)
check(ScreenshotFolder.realPath(link) == dirB.resolvingSymlinksInPath().standardizedFileURL,"R2 M6 retarget resolves while old target survives")
// Same metadata helper as the live listing: unreadability must not erase baseline identity.
let unreadable=dirA.appendingPathComponent("Screenshot 2026-12-11 at 4.35.12 PM.png")
try! Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==")!.write(to:unreadable)
try! FileManager.default.setAttributes([.posixPermissions:0],ofItemAtPath:unreadable.path)
let listed=try! FileManager.default.contentsOfDirectory(at:dirA,includingPropertiesForKeys:nil)
// Darwin may enumerate /private/var/... for a scratch URL spelled /var/... .
// Compare the same canonical identity as the neighbouring folder-symlink checks.
check(listed.contains { $0.resolvingSymlinksInPath().standardizedFileURL == unreadable.resolvingSymlinksInPath().standardizedFileURL },"R3 M2 listable directory includes unreadable entry")
check(ScreenshotTrayModel.OpenFile(url:unreadable) == nil,"R3 M2 unreadable entry refuses a read descriptor")
let before=ScreenshotTrayModel.metadata(at:unreadable)!
let unreadableID=ScreenshotWatcherModel.Identity(inode:before.identity.inode,name:unreadable.lastPathComponent)
let unreadableBaseline=ScreenshotWatcherModel.baseline([unreadableID])
try! FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:unreadable.path)
let readable=ScreenshotTrayModel.OpenFile(url:unreadable)!
let readableID=ScreenshotWatcherModel.Identity(inode:readable.identity.inode,name:unreadable.lastPathComponent)
let permissionRecovery=ScreenshotWatcherModel.reconcile(existing:[readableID],handled:unreadableBaseline.handled,pending:[])
check(permissionRecovery.handled.contains(unreadableID) && permissionRecovery.pending.isEmpty,"R3 M2 granting read access never announces baseline file")
try! FileManager.default.removeItem(at:unreadable)
try! Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==")!.write(to:unreadable)
let fresh=ScreenshotTrayModel.metadata(at:unreadable)!
let freshID=ScreenshotWatcherModel.Identity(inode:fresh.identity.inode,name:unreadable.lastPathComponent)
check(freshID != unreadableID && ScreenshotWatcherModel.reconcile(existing:[freshID],handled:permissionRecovery.handled,pending:[]).pending.contains(freshID),"R3 M2 fresh inode reusing name is admitted")
let source=dirA.appendingPathComponent("source")
try! Data("original".utf8).write(to:source)
let opened=ScreenshotTrayModel.OpenFile(url:source)!
try! Data("replacement".utf8).write(to:source,options:.atomic)
let originalBytes=opened.readData()
check(originalBytes == nil || originalBytes == Data("original".utf8),"R2 M1 M3 fd read never follows replacement")
check(ScreenshotTrayModel.OpenFile(url:source)?.identity != opened.identity,"R2 M1 staging compares recorded identity")
let fileLink=dirA.appendingPathComponent("file-link")
try! FileManager.default.createSymbolicLink(at:fileLink,withDestinationURL:source)
check(ScreenshotTrayModel.OpenFile(url:fileLink) == nil,"R2 M3 fd refuses symlink")
try! FileManager.default.removeItem(at:scratch)
print("PASS screenshot tray model cases")
} }
