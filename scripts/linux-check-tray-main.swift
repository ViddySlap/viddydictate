import Foundation
func check(_ condition: @autoclosure () -> Bool, _ name: String) { if !condition() { fputs("FAIL \(name)\n", stderr); exit(1) } }
@main struct Main { static func main() {
check(ScreenshotWatcherModel.accepts("Screenshot 2026-12-11 at 4.35.12 PM.png"), "accepted screenshot")
check(ScreenshotWatcherModel.accepts("Screenshot 2026-12-11 at 4.35.12 PM (2).png"), "accepted numbered")
check(!ScreenshotWatcherModel.accepts("Screenshot notes.png"), "reject notes")
check(!ScreenshotWatcherModel.accepts("Screenshot 2026-12-11 at 4.35.12 PM.txt"), "reject txt")
check(!ScreenshotWatcherModel.accepts("Screen Recording 2026-12-11 at 4.35.12 PM.jpg"), "reject recording")
check(!ScreenshotWatcherModel.stable(size: 0, previousSize: 0, stableReads: 1), "zero size")
check(!ScreenshotWatcherModel.stable(size: 2, previousSize: 1, stableReads: 1), "growth")
check(ScreenshotWatcherModel.stable(size: 2, previousSize: 2, stableReads: 1), "stable")
let ids: Set<ScreenshotWatcherModel.Identity> = [.init(inode: 2, name: "b"), .init(inode: 1, name: "a")]
let baseline = ScreenshotWatcherModel.baseline(ids)
check(baseline.handled == ids && baseline.pending.isEmpty, "baseline")
let live = ScreenshotWatcherModel.reconcile(existing: ids, handled: [], pending: [])
check(live.pending == ids, "reconcile pending")
struct D { let date: Date; let name: String }
let tie = Date(timeIntervalSince1970: 5)
check(ScreenshotWatcherModel.latest([D(date:tie,name:"a"),D(date:tie,name:"z")], birth:{$0.date}, name:{$0.name})?.name == "z", "latest tie name")
let size = ScreenshotTrayModel.hoverSize(width:1000,height:500,visibleWidth:1200,visibleHeight:800)
check(size.width == 320 && size.height == 160, "hover cap")
let rect = ScreenshotTrayModel.placement(size:.init(width:72,height:72), visible:.init(x:0,y:0,width:800,height:600), corner:.lowerRight)
check(rect.x == 712 && rect.y == 16, "corner inset")
check(ScreenshotTrayModel.duration(4000) == 60 && ScreenshotTrayModel.duration(0) == 0 && ScreenshotTrayModel.duration(5) == 5, "duration clamp")
check(ScreenshotTrayModel.corner("bad") == .lowerRight, "corner fallback")
let now=Date(timeIntervalSince1970:1000)
check(ScreenshotTrayModel.expired(deadline:ScreenshotTrayModel.sidecarDeadline(now),now:now.addingTimeInterval(86400)), "sidecar expiry")
check(ScreenshotTrayModel.showLatestAvailable(true,true) && !ScreenshotTrayModel.showLatestAvailable(true,false), "latest availability")
print("PASS screenshot tray model cases: 15")
} }
