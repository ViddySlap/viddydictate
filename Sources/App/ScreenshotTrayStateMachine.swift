import Foundation

// Coordination only. Time, file validity, screen identity, and pointer state are inputs;
// no timers, filesystem reads, AppKit objects, or preference writes live here.
enum ScreenshotTrayStateMachine {
    typealias ItemID = UUID
    typealias ScreenID = UInt32
    enum Hold: Hashable { case press, menu, closeButton, fileGesture, externalDrag
        case otherButton(Int) }
    enum MovePhase: Equatable { case entering, armed, dragging, ending }
    enum Origin: Equatable { case thumbnail, settings(ScreenID?) }
    enum Lifetime: Equatable {
        case none, paused, running(token: UInt64, deadline: TimeInterval)
    }
    struct Item: Equatable {
        let id: ItemID
        var screen: ScreenID?
        var valid = true
        var hasImage = true
        // Assigned on adoption, hidden Show latest or a live duration edit outside Move.
        // Relayout and Move never change it.
        var presentedDuration: TimeInterval = 0
    }
    struct Move: Equatable {
        let id: UInt64
        let origin: Origin
        var exited = false
        var phase: MovePhase = .entering
        var restore = true
    }
    struct State: Equatable {
        var displayed: Item?
        var pending: Item?
        var listingUnavailable = false
        var visible = false
        var rendered: ItemID?
        var renderedScreen: ScreenID?
        var lifetime: Lifetime = .none
        var holds: Set<Hold> = []
        var move: Move?
        var screens: [ScreenID] = []
        var main: ScreenID?
        // Resolved saved Custom display, including its temporary main-display fallback.
        var customScreen: ScreenID?
        var enabled = true
        var duration: TimeInterval = 5
        var hoverEnabled = false
        var enlarged = false
        var pointerInside = false
        var hoverSuppressed = false
        var deferredLayout = false
        var deferredLatest = false
        var deferredShrink = false
        var expirySerial: UInt64 = 0
        var moveSerial: UInt64 = 0
        var hoverSerial: UInt64 = 0
        var reloadSerial: UInt64 = 0
        var idleSerial: UInt64 = 0
        var reloading: UInt64?
        var presentationScreen: ScreenID? {
            guard let displayed else { return nil }
            return customScreen ?? displayed.screen ?? main ?? screens.first
        }
        var canPresentItem: Bool {
            !listingUnavailable && visible && displayed?.valid == true && displayed?.hasImage == true
        }
    }
    enum Action: Equatable {
        case arrival(Item)
        case holdBegan(Hold), holdEnded(Hold)
        case displaysChanged([ScreenID], main: ScreenID?, custom: ScreenID?)
        case placementChanged(custom: ScreenID?), positionChanged(custom: ScreenID?)
        case layoutRequested
        case moveRequested(Origin), moveReady, moveDragged, moveCancelled(restore: Bool)
        case moveDropped(ok: Bool), moveEnded
        case pointerActivity, idleFired(UInt64, buttonsHeld: Bool = false)
        case expiryFired(UInt64)
        case hoverEntered, hoverExited, hoverElapsed(UInt64)
        case showLatest, reloadCompleted(ItemID, UInt64, valid: Bool, hasImage: Bool = true)
        case settingsChanged(enabled: Bool, duration: TimeInterval, hover: Bool)
        case folderChanged, watchingDisabled, listingFailed, dismiss
        case validity(ItemID, Bool, confirmedListing: Bool = false)
        case listingValidated([ItemID: Bool])
    }
    struct Event { let action: Action; let now: TimeInterval }
    enum Effect: Equatable {
        case present(ItemID, ScreenID), hideTile, showTile, retire(ItemID)
        case startExpiry(UInt64, TimeInterval), cancelExpiry
        case beginMove(Origin), endMove, startWiggle, stopWiggle
        case commitCustom, postStatus(String), invalidateWork
        case resumeHover(UInt64, TimeInterval), reload(ItemID, UInt64)
        case armIdle(UInt64, TimeInterval)
        case log(String)
    }

