import Cocoa

/// Headless-ish HUD layout probe (`--hud-probe`): drive the real `HUDPanel` through the scope-pill and
/// toast display settings — anchors, the single size scale —
/// and assert the resulting panel frames numerically. Needs a GUI session (panels flash briefly on
/// screen) but no mic, no key tap, no LM Studio. It covers the layout math, which is where regressions
/// would hide.
enum HUDProbe {
    private static var failures = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: String) {
        print("  [\(ok ? "PASS" : "FAIL")] \(name) — \(detail)")
        if !ok { failures += 1 }
    }

    private static func approx(_ a: CGFloat, _ b: CGFloat, tol: CGFloat = 1.5) -> Bool { abs(a - b) <= tol }
    private static func frameEq(_ a: NSRect, _ b: NSRect) -> Bool {
        approx(a.minX, b.minX) && approx(a.minY, b.minY) && approx(a.width, b.width) && approx(a.height, b.height)
    }

    static func run() -> Bool {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let snapshot = HUDDefaultsSnapshot()
        defer { snapshot.restore() }

        guard let vf = NSScreen.main?.visibleFrame else {
            print("[hud-probe] no screen — cannot probe layout")
            return false
        }
        print("[hud-probe] screen visibleFrame=\(vf)")
        let hud = HUDPanel()
        // Stable providers for the whole run: the scope pill's frame is now derived from the pointer, so
        // every probe that asserts a scope-* frame pins the pointer to one spot on the one visible screen.
        // (The pointer and screen seams both fall back to production when not set.)
        hud.pointerProviderForTesting = { NSPoint(x: vf.minX + 400, y: vf.maxY - 200) }
        hud.screensProviderForTesting = { [HUDPointerPlacement.Screen(frame: vf, visible: vf)] }

        probeLowPowerPill(hud, visibleFrame: vf)
        probeInfoPill(hud)
        probeAskBackChip(hud, visibleFrame: vf)
        probeAskBackChipReach(hud, visibleFrame: vf)
        probeInfoSide(hud, visibleFrame: vf)
        probeInfoEdges(hud, visibleFrame: vf)
        probeLowPowerToast(hud, visibleFrame: vf)
        probeModeAdaptiveRouterToast(hud, visibleFrame: vf)
        probePillAfterToast(hud)
        probeToastRevertMidTake(hud, visibleFrame: vf)
        probePointerFollow(hud, visibleFrame: vf)
        probeToastFollow(hud, visibleFrame: vf)
        probeUISize(hud, visibleFrame: vf)

        hud.hide()
        print("[hud-probe] \(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")")
        return failures == 0
    }

    private static func probeLowPowerPill(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        // 4) Low-power pill: compact capsule, scaled, and FOLLOWING THE POINTER (VDCURB1) — the pill no
        //    longer homes to the position setting, so the pointer and screen sources are pinned here.
        Settings.hudUIScale = 1.0
        let point = NSPoint(x: vf.minX + 400, y: vf.maxY - 200)
        let screens = [HUDPointerPlacement.Screen(frame: vf, visible: vf)]
        hud.pointerProviderForTesting = { point }
        hud.screensProviderForTesting = { screens }
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.show()
        var f = hud.frameForTesting
        check("pill-size", approx(f.width, 112) && approx(f.height, 64), "size=\(f.size) expect≈(112, 64)")
        let pillExpect = HUDPointerPlacement.origin(pointer: point, size: f.size, scale: 1.0,
                                                    screens: screens, fallback: 0)
        check("pill-follows-pointer",
              approx(f.origin.x, pillExpect.x) && approx(f.origin.y, pillExpect.y),
              "origin=\(f.origin) expect≈\(pillExpect) (equals HUDPointerPlacement.origin(...) for the provider pointer)")

        // Item A: the scope spans the FULL pill width (x≈0, width≈pill width).
        var wf = hud.pillWaveFrameForTesting
        check("pill-scope-full-width",
              approx(wf.origin.x, 0) && approx(wf.width, 112),
              "waveFrame=\(wf) expect x≈0, width≈112")

        Settings.hudUIScale = 1.5
        hud.show()
        f = hud.frameForTesting
        check("pill-scale", approx(f.width, 168) && approx(f.height, 96), "size=\(f.size) expect≈(168, 96)")
        // The full-width scope tracks the pill scale.
        wf = hud.pillWaveFrameForTesting
        check("pill-scope-full-width-scaled",
              approx(wf.origin.x, 0) && approx(wf.width, 168),
              "waveFrame=\(wf) expect x≈0, width≈168")
    }

    private static func probeInfoPill(_ hud: HUDPanel) {
        // Item B: the low-power INFO PILL is content-gated (lock and/or cleanup), grows as more
        // elements join, sits beside the scope on its row, and NEVER moves the scope pill — its on-screen
        // frame is invariant across every info-pill show/hide/resize.
        Settings.hudUIScale = 1.0

        // idle: nothing locked, cleanup off -> scope only, no info pill.
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.setCleanup(enabled: false, level: 0)
        hud.show()
        let scopeIdle = hud.frameForTesting
        check("info-hidden-when-idle", !hud.infoPillShownForTesting,
              "shown=\(hud.infoPillShownForTesting) expect false")

        // locked only -> the info pill appears, beside the scope on its row; the scope stays put.
        hud.update(state: "Locked — speaking", target: "probe", text: "", locked: true)
        check("info-shown-when-locked", hud.infoPillShownForTesting, "shown=\(hud.infoPillShownForTesting)")
        let infoLocked = hud.infoPillFrameForTesting
        check("scope-invariant-locked", frameEq(hud.frameForTesting, scopeIdle),
              "scope=\(hud.frameForTesting) expect=\(scopeIdle)")
        check("info-beside-scope-right", infoLocked.minX >= scopeIdle.maxX + 1.5 && infoLocked.minX <= scopeIdle.maxX + 12,
              "infoMinX=\(infoLocked.minX) scopeMaxX=\(scopeIdle.maxX)")
        check("info-same-row-as-scope", approx(infoLocked.midY, scopeIdle.midY),
              "infoMidY=\(infoLocked.midY) scopeMidY=\(scopeIdle.midY)")

        // cleanup only -> the info pill appears (keycap + labeled slider); the scope stays put.
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.setCleanup(enabled: true, level: 1)
        check("info-shown-when-cleanup", hud.infoPillShownForTesting, "shown=\(hud.infoPillShownForTesting)")
        let infoCleanup = hud.infoPillFrameForTesting
        check("scope-invariant-cleanup", frameEq(hud.frameForTesting, scopeIdle),
              "scope=\(hud.frameForTesting) expect=\(scopeIdle)")

        // both -> the widest pill (lock + keycap + slider); the scope still stays put.
        hud.update(state: "Locked — speaking", target: "probe", text: "", locked: true)
        hud.setCleanup(enabled: true, level: 2)
        check("info-shown-when-both", hud.infoPillShownForTesting, "shown=\(hud.infoPillShownForTesting)")
        let infoBoth = hud.infoPillFrameForTesting
        check("scope-invariant-both", frameEq(hud.frameForTesting, scopeIdle),
              "scope=\(hud.frameForTesting) expect=\(scopeIdle)")
        check("info-wider-with-more-elements",
              infoBoth.width > infoLocked.width && infoBoth.width > infoCleanup.width,
              "both=\(infoBoth.width) locked=\(infoLocked.width) cleanup=\(infoCleanup.width)")

        // The REAL take-start path: hide() then show() with lock+cleanup already latched. show()
        // applies the info pill twice (layoutPill, then the post-clamp re-anchor); the second apply
        // must not strand the appear animation — once it settles, every gated element must actually
        // be visible (not stuck at alpha 0 inside a visible empty capsule). Spin the runloop so the
        // phase-2 grow completes and phase 3 gets scheduled (model alphas flip to 1 at that point).
        hud.hide()
        hud.show()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
        let invis = hud.infoPillInvisibleContentForTesting
        check("info-contents-visible-after-show", hud.infoPillShownForTesting && invis.isEmpty,
              "shown=\(hud.infoPillShownForTesting) invisible=\(invis)")
        // The symmetric negative: NOTHING that is not part of the current set may still be visible under
        // the capsule (item 1a bleed / item 2 jumble). Before the content-gating rebuild the animated
        // path never hid elements absent from both curSet and newSet, so a glyph left over from an
        // earlier transition (or never touched at all) leaked under the lock/bullseye band. Must be [].
        let stray = hud.infoPillStrayVisibleContentForTesting
        check("info-no-stray-after-show", stray.isEmpty,
              "stray=\(stray) expect [] (no content leaking under the capsule)")
        check("scope-invariant-after-reshow", frameEq(hud.frameForTesting, scopeIdle),
              "scope=\(hud.frameForTesting) expect=\(scopeIdle)")

        // turning everything back off hides the info pill again; the scope is still invariant.
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.setCleanup(enabled: false, level: 0)
        check("info-hidden-again", !hud.infoPillShownForTesting, "shown=\(hud.infoPillShownForTesting)")
        check("scope-invariant-after-hide", frameEq(hud.frameForTesting, scopeIdle),
              "scope=\(hud.frameForTesting) expect=\(scopeIdle)")

        // BULLSEYE glyph (notes-bullseye BT2): arming the sticky-note bullseye adds the leftmost target
        // glyph to the pill and widens it, and the scope still never moves; disarming clears it. This is
        // the GUI-context confirmation the headless build links could not run (--hud-probe needs a GUI
        // session) — it pins the info-pill bullseye glyph so it cannot silently regress.
        hud.update(state: "Locked — speaking", target: "probe", text: "", locked: true)
        hud.setCleanup(enabled: false, level: 0)
        hud.setBullseyeArmed(false)
        let infoLockOnly = hud.infoPillFrameForTesting
        hud.setBullseyeArmed(true)
        check("info-shown-when-bullseye", hud.infoPillShownForTesting,
              "shown=\(hud.infoPillShownForTesting)")
        let infoLockBullseye = hud.infoPillFrameForTesting
        check("info-bullseye-widens-pill", infoLockBullseye.width > infoLockOnly.width,
              "lock+bullseye=\(infoLockBullseye.width) lock=\(infoLockOnly.width)")
        check("scope-invariant-bullseye", frameEq(hud.frameForTesting, scopeIdle),
              "scope=\(hud.frameForTesting) expect=\(scopeIdle)")
        // NEW live-path pin (a): stray-content EMPTY right after setBullseyeArmed on a SHOWN pill — the
        // DIRECT setBullseyeArmed -> updateInfoPill path, not the hide()/show()-mediated one the earlier
        // "info-no-stray-after-show" pin covers. Arming/disarming the bullseye glyph on a live pill must
        // never leave a glyph stranded under the capsule (the item 1a bleed class). This is the assertion
        // the last conductor recommended but never added; it is one of the pins that would have surfaced a
        // stray-content leak on the very path BUG 1's toast-revert re-runs.
        check("info-no-stray-after-bullseye-arm", hud.infoPillStrayVisibleContentForTesting.isEmpty,
              "stray=\(hud.infoPillStrayVisibleContentForTesting) expect [] (armed on a shown pill)")
        hud.setBullseyeArmed(false)
        check("info-bullseye-clears-on-disarm",
              approx(hud.infoPillFrameForTesting.width, infoLockOnly.width),
              "afterDisarm=\(hud.infoPillFrameForTesting.width) lockOnly=\(infoLockOnly.width)")
        check("info-no-stray-after-bullseye-disarm", hud.infoPillStrayVisibleContentForTesting.isEmpty,
              "stray=\(hud.infoPillStrayVisibleContentForTesting) expect [] (disarmed on a shown pill)")
    }

    /// VDASK-5 repair round 1 (M1): the ? chip beside the info pill, driven through the real HUD. It shows exactly
    /// when ask-back is on and the info pill shows (each content set), sits at the pill's right end, follows a width
    /// change, ignores nothing a click should do, and always shows the same state as the full-box ?.
    private static func probeAskBackChip(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        Settings.hudUIScale = 1.0
        hud.pointerProviderForTesting = { NSPoint(x: vf.minX + 400, y: vf.maxY - 200) }
        hud.hide()
        hud.setBullseyeArmed(false)
        hud.setArmedMode(glyph: nil)
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.setCleanup(enabled: false, level: 0)
        hud.show()
        let on = AskBackToggleRules.state(enabled: true, cleanupOn: true, level: .tighten, provider: .claude)
        let off = AskBackToggleRules.state(enabled: false, cleanupOn: true, level: .tighten, provider: .claude)
        hud.setAskBackToggle(on)
        // Each info-pill content set: with ask-back on, the chip is shown exactly when the pill is.
        check("chip-hidden-when-pill-hidden (Raw, nothing locked)",
              !hud.infoPillShownForTesting && !hud.askBackChipShownForTesting,
              "pill=\(hud.infoPillShownForTesting) chip=\(hud.askBackChipShownForTesting) expect false, false")
        // Rows named "forced-bright-placement" push a bright state while the HUD shows cleanup off. The controller
        // never produces that pair; they check where and when the HUD draws a bright chip, nothing more.
        // Locking with ask-back already on: the placement alone shows the chip, with no state push after it.
        hud.update(state: "Locked — speaking", target: "probe", text: "", locked: true)
        check("chip-forced-bright-placement-when-lock-only (S5)", hud.infoPillShownForTesting && hud.askBackChipShownForTesting,
              "pill=\(hud.infoPillShownForTesting) chip=\(hud.askBackChipShownForTesting) expect true, true")
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.setAskBackToggle(off)
        hud.update(state: "Locked — speaking", target: "probe", text: "", locked: true)
        check("chip-hidden-when-ask-back-not-on", hud.infoPillShownForTesting && !hud.askBackChipShownForTesting,
              "pill=\(hud.infoPillShownForTesting) chip=\(hud.askBackChipShownForTesting) expect true, false")
        // VDASKCHIP b3: Raw with the stored level still at Summarize; the pill shows (locked), the chip must not.
        // The chip starts visibly bright beside a locked Summarize pill, so only the Raw push can hide it.
        hud.setCleanup(enabled: true, level: 2)
        hud.setAskBackToggle(AskBackToggleRules.state(enabled: true, cleanupOn: true, level: .summarize,
                                                      provider: .claude))
        let brightBeforeRaw = hud.infoPillShownForTesting && hud.askBackChipPanelVisibleForTesting
        let pillBeforeRaw = hud.infoPillFrameForTesting
        let raw = AskBackToggleRules.state(enabled: true, cleanupOn: false, level: .summarize, provider: .claude)
        hud.setAskBackToggle(raw)
        let fullBox = hud.askBackButtonStateForTesting
        check("chip-hidden-when-cleanup-off-at-summarize",
              brightBeforeRaw && hud.infoPillShownForTesting && frameEq(hud.infoPillFrameForTesting, pillBeforeRaw)
                && !hud.askBackChipPanelVisibleForTesting
                && fullBox == raw && fullBox.clickable && fullBox.outlined && !fullBox.bright,
              "brightBefore=\(brightBeforeRaw) pill=\(hud.infoPillShownForTesting) \(hud.infoPillFrameForTesting) (was \(pillBeforeRaw)) "
                + "panel=\(hud.askBackChipPanelVisibleForTesting) fullBox=\(fullBox) expect true, same pill, hidden, clickable outlined")
        hud.setCleanup(enabled: false, level: 0)
        hud.setAskBackToggle(on)
        check("chip-forced-bright-placement-when-locked", hud.infoPillShownForTesting && hud.askBackChipShownForTesting,
              "pill=\(hud.infoPillShownForTesting) chip=\(hud.askBackChipShownForTesting)")
        let chipHit = hud.askBackChipFrameForTesting
        let chipPanel = hud.askBackChipPanelFrameForTesting
        check("chip-panel-real-frame-and-visibility (S1)",
              hud.askBackChipPanelVisibleForTesting && chipPanel.contains(chipHit)
                && chipPanel.width >= chipHit.width && chipPanel.height > chipHit.height,
              "visible=\(hud.askBackChipPanelVisibleForTesting) panel=\(chipPanel) hit=\(chipHit) expect a visible panel with room around the button")
        hud.setAskBackToggle(off)
        check("chip-hides-on-a-state-change-alone", hud.infoPillShownForTesting && !hud.askBackChipShownForTesting,
              "pill=\(hud.infoPillShownForTesting) chip=\(hud.askBackChipShownForTesting) expect true, false")
        // Move and widen the shown pill while the chip is off, then turn it on with no further placement.
        let capBeforeOff = hud.infoPillFrameForTesting
        hud.pointerProviderForTesting = { NSPoint(x: vf.minX + 300, y: vf.maxY - 350) }
        hud.followTickForTesting()
        hud.setBullseyeArmed(true)
        let capMoved = hud.infoPillFrameForTesting
        hud.setAskBackToggle(on)
        let chipReopened = hud.askBackChipFrameForTesting
        check("chip-reopens-beside-the-pill-where-it-is-now (S3)",
              hud.askBackChipPanelVisibleForTesting
                && !approx(capMoved.maxX, capBeforeOff.maxX) && !approx(capMoved.midY, capBeforeOff.midY)
                && approx(chipReopened.minX - capMoved.maxX, AskBackChipRules.gap)
                && approx(chipReopened.midY, capMoved.midY),
              "chip=\(chipReopened) capsule=\(capMoved) (was \(capBeforeOff))")
        hud.setAskBackToggle(off)
        hud.setBullseyeArmed(false)
        hud.pointerProviderForTesting = { NSPoint(x: vf.minX + 400, y: vf.maxY - 200) }
        hud.followTickForTesting()
        hud.setAskBackToggle(on)
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.setCleanup(enabled: true, level: 1)
        check("chip-shown-at-tighten", hud.infoPillShownForTesting && hud.askBackChipShownForTesting,
              "pill=\(hud.infoPillShownForTesting) chip=\(hud.askBackChipShownForTesting)")
        let capCleanup = hud.infoPillFrameForTesting
        let chipCleanup = hud.askBackChipFrameForTesting
        check("chip-at-pill-right-end-after-level-word",
              chipCleanup.minX >= capCleanup.maxX + 2 && chipCleanup.minX <= capCleanup.maxX + 8
                && approx(chipCleanup.midY, capCleanup.midY),
              "chip=\(chipCleanup) capsule=\(capCleanup) expect chip just right of the capsule, centred on it")
        let outlined = AskBackToggleRules.state(enabled: true, cleanupOn: true, level: .cleanup, provider: .claude)
        hud.setCleanup(enabled: true, level: 0)
        hud.setAskBackToggle(outlined)
        check("chip-hidden-at-cleanup-outlined (S2)",
              outlined.outlined && hud.infoPillShownForTesting && !hud.askBackChipShownForTesting,
              "pill=\(hud.infoPillShownForTesting) chip=\(hud.askBackChipShownForTesting) expect true, false")
        hud.setAskBackToggle(on)
        hud.setCleanup(enabled: false, level: 0)
        hud.update(state: "Locked — speaking", target: "probe", text: "", locked: true)
        hud.setBullseyeArmed(true)
        let capWide = hud.infoPillFrameForTesting
        check("chip-follows-a-width-change",
              capWide.width != capCleanup.width && approx(hud.askBackChipFrameForTesting.minX - capWide.maxX,
                                                          chipCleanup.minX - capCleanup.maxX),
              "chip=\(hud.askBackChipFrameForTesting) capsule=\(capWide) (was \(chipCleanup) / \(capCleanup))")
        hud.setBullseyeArmed(false)
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.setArmedMode(glyph: "A")
        check("chip-forced-bright-placement-beside-an-armed-pill",
              hud.infoPillShownForTesting && hud.askBackChipShownForTesting,
              "pill=\(hud.infoPillShownForTesting) chip=\(hud.askBackChipShownForTesting)")
        // What the controller really pushes while a mode is armed: cleanup is off, so no chip.
        hud.setAskBackToggle(AskBackToggleRules.state(enabled: true, cleanupOn: false, level: .tighten,
                                                      provider: .claude))
        check("chip-hidden-beside-an-armed-pill-with-the-real-state",
              hud.infoPillShownForTesting && !hud.askBackChipPanelVisibleForTesting,
              "pill=\(hud.infoPillShownForTesting) panel=\(hud.askBackChipPanelVisibleForTesting) expect true, false")
        hud.setAskBackToggle(on)
        hud.setArmedMode(glyph: nil)
        check("chip-hidden-again-with-the-pill", !hud.infoPillShownForTesting && !hud.askBackChipShownForTesting,
              "pill=\(hud.infoPillShownForTesting) chip=\(hud.askBackChipShownForTesting)")
        hud.setCleanup(enabled: true, level: 2)
        hud.hide()
        hud.setAskBackToggle(on)   // a state push after hide must not bring the chip back
        check("chip-hidden-when-the-HUD-hides", !hud.askBackChipShownForTesting, "chip=\(hud.askBackChipShownForTesting)")

        // The chip and the full-box ? always show the same state; a greyed chip is not clickable.
        let states: [AskBackToggleState] = [
            AskBackToggleRules.state(enabled: true, cleanupOn: true, level: .tighten, provider: .claude),
            AskBackToggleRules.state(enabled: false, cleanupOn: true, level: .summarize, provider: .codex),
            AskBackToggleRules.state(enabled: true, cleanupOn: true, level: .cleanup, provider: .claude),
            AskBackToggleRules.state(enabled: true, cleanupOn: true, level: .tighten, provider: .local),
        ]
        var same = true
        for st in states {
            hud.setAskBackToggle(st)
            if hud.askBackChipStateForTesting != st || hud.askBackButtonStateForTesting != st { same = false }
        }
        check("chip-and-full-box-show-the-same-state", same, "pushed \(states.count) states")

        // A click reaches the HUD's onToggleAskBack, which the controller turns into the one setting flip.
        var clicks = 0
        hud.onToggleAskBack = { clicks += 1 }
        hud.clickAskBackChipForTesting()
        check("chip-click-reaches-onToggleAskBack", clicks == 1, "clicks=\(clicks)")
        hud.onToggleAskBack = nil

        // Pill on the LEFT of the scope (pointer at the right edge): the chip goes on the capsule's left end, inside
        // the screen and clear of the scope pill.
        hud.setAskBackToggle(on)
        hud.setCleanup(enabled: true, level: 1)
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.pointerProviderForTesting = { NSPoint(x: vf.maxX - 20, y: vf.maxY - 200) }
        hud.show()
        let sc = hud.frameForTesting, cap = hud.infoPillFrameForTesting, chip = hud.askBackChipFrameForTesting
        check("chip-left-of-the-capsule-when-the-pill-flips-left",
              hud.askBackChipShownForTesting && chip.maxX <= cap.minX && chip.minX >= vf.minX && chip.maxX <= sc.minX,
              "chip=\(chip) capsule=\(cap) scope=\(sc)")
        hud.hide()
        hud.pointerProviderForTesting = { NSPoint(x: vf.minX + 400, y: vf.maxY - 200) }
    }

    /// VDASK-5 repair round 2 (S1): move the pointer across follow ticks and prove the real chip can be reached
    /// and clicked, then that leaving resumes following and hide/mode changes reset the hold.
    private static func probeAskBackChipReach(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        Settings.hudUIScale = 1.0
        let screens = [HUDPointerPlacement.Screen(frame: vf, visible: vf)]
        hud.hide()
        hud.setBullseyeArmed(false)
        hud.setArmedMode(glyph: nil)
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.setCleanup(enabled: true, level: 1)
        hud.setAskBackToggle(AskBackToggleRules.state(enabled: true, cleanupOn: true, level: .tighten, provider: .claude))
        hud.screensProviderForTesting = { screens }
        let start = NSPoint(x: vf.minX + 300, y: vf.maxY - 300)

        func freezeChip(from start: NSPoint) -> Bool {
            var pointer = start
            hud.pointerProviderForTesting = { pointer }
            hud.followTickForTesting()
            for _ in 0..<80 {
                let chip = hud.askBackChipFrameForTesting
                if chip.contains(pointer) && hud.askBackChipHoldingForTesting { return true }
                let target = NSPoint(x: chip.midX, y: chip.midY)
                pointer = NSPoint(x: pointer.x + (target.x - pointer.x) * 0.1,
                                  y: pointer.y + (target.y - pointer.y) * 0.1)
                hud.pointerProviderForTesting = { pointer }
                hud.followTickForTesting()
            }
            return hud.askBackChipHoldingForTesting
        }

        hud.pointerProviderForTesting = { start }
        hud.show()
        hud.followTickForTesting()
        let chipStart = hud.askBackChipFrameForTesting
        let panelStart = hud.askBackChipPanelFrameForTesting
        check("chip-reach-real-panel-visible (S1)",
              hud.askBackChipPanelVisibleForTesting && panelStart.contains(chipStart),
              "visible=\(hud.askBackChipPanelVisibleForTesting) panel=\(panelStart) hit=\(chipStart)")

        let reached = freezeChip(from: start)
        let frozenChip = hud.askBackChipFrameForTesting
        let frozenScope = hud.frameForTesting
        check("chip-reachable-from-the-scope-across-ticks (S1)",
              reached && hud.askBackChipHoldingForTesting && hud.askBackChipPanelVisibleForTesting
                && frozenChip.contains(NSPoint(x: frozenChip.midX, y: frozenChip.midY)),
              "reached=\(reached) holding=\(hud.askBackChipHoldingForTesting) chip=\(frozenChip) scope=\(frozenScope)")

        let reachPoint = NSPoint(x: frozenChip.midX, y: frozenChip.midY)
        hud.pointerProviderForTesting = { reachPoint }
        hud.followTickForTesting()
        check("chip-reachable-click-position-does-not-move (S1)",
              frameEq(hud.askBackChipFrameForTesting, frozenChip)
                && frameEq(hud.frameForTesting, frozenScope)
                && hud.askBackChipFrameForTesting.contains(reachPoint),
              "chip=\(hud.askBackChipFrameForTesting) scope=\(hud.frameForTesting) frozenChip=\(frozenChip) frozenScope=\(frozenScope) point=\(reachPoint)")
        var clicks = 0
        let oldClick = hud.onToggleAskBack
        hud.onToggleAskBack = { clicks += 1 }
        hud.clickAskBackChipForTesting()
        hud.onToggleAskBack = oldClick
        check("chip-reachable-click-fires (S1)", clicks == 1, "clicks=\(clicks)")

        let away = NSPoint(x: vf.minX + 100, y: vf.maxY - 100)
        hud.pointerProviderForTesting = { away }
        hud.followTickForTesting()
        let scopeAway = hud.frameForTesting
        let expectedAway = HUDPointerPlacement.origin(pointer: away, size: scopeAway.size, scale: 1.0,
                                                      screens: screens, fallback: 0)
        check("chip-leave-resumes-following (S1)",
              !hud.askBackChipHoldingForTesting
                && approx(scopeAway.minX, expectedAway.x) && approx(scopeAway.minY, expectedAway.y),
              "holding=\(hud.askBackChipHoldingForTesting) scope=\(scopeAway) expect≈\(expectedAway)")

        // Turning ask-back off under a resting pointer: the hidden chip reports no frame, so the next tick
        // releases the hold. `onScreenFrame` is read from the HUD's own chip object (private, hence Mirror).
        let chipObject = Mirror(reflecting: hud).children
            .first { $0.label == "askBackChip" }?.value as? AskBackToggleChip
        hud.pointerProviderForTesting = { start }
        hud.show()
        hud.followTickForTesting()
        let frozeForOff = freezeChip(from: start)
        let oldHit = hud.askBackChipFrameForTesting
        let oldHitPoint = NSPoint(x: oldHit.midX, y: oldHit.midY)
        hud.pointerProviderForTesting = { oldHitPoint }
        hud.followTickForTesting()
        let heldBeforeOff = hud.askBackChipHoldingForTesting
        let frameBeforeOff = chipObject?.onScreenFrame
        hud.setAskBackToggle(AskBackToggleRules.state(enabled: false, cleanupOn: true, level: .tighten, provider: .claude))
        let frameAfterOff = chipObject?.onScreenFrame
        let pillAfterOff = hud.infoPillShownForTesting
        hud.followTickForTesting()
        check("chip-off-under-the-pointer-releases-hold (S1)",
              frozeForOff && heldBeforeOff && frameBeforeOff != nil && pillAfterOff && frameAfterOff == nil
                && !hud.askBackChipHoldingForTesting,
              "froze=\(frozeForOff) heldBefore=\(heldBeforeOff) frameBefore=\(String(describing: frameBeforeOff)) "
                + "pill=\(pillAfterOff) frameAfter=\(String(describing: frameAfterOff)) holding=\(hud.askBackChipHoldingForTesting)")
        hud.setAskBackToggle(AskBackToggleRules.state(enabled: true, cleanupOn: true, level: .tighten, provider: .claude))
        hud.hide()

        // Hide clears the latch even after an active freeze.
        hud.pointerProviderForTesting = { start }
        hud.show()
        hud.followTickForTesting()
        let frozeForHide = freezeChip(from: start)
        hud.hide()
        check("chip-hide-resets-hold (S1)",
              frozeForHide && !hud.askBackChipHoldingForTesting && !hud.askBackChipPanelVisibleForTesting,
              "froze=\(frozeForHide) holding=\(hud.askBackChipHoldingForTesting) visible=\(hud.askBackChipPanelVisibleForTesting)")

        // A display-mode change (the thinking spinner and back) clears it too.
        hud.pointerProviderForTesting = { start }
        hud.show()
        hud.followTickForTesting()
        let frozeForMode = freezeChip(from: start)
        hud.setThinking(true)
        let clearedByThinking = !hud.askBackChipHoldingForTesting
        hud.setThinking(false)
        let clearedAfterThinking = !hud.askBackChipHoldingForTesting
        check("chip-mode-change-resets-hold (S1)",
              frozeForMode && clearedByThinking && clearedAfterThinking,
              "froze=\(frozeForMode) duringThinking=\(clearedByThinking) afterThinking=\(clearedAfterThinking)")

        hud.hide()
        hud.setCleanup(enabled: false, level: 0)
        hud.setArmedMode(glyph: nil)
        hud.setBullseyeArmed(false)
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.pointerProviderForTesting = { NSPoint(x: vf.minX + 400, y: vf.maxY - 200) }
        hud.screensProviderForTesting = { [HUDPointerPlacement.Screen(frame: vf, visible: vf)] }
        Settings.hudUIScale = 1.0
    }

    private static func probeInfoSide(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        // New: the info pill sits BESIDE the scope on its row — right unless it would pass the screen's
        // visible right edge, then left. Pin the flip and the no-overlap invariant in both layouts.
        Settings.hudUIScale = 1.0
        hud.hide()
        hud.setBullseyeArmed(false)
        hud.setCleanup(enabled: false, level: 0)
        hud.update(state: "Locked — speaking", target: "probe", text: "", locked: true)
        hud.screensProviderForTesting = { [HUDPointerPlacement.Screen(frame: vf, visible: vf)] }

        // Pointer pinned at the right edge: the right-hand layout would overflow, so the info pill flips
        // to the LEFT of the scope and stays inside the visible frame.
        hud.pointerProviderForTesting = { NSPoint(x: vf.maxX - 20, y: vf.maxY - 200) }
        hud.show()
        let s = hud.frameForTesting
        let i = hud.infoPillFrameForTesting
        check("info-flips-left-at-right-edge",
              i.maxX <= s.minX - 1.5 && i.maxX >= s.minX - 12 && i.minX >= vf.minX,
              "info=\(i) scope=\(s) expect info left of scope and inside vf=\(vf)")

        // No-overlap in BOTH layouts: pointer at vf.minX + 400 (right-hand layout) and at vf.maxX - 20
        // (left-hand layout). Each time: show, read both frames, hide before the next.
        hud.hide()
        hud.pointerProviderForTesting = { NSPoint(x: vf.minX + 400, y: vf.maxY - 200) }
        hud.show()
        let sRight = hud.frameForTesting
        let iRight = hud.infoPillFrameForTesting
        let rightOK = !sRight.intersects(iRight) && vf.contains(sRight) && vf.contains(iRight)

        hud.hide()
        hud.pointerProviderForTesting = { NSPoint(x: vf.maxX - 20, y: vf.maxY - 200) }
        hud.show()
        let sLeft = hud.frameForTesting
        let iLeft = hud.infoPillFrameForTesting
        let leftOK = !sLeft.intersects(iLeft) && vf.contains(sLeft) && vf.contains(iLeft)

        check("info-never-overlaps-scope", rightOK && leftOK,
              "right layout info=\(iRight) scope=\(sRight); left layout info=\(iLeft) scope=\(sLeft)")

        // Cleanup: restore the providers `run` installed at its start and the scale.
        hud.hide()
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        Settings.hudUIScale = 1.0
        hud.pointerProviderForTesting = { NSPoint(x: vf.minX + 400, y: vf.maxY - 200) }
        hud.screensProviderForTesting = { [HUDPointerPlacement.Screen(frame: vf, visible: vf)] }
    }

    private static func probeInfoEdges(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        // Edge coverage for the info capsule: the flip back to the right, both ends of the size slider, the
        // top and bottom screen edges, and (VDCURF) a visible frame too narrow for the left-hand layout,
        // where the capsule's left edge wins over the scope: it never starts left of the frame.
        Settings.hudUIScale = 1.0
        hud.hide()
        hud.setBullseyeArmed(false)
        hud.setCleanup(enabled: false, level: 0)
        hud.update(state: "Locked — speaking", target: "probe", text: "", locked: true)
        hud.screensProviderForTesting = { [HUDPointerPlacement.Screen(frame: vf, visible: vf)] }

        func showAt(_ p: NSPoint) -> (scope: NSRect, info: NSRect) {
            hud.hide()
            hud.pointerProviderForTesting = { p }
            hud.show()
            return (hud.frameForTesting, hud.infoPillFrameForTesting)
        }
        func layoutOK(_ f: (scope: NSRect, info: NSRect), in r: NSRect) -> Bool {
            !f.scope.intersects(f.info) && r.contains(f.scope) && r.contains(f.info)
                && approx(f.scope.midY, f.info.midY)
        }
        let rightP = NSPoint(x: vf.minX + 400, y: vf.maxY - 200)
        let leftP = NSPoint(x: vf.maxX - 20, y: vf.maxY - 200)

        // 1) Flip back: left of the scope at the right edge, then the pointer moves away and a follow tick
        //    re-applies the info pill, which returns to the right-hand layout.
        let first = showAt(leftP)
        let wasLeft = first.info.maxX <= first.scope.minX - 1.5
        hud.pointerProviderForTesting = { rightP }
        hud.followTickForTesting()
        let s1 = hud.frameForTesting
        let i1 = hud.infoPillFrameForTesting
        check("info-flips-back-right",
              wasLeft && i1.minX >= s1.maxX + 1.5 && i1.minX <= s1.maxX + 12
                && approx(s1.midY, i1.midY) && vf.contains(i1),
              "first=\(first.info) after=\(i1) scope=\(s1) expect info right of scope on its row, inside vf=\(vf)")

        // 2) Smallest size (70 percent): both layouts hold and the capsule keeps its height floor.
        Settings.hudUIScale = 0.7
        let minR = showAt(rightP)
        let minL = showAt(leftP)
        check("info-scale-min-layouts-ok",
              layoutOK(minR, in: vf) && layoutOK(minL, in: vf)
                && minR.info.height >= 30.5 && minL.info.height >= 30.5,
              "right info=\(minR.info) left info=\(minL.info) expect heights >= 30.5 inside vf=\(vf)")

        // 3) Largest size (160 percent).
        Settings.hudUIScale = 1.6
        let maxR = showAt(rightP)
        let maxL = showAt(leftP)
        let gapR = maxR.info.minX - maxR.scope.maxX
        check("info-scale-max-layouts-ok",
              layoutOK(maxR, in: vf) && layoutOK(maxL, in: vf)
                && approx(maxR.info.height, 54) && approx(maxL.info.height, 54) && gapR >= 1.5 && gapR <= 14,
              "right info=\(maxR.info) left info=\(maxL.info) gap=\(gapR) expect heights ≈54, gap in [1.5, 14]")

        // 4, 5) Top and bottom screen edges.
        Settings.hudUIScale = 1.0
        let top = showAt(NSPoint(x: vf.minX + 400, y: vf.maxY - 5))
        check("info-at-top-edge", layoutOK(top, in: vf), "info=\(top.info) scope=\(top.scope) vf=\(vf)")
        let bottom = showAt(NSPoint(x: vf.minX + 400, y: vf.minY + 5))
        check("info-at-bottom-edge", layoutOK(bottom, in: vf), "info=\(bottom.info) scope=\(bottom.scope) vf=\(vf)")

        // Narrow fixtures, built from the live widths (the widest set: bullseye, lock, cleanup).
        hud.setBullseyeArmed(true)
        hud.setCleanup(enabled: true, level: 1)
        let wide = showAt(rightP)
        let scopeW = wide.scope.width
        let fullW = wide.info.width
        let narrow = NSRect(x: vf.minX, y: vf.minY, width: scopeW + 7 + fullW - 40, height: vf.height)
        let narrowP = NSPoint(x: narrow.maxX - 20, y: narrow.maxY - 200)
        func scopeAtFormula(_ scope: NSRect, pointer p: NSPoint, screen r: NSRect) -> Bool {
            let o = HUDPointerPlacement.origin(pointer: p, size: scope.size, scale: 1.0,
                                               screens: [HUDPointerPlacement.Screen(frame: r, visible: r)],
                                               fallback: 0)
            return abs(scope.minX - o.x) <= 0.5 && abs(scope.minY - o.y) <= 0.5
        }

        hud.screensProviderForTesting = { [HUDPointerPlacement.Screen(frame: narrow, visible: narrow)] }
        let n = showAt(narrowP)
        // 6) Room for the capsule but not beside the scope: its left edge lands exactly on the frame's.
        check("info-left-clamped-narrow-frame", abs(n.info.minX - narrow.minX) <= 0.5,
              "info=\(n.info) narrow=\(narrow) fullW=\(fullW) expect info.minX ≈ narrow.minX")
        // 7) The scope pill never moves for the capsule.
        check("info-narrow-scope-unmoved", scopeAtFormula(n.scope, pointer: narrowP, screen: narrow),
              "scope=\(n.scope) expect the HUDPointerPlacement.origin(...) position")
        // 8) The capsule stays inside the narrow frame, on the scope's row.
        check("info-narrow-inside-visible",
              n.info.minX >= narrow.minX - 0.5 && n.info.maxX <= narrow.maxX + 0.5
                && approx(n.scope.midY, n.info.midY),
              "info=\(n.info) narrow=\(narrow)")

        // 9) A frame narrower than the capsule: the left edge still wins and the scope still does not move.
        let tiny = NSRect(x: vf.minX, y: vf.minY, width: fullW - 20, height: vf.height)
        let tinyP = NSPoint(x: tiny.maxX - 20, y: tiny.maxY - 200)
        hud.screensProviderForTesting = { [HUDPointerPlacement.Screen(frame: tiny, visible: tiny)] }
        let t = showAt(tinyP)
        check("info-tiny-frame-left-edge-wins",
              abs(t.info.minX - tiny.minX) <= 0.5 && scopeAtFormula(t.scope, pointer: tinyP, screen: tiny),
              "info=\(t.info) scope=\(t.scope) tiny=\(tiny)")

        // 10) The clamp is zero when the capsule fits: lock only, the capsule sits flush left of the scope.
        hud.setBullseyeArmed(false)
        hud.setCleanup(enabled: false, level: 0)
        hud.screensProviderForTesting = { [HUDPointerPlacement.Screen(frame: narrow, visible: narrow)] }
        let small = showAt(narrowP)
        check("info-left-unshifted-when-it-fits",
              abs(small.info.maxX - (small.scope.minX - 7)) <= 0.5 && small.info.minX >= narrow.minX - 0.5,
              "info=\(small.info) scope=\(small.scope) expect info.maxX ≈ scope.minX - 7")

        // Cleanup: restore what probeInfoSide restores, plus bullseye and cleanup off.
        hud.hide()
        hud.setBullseyeArmed(false)
        hud.setCleanup(enabled: false, level: 0)
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        Settings.hudUIScale = 1.0
        hud.pointerProviderForTesting = { NSPoint(x: vf.minX + 400, y: vf.maxY - 200) }
        hud.screensProviderForTesting = { [HUDPointerPlacement.Screen(frame: vf, visible: vf)] }
    }

    private static func probeLowPowerToast(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        // 5) In low power, a short `toast()` now renders as a pill-styled capsule grown to fit (NOT the
        //    full box); a LONGER message grows the capsule wider; and `answer()` (paragraph-length web
        //    results) still forces the full readable box. This is the intended behavior change from the
        //    old "every low-power toast pops the full box".
        Settings.hudUIScale = 1.0
        let fullBoxW = min(1080, vf.width - 80)

        hud.toast("Nothing heard", duration: 0.2)
        let shortToast = hud.frameForTesting
        check("lowpower-toast-is-pill",
              shortToast.width >= 290 && shortToast.width < fullBoxW * 0.6,
              "width=\(shortToast.width) expect pill-ish (>=290, <\(fullBoxW * 0.6))")

        hud.toast("⚠️ Cleanup timed out — pasted raw. Your original transcript is on the clipboard; ⌘V to paste it.", duration: 0.2)
        let longToast = hud.frameForTesting
        check("lowpower-longer-toast-grows-wider", longToast.width > shortToast.width,
              "long=\(longToast.width) short=\(shortToast.width)")
        check("lowpower-toast-never-full-box", longToast.width <= fullBoxW + 1.5,
              "long=\(longToast.width) fullBox=\(fullBoxW)")

        hud.answer("The tallest mountain in the world is Mount Everest at 8,849 metres above sea level, on the border of Nepal and the Tibet Autonomous Region of China.")
        let answerBox = hud.frameForTesting
        check("lowpower-answer-stays-full", answerBox.width > 600, "width=\(answerBox.width) expect>600 (full box)")
    }

    private static func probeModeAdaptiveRouterToast(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        // Router status toasts use the default non-forced path. Pin that exact path renders in the pill
        // so a current-mode refresh cannot silently collapse back to an always-full presentation.
        Settings.hudUIScale = 1.0
        let fullBoxW = min(1080, vf.width - 80)
        let message = "🔒 Private vault files are refused."

        hud.toast(message, duration: 0.2)
        let finalOnlyToast = hud.frameForTesting
        check("router-toast-final-only-uses-pill",
              finalOnlyToast.width >= 290 && finalOnlyToast.width < fullBoxW * 0.75,
              "width=\(finalOnlyToast.width) expect pill-ish (>=290, <\(fullBoxW * 0.75))")
    }

    private static func probePillAfterToast(_ hud: HUDPanel) {
        // 6) After a toast, a fresh take returns to the scope pill.
        hud.hide()
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.setCleanup(enabled: false, level: 0)
        hud.show()
        let f = hud.frameForTesting
        check("pill-after-toast", approx(f.width, 112), "width=\(f.width) expect≈112")

        // 6b) The toast-cycle half of the stray-visible guard: with lock + cleanup latched, a toast
        // tears the info pill down (its dwell timer fires the pill's hide(), which now resets per-element
        // state) and the returning take re-shows lock + keycap + slider. Nothing may strand under the
        // returning capsule, and every gated element must actually be visible. This is the path item 2
        // hit — toast→pill cycles started `apply` from a dirty per-element state.
        hud.update(state: "Locked — speaking", target: "probe", text: "", locked: true)
        hud.setCleanup(enabled: true, level: 2)
        hud.show()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))   // let the pill settle with content in
        hud.toast("Nothing heard", duration: 0.2)                     // tears the info pill down for the dwell
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))   // dwell timer fires the pill's hide()
        hud.update(state: "Locked — speaking", target: "probe", text: "", locked: true)
        hud.setCleanup(enabled: true, level: 2)
        hud.show()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))   // returning take settles
        let strayReturn = hud.infoPillStrayVisibleContentForTesting
        let invisReturn = hud.infoPillInvisibleContentForTesting
        check("info-no-stray-after-toast-return", hud.infoPillShownForTesting && strayReturn.isEmpty,
              "shown=\(hud.infoPillShownForTesting) stray=\(strayReturn) expect shown, []")
        check("info-contents-visible-after-toast-return", invisReturn.isEmpty,
              "invisible=\(invisReturn) expect []")
    }

    private static func probeToastRevertMidTake(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        // 7) NEW live-path pin (b): the BUG 1 regression pin. In low power with a take LIVE, fire the exact
        //    mid-take Option+N confirmation toast; when its dwell fires, the HUD must revert to the recording
        //    SCOPE (panel back on screen + oscilloscope animating), NOT order itself off-screen. Under the
        //    pre-fix code the dwell called hide(), so the whole HUD vanished for the rest of the take while
        //    audio kept capturing — the exact BUG 1 symptom. This pin fails there and passes only with the
        //    take-aware dismissToast(). It is the pin the last conductor recommended but never added.
        Settings.hudUIScale = 1.0

        let point = NSPoint(x: vf.minX + 400, y: vf.maxY - 200)
        let screens = [HUDPointerPlacement.Screen(frame: vf, visible: vf)]
        hud.pointerProviderForTesting = { point }
        hud.screensProviderForTesting = { screens }

        hud.hide()
        hud.setCleanup(enabled: false, level: 0)
        hud.setTakeActive(false)
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.show()                                  // the low-power scope pill is up, wave running
        let scopeBefore = hud.frameForTesting
        let scopeExpected = HUDPointerPlacement.origin(pointer: point, size: scopeBefore.size,
                                                       scale: 1.0, screens: screens, fallback: 0)
        check("revert-scope-at-pointer-before-toast",
              approx(scopeBefore.minX, scopeExpected.x) && approx(scopeBefore.minY, scopeExpected.y),
              "origin=\(scopeBefore.origin) expect≈\(scopeExpected) (HUDPointerPlacement.origin(...))")
        check("revert-scope-up-before-toast",
              hud.panelVisibleForTesting && hud.pillWaveActiveForTesting && approx(scopeBefore.width, 112),
              "visible=\(hud.panelVisibleForTesting) wave=\(hud.pillWaveActiveForTesting) w=\(scopeBefore.width)")

        hud.setTakeActive(true)                     // the take is live
        hud.toast(NotesBullseyeLogic.setToast, duration: 0.2)         // the exact mid-take confirmation toast
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))   // mid-dwell: the toast is up, scope stopped
        let toastDuring = hud.frameForTesting
        let toastExpected = HUDPointerPlacement.origin(pointer: point, size: toastDuring.size,
                                                       scale: 1.0, screens: screens, fallback: 0)
        check("revert-toast-near-pointer-during-toast",
              approx(toastDuring.minX, toastExpected.x) && approx(toastDuring.minY, toastExpected.y),
              "origin=\(toastDuring.origin) expect≈\(toastExpected) (toast placed beside the pointer)")
        check("revert-toast-stops-scope-mid-dwell", !hud.pillWaveActiveForTesting,
              "wave=\(hud.pillWaveActiveForTesting) expect false (scope stopped for the toast dwell)")

        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))   // the dwell timer fires dismissToast()
        let scopeAfter = hud.frameForTesting
        check("revert-scope-onscreen-after-dwell", hud.panelVisibleForTesting,
              "visible=\(hud.panelVisibleForTesting) expect true (HUD must NOT order out mid-take)")
        check("revert-wave-active-after-dwell", hud.pillWaveActiveForTesting,
              "wave=\(hud.pillWaveActiveForTesting) expect true (oscilloscope back)")
        check("revert-scope-at-pointer-after-dwell",
              approx(scopeAfter.minX, scopeExpected.x) && approx(scopeAfter.minY, scopeExpected.y),
              "origin=\(scopeAfter.origin) expect≈\(scopeExpected) (back at the pointer)")
        check("revert-is-scope-pill", approx(scopeAfter.width, 112) && frameEq(scopeAfter, scopeBefore),
              "after=\(scopeAfter) before=\(scopeBefore) expect the 112x64 scope pill back in place")

        // With NO take live, a toast over a scope pill must still re-home the toast and then hide it.
        hud.setTakeActive(false)
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.show()
        hud.toast(NotesBullseyeLogic.setToast, duration: 0.2)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        let noTakeToast = hud.frameForTesting
        let noTakeExpected = HUDPointerPlacement.origin(pointer: point, size: noTakeToast.size,
                                                        scale: 1.0, screens: screens, fallback: 0)
        check("revert-no-take-toast-at-pointer",
              approx(noTakeToast.minX, noTakeExpected.x) && approx(noTakeToast.minY, noTakeExpected.y),
              "origin=\(noTakeToast.origin) expect≈\(noTakeExpected) (toast placed beside the pointer)")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))   // dwell fires; no take -> hide()
        check("revert-hides-when-no-take", !hud.panelVisibleForTesting,
              "visible=\(hud.panelVisibleForTesting) expect false (no take -> dwell hides)")

        hud.hide()
    }

    private static func probePointerFollow(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        // 8) VDCURB1: the scope pill and the thinking ring follow the pointer (30 Hz), the info pill
        //    rides with them, and a toast keeps the fixed home. Two screens are described through the
        //    screen seam so "uses the pointer's screen, not NSScreen.main" is assertable on one display.
        let oneScreen = [HUDPointerPlacement.Screen(frame: vf, visible: vf)]
        let ringScale = CGFloat(Settings.hudUIScale)

        // 8a) A moved pointer moves the pill.
        hud.hide()
        Settings.hudUIScale = 1.0
        hud.screensProviderForTesting = { oneScreen }
        let a = NSPoint(x: vf.minX + 300, y: vf.maxY - 300)
        let b = NSPoint(x: a.x + 120, y: a.y - 120)
        hud.pointerProviderForTesting = { a }
        hud.show()
        hud.followTickForTesting()
        hud.pointerProviderForTesting = { b }
        hud.followTickForTesting()
        var f = hud.frameForTesting
        var expected = HUDPointerPlacement.origin(pointer: b, size: f.size, scale: 1.0,
                                                 screens: oneScreen, fallback: 0)
        check("pill-tracks-pointer-move",
              approx(f.origin.x, expected.x) && approx(f.origin.y, expected.y),
              "origin=\(f.origin) expect≈\(expected)")

        // 8b) The thinking ring follows too, at the single size scale.
        hud.hide()
        hud.setThinking(true)
        let c = NSPoint(x: vf.minX + 260, y: vf.maxY - 260)
        let d = NSPoint(x: c.x + 140, y: c.y - 140)
        hud.pointerProviderForTesting = { c }
        hud.followTickForTesting()
        hud.pointerProviderForTesting = { d }
        hud.followTickForTesting()
        f = hud.frameForTesting
        expected = HUDPointerPlacement.origin(pointer: d, size: f.size, scale: ringScale,
                                             screens: oneScreen, fallback: 0)
        check("thinking-tracks-pointer-move",
              approx(f.origin.x, expected.x) && approx(f.origin.y, expected.y),
              "origin=\(f.origin) expect≈\(expected) ringScale=\(ringScale)")
        hud.setThinking(false)

        // 8c) On a second screen the pill goes there — it is NOT clamped back to NSScreen.main.
        hud.hide()
        Settings.hudUIScale = 1.0
        let second = NSRect(x: vf.maxX, y: vf.minY, width: vf.width, height: vf.height)
        let twoScreens = [HUDPointerPlacement.Screen(frame: vf, visible: vf),
                          HUDPointerPlacement.Screen(frame: second, visible: second)]
        hud.screensProviderForTesting = { twoScreens }
        hud.pointerProviderForTesting = { NSPoint(x: vf.maxX + 200, y: vf.maxY - 200) }
        hud.show()
        f = hud.frameForTesting
        check("pill-not-clamped-to-main-screen",
              f.minX >= second.minX - 1.5 && f.maxX <= second.maxX + 1.5
                  && f.minY >= second.minY - 1.5 && f.maxY <= second.maxY + 1.5,
              "frame=\(f) expect inside second visible=\(second)")

        // 8e) The follow timer's lifecycle: exactly one, 30 Hz, while a following mode OR a plain
        //     (trailing) toast is shown; stopped for a held toast (clickable or answer()).
        hud.hide()
        hud.screensProviderForTesting = { oneScreen }
        hud.pointerProviderForTesting = { NSPoint(x: vf.minX + 300, y: vf.maxY - 300) }
        hud.setTakeActive(false)
        hud.show()
        let activeAfterShow = hud.followTimerIsActiveForTesting
        let interval = hud.followTimerIntervalForTesting
        var lifecycleOK = activeAfterShow
            && (interval.map { abs($0 - 1.0 / 30) <= 1e-6 } ?? false)
        hud.show()
        lifecycleOK = lifecycleOK && hud.followTimerIsActiveForTesting
        hud.hide()
        lifecycleOK = lifecycleOK && !hud.followTimerIsActiveForTesting
        hud.setThinking(true)
        lifecycleOK = lifecycleOK && hud.followTimerIsActiveForTesting
        hud.setThinking(false)
        hud.toast("probe", duration: 10)
        lifecycleOK = lifecycleOK && hud.followTimerIsActiveForTesting
        hud.toast("probe", duration: 10, action: {})
        lifecycleOK = lifecycleOK && !hud.followTimerIsActiveForTesting
        hud.answer("probe")
        lifecycleOK = lifecycleOK && !hud.followTimerIsActiveForTesting
        check("pill-follow-timer-lifecycle", lifecycleOK,
              "show=\(activeAfterShow) interval=\(String(describing: interval)) final=\(hud.followTimerIsActiveForTesting)")
        hud.hide()

        // 8f) The 30 Hz loop moves the pill with NO manual tick: change the provider, pump the runloop.
        hud.hide()
        hud.screensProviderForTesting = { oneScreen }
        Settings.hudUIScale = 1.0
        let pa = NSPoint(x: vf.minX + 200, y: vf.maxY - 200)
        let pb = NSPoint(x: pa.x + 100, y: pa.y - 100)
        hud.pointerProviderForTesting = { pa }
        hud.show()
        f = hud.frameForTesting
        let targetA = HUDPointerPlacement.origin(pointer: pa, size: f.size, scale: 1.0,
                                                 screens: oneScreen, fallback: 0)
        let startsAtA = approx(f.origin.x, targetA.x) && approx(f.origin.y, targetA.y)
        hud.pointerProviderForTesting = { pb }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        f = hud.frameForTesting
        let targetB = HUDPointerPlacement.origin(pointer: pb, size: f.size, scale: 1.0,
                                                 screens: oneScreen, fallback: 0)
        let endsAtB = approx(f.origin.x, targetB.x) && approx(f.origin.y, targetB.y)
        let targetsDiffer = abs(targetB.x - targetA.x) >= 50 && abs(targetB.y - targetA.y) >= 50
        let leftA = !(approx(f.origin.x, targetA.x) && approx(f.origin.y, targetA.y))
        check("pill-follows-without-manual-tick", startsAtA && endsAtB && targetsDiffer && leftA,
              "start=\(startsAtA) atA=\(targetA) end=\(f.origin) atB=\(targetB) differs=\(targetsDiffer)")

        hud.hide()
        hud.pointerProviderForTesting = nil
        hud.screensProviderForTesting = nil
    }

    private static func probeToastFollow(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        // 9) VDCURB2: every toast is placed once beside the pointer; a plain toast trails and fades;
        //    a clickable/answer toast holds still and dismisses on a click.
        hud.setTakeActive(false)
        hud.hide()
        Settings.hudUIScale = 1.0
        let oneScreen = [HUDPointerPlacement.Screen(frame: vf, visible: vf)]
        hud.screensProviderForTesting = { oneScreen }

        let P0 = NSPoint(x: vf.minX + 200, y: vf.maxY - 200)
        let A = NSPoint(x: vf.minX + 500, y: vf.maxY - 300)
        let B = NSPoint(x: vf.minX + 900, y: vf.maxY - 600)

        // 9a) plain-toast sequence: placed at A (not the pill's P0), trails toward B, then reaches B.
        hud.pointerProviderForTesting = { P0 }
        hud.show()
        hud.pointerProviderForTesting = { A }
        hud.toast("probe", duration: 10)
        let placedToast = hud.frameForTesting
        let placedAtA = HUDPointerPlacement.origin(pointer: A, size: placedToast.size, scale: 1.0,
                                                   screens: oneScreen, fallback: 0)
        check("plain-toast-placed-at-pointer",
              approx(placedToast.minX, placedAtA.x) && approx(placedToast.minY, placedAtA.y),
              "origin=\(placedToast.origin) expect≈\(placedAtA) (beside pointer A, not the pill's P0)")
        hud.pointerProviderForTesting = { B }
        hud.followTickForTesting()
        let trailedToast = hud.frameForTesting
        let placementForB = HUDPointerPlacement.origin(pointer: B, size: placedToast.size, scale: 1.0,
                                                       screens: oneScreen, fallback: 0)
        let trailStepExpect = HUDPointerPlacement.trailStep(current: placedToast.origin, target: placementForB)
        check("plain-toast-trails-pointer",
              approx(trailedToast.minX, trailStepExpect.x) && approx(trailedToast.minY, trailStepExpect.y)
                  && (abs(trailedToast.minX - placementForB.x) > 20 || abs(trailedToast.minY - placementForB.y) > 20),
              "origin=\(trailedToast.origin) expect≈\(trailStepExpect) and still >20pt from \(placementForB)")
        let reachStart = Date()
        let reachDeadline = Date(timeIntervalSinceNow: 5)
        var converged = false
        while Date() < reachDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            let f = hud.frameForTesting
            if abs(f.minX - placementForB.x) <= 0.5 && abs(f.minY - placementForB.y) <= 0.5 { converged = true; break }
        }
        let reachElapsed = Date().timeIntervalSince(reachStart)
        let reachedToast = hud.frameForTesting
        check("plain-toast-reaches-pointer",
              converged && approx(reachedToast.minX, placementForB.x) && approx(reachedToast.minY, placementForB.y),
              "origin=\(reachedToast.origin) expect≈\(placementForB) converged=\(converged) elapsed=\(String(format: "%.2f", reachElapsed))s")
        check("plain-toast-size-stable-while-trailing",
              approx(reachedToast.width, placedToast.width) && approx(reachedToast.height, placedToast.height),
              "placedSize=\(placedToast.size) reachedSize=\(reachedToast.size)")
        hud.hide()

        // 9a2) small-gap plain toast: the pointer moves only 4 points from A, so the toast must still
        // arrive even though a window origin rounds on whole points (the trailMinStep rule makes this work).
        hud.pointerProviderForTesting = { P0 }
        hud.show()
        hud.pointerProviderForTesting = { A }
        hud.toast("probe", duration: 10)
        let nearA = NSPoint(x: A.x + 4, y: A.y - 4)
        hud.pointerProviderForTesting = { nearA }
        let nearPlacement = HUDPointerPlacement.origin(pointer: nearA, size: hud.frameForTesting.size, scale: 1.0,
                                                       screens: oneScreen, fallback: 0)
        let smallStart = Date()
        let smallDeadline = Date(timeIntervalSinceNow: 3)
        var smallConverged = false
        while Date() < smallDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            let f = hud.frameForTesting
            if abs(f.minX - nearPlacement.x) <= 0.5 && abs(f.minY - nearPlacement.y) <= 0.5 { smallConverged = true; break }
        }
        let smallElapsed = Date().timeIntervalSince(smallStart)
        let smallToast = hud.frameForTesting
        check("plain-toast-small-gap-arrives",
              smallConverged && approx(smallToast.minX, nearPlacement.x) && approx(smallToast.minY, nearPlacement.y),
              "origin=\(smallToast.origin) expect≈\(nearPlacement) converged=\(smallConverged) elapsed=\(String(format: "%.2f", smallElapsed))s")
        hud.hide()

        // 9b) held-toast placement: clickable at 0.8, then answer() at 1.25 (full toast).
        Settings.hudUIScale = 1.0
        hud.pointerProviderForTesting = { P0 }
        hud.show()
        hud.pointerProviderForTesting = { A }
        Settings.hudUIScale = 0.8
        hud.toast("probe", duration: 10, action: {})
        let clickToast = hud.frameForTesting
        let clickAtA = HUDPointerPlacement.origin(pointer: A, size: clickToast.size, scale: 0.8,
                                                  screens: oneScreen, fallback: 0)
        let clickPlacedOK = approx(clickToast.minX, clickAtA.x) && approx(clickToast.minY, clickAtA.y)

        hud.hide()
        Settings.hudUIScale = 1.0
        hud.pointerProviderForTesting = { P0 }
        hud.show()
        hud.pointerProviderForTesting = { A }
        Settings.hudUIScale = 1.25
        hud.answer("probe answer")
        let answerToast = hud.frameForTesting
        let answerAtA = HUDPointerPlacement.origin(pointer: A, size: answerToast.size, scale: 1.25,
                                                   screens: oneScreen, fallback: 0)
        let answerPlacedOK = approx(answerToast.minX, answerAtA.x) && approx(answerToast.minY, answerAtA.y)
        check("held-toast-placed-at-pointer", clickPlacedOK && answerPlacedOK,
              "click=\(clickToast.origin) expect≈\(clickAtA); answer=\(answerToast.origin) expect≈\(answerAtA) answerSize=\(answerToast.size) clickSize=\(clickToast.size) vf=\(vf)")
        Settings.hudUIScale = 1.0
        hud.hide()

        // 9c) held toasts do not follow: clickable and answer stay put, and the follow timer is off.
        var heldStillOK = true
        hud.pointerProviderForTesting = { A }
        hud.toast("probe", duration: 10, action: {})
        let heldClickBefore = hud.frameForTesting
        hud.pointerProviderForTesting = { B }
        hud.followTickForTesting()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        let heldClickAfter = hud.frameForTesting
        heldStillOK = frameEq(heldClickAfter, heldClickBefore) && !hud.followTimerIsActiveForTesting

        hud.hide()
        hud.pointerProviderForTesting = { A }
        hud.answer("probe answer")
        let heldAnswerBefore = hud.frameForTesting
        hud.pointerProviderForTesting = { B }
        hud.followTickForTesting()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        let heldAnswerAfter = hud.frameForTesting
        heldStillOK = heldStillOK && frameEq(heldAnswerAfter, heldAnswerBefore) && !hud.followTimerIsActiveForTesting
        check("held-toast-does-not-follow-pointer", heldStillOK,
              "click before=\(heldClickBefore.origin) after=\(heldClickAfter.origin); answer before=\(heldAnswerBefore.origin) after=\(heldAnswerAfter.origin)")
        hud.hide()

        // 9d) a plain toast fades over its last 0.3 s; a held toast never fades.
        hud.pointerProviderForTesting = { A }
        hud.toast("probe", duration: 0.6)
        let fadeAlphaStart = hud.panelAlphaForTesting
        let fadeScheduled = hud.toastFadeScheduledForTesting
        let fadeStartOK = approx(fadeAlphaStart, 1, tol: 0.01) && fadeScheduled
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        let fadeAlphaMid = hud.panelAlphaForTesting
        let fadeMidOK = fadeAlphaMid < 0.95
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        let fadeGoneOK = !hud.panelVisibleForTesting && approx(hud.panelAlphaForTesting, 1, tol: 0.01)
        check("plain-toast-fades-before-dismiss", fadeStartOK && fadeMidOK && fadeGoneOK,
              "start=\(fadeAlphaStart) scheduled=\(fadeScheduled) mid=\(fadeAlphaMid) visible=\(hud.panelVisibleForTesting) finalAlpha=\(hud.panelAlphaForTesting)")

        hud.hide()
        hud.pointerProviderForTesting = { A }
        hud.toast("probe", duration: 0.6, action: {})
        let heldFadeScheduled = hud.toastFadeScheduledForTesting
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        let heldFadeAlpha = hud.panelAlphaForTesting
        check("held-toast-does-not-fade", !heldFadeScheduled && approx(heldFadeAlpha, 1, tol: 0.01),
              "scheduled=\(heldFadeScheduled) alpha=\(heldFadeAlpha)")
        hud.hide()

        // 9e) answer() dismisses on a click; a clickable toast's action runs once, first, then dismisses.
        hud.pointerProviderForTesting = { A }
        hud.answer("probe answer")
        let answerVisibleBefore = hud.panelVisibleForTesting
        hud.simulateToastClickForTesting()
        let answerGoneAfter = !hud.panelVisibleForTesting
        check("answer-click-dismisses", answerVisibleBefore && answerGoneAfter,
              "visible before=\(answerVisibleBefore) after=\(hud.panelVisibleForTesting)")

        hud.hide()
        hud.pointerProviderForTesting = { A }
        var ran: [String] = []
        hud.toast("probe", duration: 10, action: { ran.append(hud.panelVisibleForTesting ? "visible" : "hidden") })
        hud.simulateToastClickForTesting()
        hud.simulateToastClickForTesting()
        let ranOnce = ran == ["visible"]
        let clickGoneAfter = !hud.panelVisibleForTesting
        check("clickable-toast-click-runs-action-once-first", ranOnce && clickGoneAfter,
              "ran=\(ran) visible=\(hud.panelVisibleForTesting)")
        hud.hide()

        // 9f) a toast on a second screen is placed (and clamped) there, for all three toast kinds.
        Settings.hudUIScale = 1.0
        let second = NSRect(x: vf.maxX, y: vf.minY, width: vf.width, height: vf.height)
        let twoScreens = [HUDPointerPlacement.Screen(frame: vf, visible: vf),
                          HUDPointerPlacement.Screen(frame: second, visible: second)]
        hud.screensProviderForTesting = { twoScreens }
        let secondPointer = NSPoint(x: second.maxX - 40, y: second.minY + 30)
        hud.pointerProviderForTesting = { secondPointer }

        hud.toast("probe", duration: 10)
        let ssPlain = hud.frameForTesting
        let ssPlainExpect = HUDPointerPlacement.origin(pointer: secondPointer, size: ssPlain.size,
                                                       scale: 1.0, screens: twoScreens, fallback: 0)
        let ssPlainOK = approx(ssPlain.minX, ssPlainExpect.x) && approx(ssPlain.minY, ssPlainExpect.y)
            && second.contains(NSRect(origin: ssPlain.origin, size: ssPlain.size))

        hud.toast("probe", duration: 10, action: {})
        let ssClick = hud.frameForTesting
        let ssClickExpect = HUDPointerPlacement.origin(pointer: secondPointer, size: ssClick.size,
                                                       scale: 1.0, screens: twoScreens, fallback: 0)
        let ssClickOK = approx(ssClick.minX, ssClickExpect.x) && approx(ssClick.minY, ssClickExpect.y)
            && second.contains(NSRect(origin: ssClick.origin, size: ssClick.size))

        hud.answer("probe answer")
        let ssAnswer = hud.frameForTesting
        let ssAnswerExpect = HUDPointerPlacement.origin(pointer: secondPointer, size: ssAnswer.size,
                                                        scale: 1.0, screens: twoScreens, fallback: 0)
        let ssAnswerOK = approx(ssAnswer.minX, ssAnswerExpect.x) && approx(ssAnswer.minY, ssAnswerExpect.y)
            && second.contains(NSRect(origin: ssAnswer.origin, size: ssAnswer.size))
        check("toast-on-second-screen-placed-there", ssPlainOK && ssClickOK && ssAnswerOK,
              "plain=\(ssPlain.origin) click=\(ssClick.origin) answer=\(ssAnswer.origin) expect inside \(second)")
        hud.hide()
        hud.screensProviderForTesting = { oneScreen }

        // 9g) a relayout while a toast is visible never recomputes its placement.
        hud.pointerProviderForTesting = { A }
        hud.toast("probe", duration: 10)
        let relayoutPlainBefore = hud.frameForTesting
        hud.pointerProviderForTesting = { B }
        hud.update(state: "recording", target: nil, text: "", locked: false)
        let relayoutPlainAfter = hud.frameForTesting
        let relayoutPlainOK = frameEq(relayoutPlainAfter, relayoutPlainBefore)

        hud.hide()
        hud.pointerProviderForTesting = { A }
        hud.toast("probe", duration: 10, action: {})
        let relayoutClickBefore = hud.frameForTesting
        hud.pointerProviderForTesting = { B }
        hud.update(state: "recording", target: nil, text: "", locked: false)
        let relayoutClickAfter = hud.frameForTesting
        let relayoutClickOK = frameEq(relayoutClickAfter, relayoutClickBefore)
        check("toast-relayout-keeps-origin", relayoutPlainOK && relayoutClickOK,
              "plain before=\(relayoutPlainBefore.origin) after=\(relayoutPlainAfter.origin); click before=\(relayoutClickBefore.origin) after=\(relayoutClickAfter.origin)")
        hud.hide()

        // cleanup: leave both providers nil, like every other probe.
        hud.hide()
        hud.pointerProviderForTesting = nil
        hud.screensProviderForTesting = nil
        Settings.hudUIScale = 1.0
    }

    private static func probeUISize(_ hud: HUDPanel, visibleFrame vf: NSRect) {
        // 10) The single UI size setting scales the ring, the pill toast, the answer toast, and the
        //     pointer-follow offset together.
        hud.setTakeActive(false)
        hud.hide()
        Settings.hudUIScale = 1.0
        let point = NSPoint(x: vf.minX + 400, y: vf.maxY - 200)
        let oneScreen = [HUDPointerPlacement.Screen(frame: vf, visible: vf)]
        hud.pointerProviderForTesting = { point }
        hud.screensProviderForTesting = { oneScreen }

        Settings.hudUIScale = 1.6
        hud.setThinking(true)
        var bigRing = hud.frameForTesting
        hud.setThinking(false)
        Settings.hudUIScale = 0.7
        hud.setThinking(true)
        var smallRing = hud.frameForTesting
        hud.setThinking(false)
        check("ui-size-scales-ring",
              approx(bigRing.width, 320) && approx(bigRing.height, 208)
                  && approx(smallRing.width, 140) && approx(smallRing.height, 91),
              "1.6=\(bigRing.size) expect≈(320, 208); 0.7=\(smallRing.size) expect≈(140, 91)")

        Settings.hudUIScale = 1.0
        hud.toast("probe", duration: 10)
        let baseToast = hud.frameForTesting
        hud.hide()
        Settings.hudUIScale = 1.6
        hud.toast("probe", duration: 10)
        let bigToast = hud.frameForTesting
        check("ui-size-scales-pill-toast",
              bigToast.width >= baseToast.width * 1.5 && bigToast.height >= baseToast.height * 1.5,
              "1.0=\(baseToast.size) 1.6=\(bigToast.size) expect 1.6 >= 1.5x both")
        hud.hide()

        Settings.hudUIScale = 0.7
        hud.answer("probe answer")
        let smallAnswer = hud.frameForTesting
        hud.hide()
        Settings.hudUIScale = 1.0
        hud.answer("probe answer")
        let baseAnswer = hud.frameForTesting
        hud.hide()
        Settings.hudUIScale = 1.6
        hud.answer("probe answer")
        let bigAnswer = hud.frameForTesting
        check("ui-size-scales-answer-toast",
              smallAnswer.width < baseAnswer.width && bigAnswer.width >= baseAnswer.width,
              "0.7=\(smallAnswer.width) 1.0=\(baseAnswer.width) 1.6=\(bigAnswer.width)")
        hud.hide()

        Settings.hudUIScale = 1.6
        hud.update(state: "Listening…", target: "probe", text: "", locked: false)
        hud.show()
        let pill = hud.frameForTesting
        let expected = HUDPointerPlacement.origin(pointer: point, size: pill.size, scale: 1.6,
                                                  screens: oneScreen, fallback: 0)
        check("ui-size-pill-offset-uses-the-setting",
              approx(pill.origin.x, expected.x) && approx(pill.origin.y, expected.y),
              "origin=\(pill.origin) expect≈\(expected) (scale 1.6)")

        hud.hide()
        hud.pointerProviderForTesting = nil
        hud.screensProviderForTesting = nil
        Settings.hudUIScale = 1.0
    }
}