    enum WatcherTransition: Equatable { case unchanged, install, replace, retire }
    static func watcherTransition(installed: URL?, requested: URL?) -> WatcherTransition {
        if installed == requested { return .unchanged }
        if installed == nil { return .install }
        return requested == nil ? .retire : .replace
    }
    static func watcherAdoption(previous: URL?, resolved: URL) -> (folder: URL, retiring: Bool) {
        (resolved, previous != nil)
    }
    // Inputs are resolved URLs, independent of automatic/custom setting spelling.
    static func resolvedFolderChanged(previous: URL?, resolved: URL) -> Bool {
        previous != nil && previous != resolved
    }
    static func resetWatcherEvidence<T>(watermark: inout ScreenshotTrayModel.Watermark, dragFacts: inout [UUID: T]) {
        watermark = .init()
        dragFacts.removeAll()
    }
    static func acceptsMoveDrag(pressed: Bool) -> Bool { pressed }
    static func placementChanged(previous: ScreenshotTrayModel.CustomLocations, current: ScreenshotTrayModel.CustomLocations) -> Bool {
        previous.lastDisplay != current.lastDisplay || previous.lastDisplay.flatMap { previous.displays[$0] } != current.lastDisplay.flatMap { current.displays[$0] }
    }

    static func observeValidity(_ state: State, check: (ItemID) -> Bool) -> [ItemID: Bool] {
        var observations: [ItemID: Bool] = [:]
        for id in [state.displayed?.id, state.pending?.id].compactMap({ $0 }) where observations[id] == nil {
            observations[id] = check(id)
        }
        return observations
    }

    static func reduce(_ state: State, _ event: Event) -> (State, [Effect]) {
        var s = state
        var effects: [Effect] = []
        let now = event.now
        func cancelExpiry() {
            s.expirySerial += 1
            s.lifetime = .none
            effects.append(.cancelExpiry)
        }
        func startExpiry() {
            let duration = s.displayed?.presentedDuration ?? 0
            cancelExpiry()
            if duration > 0 {
                s.lifetime = .running(token: s.expirySerial, deadline: now + duration)
                effects.append(.startExpiry(s.expirySerial, duration))
            }
        }
        func hide(_ reason: String = "invalid") {
            if s.rendered != nil { effects.append(.log("screenshot tray: hidden (\(reason))")) }
            s.rendered = nil; s.renderedScreen = nil; effects.append(.hideTile)
        }
        func expire() {
            cancelExpiry(); s.visible = false; s.enlarged = false
            s.displayed?.hasImage = false
            s.hoverSerial += 1
            hide("expired")
        }
        func retire(_ reason: String = "invalid") {
            s.reloadSerial += 1; s.reloading = nil
            s.hoverSerial += 1
            if let id = s.displayed?.id { effects.append(.log("screenshot tray: retired (\(reason))")); effects.append(.retire(id)) }
            s.displayed = nil; s.visible = false; s.enlarged = false
            cancelExpiry(); hide(reason)
        }
        func present() {
            guard !s.listingUnavailable, s.enabled, s.visible, let item = s.displayed, item.valid, item.hasImage,
                  let screen = s.presentationScreen, s.screens.contains(screen) else { hide(s.listingUnavailable ? "listing-failed" : "display-change"); return }
            s.rendered = item.id; s.renderedScreen = screen
            effects.append(.present(item.id, screen))
        }
        func armIdle() {
            s.idleSerial += 1
            effects.append(.armIdle(s.idleSerial, 15))
        }
        func endMove(restore: Bool) {
            guard let move = s.move, move.phase != .ending else { return }
            s.move?.phase = .ending; s.move?.restore = restore
            s.idleSerial += 1
            // Lifetime settles at the exit event, independently of held buttons.
            if restore, s.enabled, s.visible {
                if case let .running(_, deadline) = s.lifetime {
                    if deadline <= now { expire() }
                } else { startExpiry() }
            }
            effects += [.stopWiggle, .endMove]
        }
        func requestHover() {
            s.hoverSerial += 1
            guard s.holds.isEmpty, s.hoverEnabled, !s.hoverSuppressed, s.move == nil, s.visible else { return }
            effects.append(.resumeHover(s.hoverSerial, s.pointerInside ? 0.15 : 0.2))
        }
        func latest() {
            guard s.enabled else { s.deferredLatest = false; return }
            guard !s.listingUnavailable else { s.deferredLatest = true; return }
            guard s.move == nil, s.holds.isEmpty else { s.deferredLatest = true; return }
            s.deferredLatest = false
            guard let item = s.displayed, item.valid else {
                retire()
                return
            }
            if item.hasImage {
                let wasVisible = s.visible
                let presentedDuration = s.duration
                if !wasVisible { s.displayed?.presentedDuration = presentedDuration }
                s.visible = true; present()
                // Base Show latest gate: presenting a visible item is a relayout.
                if !wasVisible { startExpiry() }
            } else {
                s.reloadSerial += 1; s.reloading = s.reloadSerial
                effects.append(.reload(item.id, s.reloadSerial))
            }
        }
        func flush() {
            guard s.move == nil, s.holds.isEmpty else { return }
            guard !s.listingUnavailable else { hide("listing-failed"); return }
            if let pending = s.pending {
                s.pending = nil
                if pending.valid && s.enabled {
                    if let old = s.displayed?.id { effects.append(.log("screenshot tray: retired (replaced)")); effects.append(.retire(old)) }
                    s.displayed = pending
                    let presentedDuration = s.duration
                    s.displayed?.presentedDuration = presentedDuration
                    s.deferredLatest = false
                    s.visible = true; s.enlarged = false; s.deferredShrink = false
                    s.reloadSerial += 1; s.reloading = nil; s.hoverSerial += 1
                    startExpiry()
                } else { effects.append(.retire(pending.id)) }
            }
            if !s.listingUnavailable, s.displayed?.valid == false, s.reloading == nil { retire() }
            if case let .running(_, deadline) = s.lifetime, deadline <= now { expire() }
            if s.deferredShrink {
                s.enlarged = false; s.deferredShrink = false
                if s.visible { startExpiry() }
            }
            s.deferredLayout = false
            if s.deferredLatest { latest() }
            else if s.visible { present() }
        }
        switch event.action {
        case let .arrival(item):
            guard s.enabled, s.displayed?.id != item.id, s.pending?.id != item.id else { break }
            // Never change action/geometry authority while any captured gesture owns it.
            if let pending = s.pending { effects.append(.retire(pending.id)) }
            s.pending = item
            flush()
        case let .holdBegan(kind):
            s.holds.insert(kind)
            // Every hold cancels armed hover; release never resumes it.
            s.hoverSerial += 1
            if s.move != nil {
                armIdle()
            }
        case let .holdEnded(kind):
            s.holds.remove(kind)
            // No callback observed or synthesized during the hold can become
            // eligible merely because the button was released.
            s.hoverSerial += 1
            // Exit remains meaningful during a hold. Settle it at final release,
            // using the latest pointer location; returning inside never enlarges.
            if s.holds.isEmpty, s.enlarged, !s.pointerInside {
                s.deferredShrink = true
            }
            if s.move?.exited == true, s.holds.isEmpty { s.move = nil }
            if s.move?.phase != .ending, s.move != nil { armIdle() }
            flush()
        case let .displaysChanged(screens, main, custom):
            s.screens = screens; s.main = main; s.customScreen = custom
            if let item = s.displayed, item.screen == nil || !screens.contains(item.screen!) {
                // Retained even when hidden; reconnect cannot undo corner fallback.
                s.displayed?.screen = main ?? screens.first
            }
            if let item = s.pending, item.screen == nil || !screens.contains(item.screen!) {
                s.pending?.screen = main ?? screens.first
            }
            s.deferredLayout = true
            if s.enlarged {
                // Even zero screens must consume the forced-shrink lifetime exactly once.
                s.deferredShrink = true
                if s.holds.isEmpty && s.move == nil { s.enlarged = false; s.deferredShrink = false; startExpiry() }
            }
            if screens.isEmpty || (s.rendered != nil && !screens.contains(state.renderedScreen ?? 0)) { hide("display-change") }
            endMove(restore: true)
            flush()
        case let .positionChanged(custom):
            s.customScreen = custom; s.deferredLayout = true
            endMove(restore: true); flush()
        case let .placementChanged(custom):
            s.customScreen = custom; s.deferredLayout = true; flush()
        case .layoutRequested:
            s.deferredLayout = true; flush()
        case let .moveRequested(origin):
            guard s.move == nil, !s.screens.isEmpty, !s.holds.contains(.externalDrag) else { break }
            s.moveSerial += 1; s.move = Move(id: s.moveSerial, origin: origin)
            s.reloadSerial += 1; s.reloading = nil; s.hoverSerial += 1
            s.hoverSuppressed = true
            // Shrink now; a paused lifetime starts only at exit.
            s.enlarged = false; s.deferredShrink = false
            effects += [.invalidateWork, .beginMove(origin), .startWiggle]
            armIdle()
        case .moveReady:
            if s.move?.phase == .entering { s.move?.phase = .armed }
        case .moveDragged:
            if s.move?.phase == .armed { s.move?.phase = .dragging }; armIdle()
        case let .moveCancelled(restore): endMove(restore: restore)
        case let .moveDropped(ok):
            guard s.move != nil, s.move?.phase != .ending else { break }
            // Mark ending before synchronous preference notifications can reenter.
            endMove(restore: true)
            if ok { effects.insert(.commitCustom, at: 0) }
            effects.append(.postStatus(ok ? "" : "Couldn't remember that spot."))
        case .moveEnded:
            guard let move = s.move, move.phase == .ending else { break }
            s.move?.exited = true
            if s.holds.isEmpty { s.move = nil }
            s.hoverSuppressed = true
            hide("move-ended")
            if !move.restore || !s.enabled {
                if let pending = s.pending { effects.append(.retire(pending.id)) }
                s.pending = nil; s.deferredLatest = false
                if !move.restore { retire("move-ended") }
            } else {
                flush()
            }
        case .pointerActivity:
            if s.move != nil { armIdle() }
        case let .idleFired(token, buttonsHeld):
            if s.move != nil && token == s.idleSerial {
                if !buttonsHeld && s.holds.isDisjoint(with: [.press, .closeButton]) && !s.holds.contains(where: { if case .otherButton = $0 { return true }; return false }) { endMove(restore: true) } else { armIdle() }
            }
        case let .expiryFired(token):
            if case let .running(live, deadline) = s.lifetime, live == token {
                if deadline > now { effects.append(.startExpiry(token, deadline - now)) }
                else if s.move == nil || s.move?.phase == .ending, !s.enlarged { expire() }
            }
        case .hoverEntered:
            if s.move != nil { armIdle(); break }
            // Track location even when the entry's enlargement is dropped.
            s.pointerInside = true
            guard s.holds.isEmpty else { break }
            requestHover()
        case .hoverExited:
            s.pointerInside = false
            if s.move == nil { s.hoverSuppressed = false }
            if s.move != nil { armIdle() } else { requestHover() }
        case let .hoverElapsed(token):
            guard s.holds.isEmpty, token == s.hoverSerial, s.move == nil, s.hoverEnabled, !s.hoverSuppressed else { break }
            if s.pointerInside, s.visible, s.displayed?.valid == true, !s.enlarged, !s.screens.isEmpty {
                cancelExpiry(); s.lifetime = .paused; s.enlarged = true; present()
            } else if !s.pointerInside, s.enlarged {
                s.enlarged = false; startExpiry(); present()
            }
        case .showLatest: latest()
        case let .reloadCompleted(id, token, valid, hasImage):
            guard token == s.reloading, token == s.reloadSerial, s.displayed?.id == id, s.enabled else { break }
            guard !s.listingUnavailable else { break }
            s.reloading = nil
            if !valid { retire(); break }
            // The completion carries a fresh main-thread identity check, newer
            // than watcher failures observed while decoding was outstanding.
            s.displayed?.valid = true
            s.displayed?.hasImage = hasImage
            // Base Show latest retires on decode failure as well as identity
            // failure. A fresh identity check cannot supply missing pixels.
            if !hasImage { s.deferredLatest = false; retire(); break }
            // A newly established hold can defer completion just like the initial request.
            s.deferredLatest = true; flush()
        case let .settingsChanged(enabled, duration, hover):
            let switchedOff = s.enabled && !enabled
            let durationChanged = s.duration != max(0, duration)
            s.enabled = enabled; s.duration = max(0, duration); s.hoverEnabled = hover
            // Disabling hover cancels callbacks even if it is reenabled before
            // their delay elapses. A fresh entry must arm a fresh token.
            if !hover { s.hoverSerial += 1 }
            if switchedOff {
                s.deferredLatest = false
                endMove(restore: false)
                if let pending = s.pending { effects.append(.retire(pending.id)) }; s.pending = nil
                retire("disabled")
            }
            if durationChanged, s.move == nil, s.displayed != nil {
                let presentedDuration = s.duration
                s.displayed?.presentedDuration = presentedDuration
                // Base live-edit rule: cancel the old timer, then restart a full
                // duration from now only for a visible, non-enlarged item.
                if s.visible && !s.enlarged { startExpiry() }
                else {
                    cancelExpiry()
                    if s.enlarged { s.lifetime = .paused }
                }
            }
            if !hover && s.enlarged { s.deferredShrink = true; flush() }
        case .watchingDisabled:
            s.holds.removeAll(); s.deferredLayout = false
            s.deferredLatest = false; s.deferredShrink = false
            s.reloadSerial += 1; s.reloading = nil
            // Placement with no watcher is allowed while disabled. Real captures
            // and their gestures belong to the session being stopped.
            if let pending = s.pending { effects.append(.retire(pending.id)) }; s.pending = nil
            if s.displayed != nil { endMove(restore: false); retire("disabled") }
        case .listingFailed:
            if s.displayed?.presentedDuration == 0 {
                s.listingUnavailable = true
                hide("listing-failed")
            } else if s.move != nil {
                // Enumeration failure is not proof of deletion. Retain identities,
                // images and lifetime for listing/exit validation, but expose no file.
                s.displayed?.valid = false; s.pending?.valid = false
                if s.rendered != nil { effects.append(.log("screenshot tray: hidden (listing-failed)")) }
                s.rendered = nil; s.renderedScreen = nil; effects.append(.showTile)
            } else {
                if let pending = s.pending { effects.append(.retire(pending.id)) }; s.pending = nil
                s.deferredLatest = false
                s.reloadSerial += 1; s.reloading = nil
                retire("listing-failed")
            }
        case .folderChanged:
            s.listingUnavailable = false
            s.deferredLatest = false
            s.reloadSerial += 1; s.reloading = nil
            if let pending = s.pending { effects.append(.retire(pending.id)) }; s.pending = nil
            endMove(restore: false); retire("folder-changed")
        case .dismiss:
            if s.move == nil { retire("dismissed") }
        case let .listingValidated(observations):
            // Settle both identities before flush can promote a held arrival.
            let needsFlush = s.listingUnavailable || s.displayed.map { observations[$0.id] != $0.valid || s.rendered != $0.id } == true
            if let id = s.displayed?.id { s.displayed?.valid = observations[id] ?? false }
            if let id = s.pending?.id { s.pending?.valid = observations[id] ?? false }
            s.listingUnavailable = false
            if s.displayed?.valid == false { hide("invalid") }
            if needsFlush { flush() }
        case let .validity(id, valid, confirmedListing):
            guard !s.listingUnavailable else { break }
            if s.displayed?.id == id { s.listingUnavailable = false }
            if s.displayed?.id == id { s.displayed?.valid = valid }
            if s.pending?.id == id { s.pending?.valid = valid }
            if !valid, s.move != nil {
                // A failed open cannot distinguish lost access from replacement.
                // Retain both identities and the deadline for exit revalidation;
                // a later successful check restores validity, as after listing failure.
                if s.displayed?.id == id {
                    if s.rendered != nil { effects.append(.log("screenshot tray: hidden (invalid)")) }
                    s.rendered = nil; s.renderedScreen = nil; effects.append(.showTile)
                }
            } else if s.move == nil {
                if !valid, s.displayed?.id == id {
                    // Withdraw stale pixels immediately, even during a hold or
                    // reload. Keep metadata until flush can settle ownership.
                    hide()
                    if confirmedListing, s.displayed?.presentedDuration == 0 { flush() }
                } else if valid, s.displayed?.id == id,
                          state.listingUnavailable || state.displayed?.valid != true || s.rendered != id {
                    flush()
                }
            }
        }
        return (s, effects)
    }
}
