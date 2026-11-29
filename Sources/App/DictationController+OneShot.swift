import Cocoa
import ApplicationServices

extension DictationController {
    // MARK: one-shot flow arbiter

    /// The single source of truth for "a mutually-exclusive one-shot flow is already running." Every
    /// one-shot entry asks this before starting. Reads `oneShot.isBusy` (which spans any one-shot mode's
    /// whole cycle, including its level-pick window) plus the Family-1 A/B picker, which stays bespoke on
    /// the coordinator (the transient picker counts as busy — a dictation is then mid-review). Adding a
    /// one-shot mode means adding its in-flight state to the registry's latch, not editing this predicate.
    /// VDASK-3: a card, a review in flight (`.reviewing`) and a question being asked (`.asking`) all count.
    var oneShotBusy: Bool {
        oneShot.isBusy || pendingPick != nil || hotkey.abPickerActive || hotkey.askCardActive
            || state == .reviewing || state == .asking
    }

    /// Reject a one-shot entry when another flow owns the stage (log + return true). The caller then
    /// returns, so two one-shot flows never overlap.
    func rejectOneShotIfBusy(_ label: String) -> Bool {   // internal: OneShotContext seam
        guard oneShotBusy else { return false }
        Log.write("\(label): a one-shot flow is already active — ignoring")
        return true
    }

    /// Shared "the LLM pass failed, leave the selected text untouched" routing for selection-input
    /// transforms (Cleanup-selection and email-selection). `.ok` is handled by the caller (payload + landing
    /// differ per mode); the three failure cases collapse to a logged reason + a mode-nouned toast, gated
    /// by `CleanupLogic.landing(for:)`. Search and the inline cleanup switch keep bespoke fallbacks because
    /// their failure ACTION differs (answer-surface toast / paste-raw), so routing them here would be false
    /// unification.
    private func failInPlace(_ result: CleanupClient.Result, uiNoun: String, logNoun: String,
                             timeoutDetail: LocalStreamTimeoutDetail?) {
        guard CleanupLogic.landing(for: result) == .rawFallback else { return }  // .ok: caller lands it
        guard let failure = TextTransformClient.safeFailure(for: result) else { return }
        guard let presentation = TextTransformClient.safeFailurePresentation(for: result, timeoutDetail: timeoutDetail) else { return }
        Log.write("\(logNoun) fallback classification=\(failure.logToken) — text untouched")
        hud.toast(
            "⚠️ \(uiNoun): \(presentation.userMessage) — text left as-is. Retry under Models on the Hotkeys tab.")
    }

    /// Land a successful selection-transform result through the focus fallback. The shared notes delivery
    /// helper has already attempted any snapshotted note target before this method runs. When the Notes web
    /// island is currently key, use its bridge because AX paste synthesis into a WKWebView is unreliable.
    private func landSelectionTransform(
        _ text: String,
        foreignTarget: DictationTarget?,
        lateRecovery: Bool,
        preferCapturedForeignTarget: Bool = false,
        settled: @escaping () -> Void,
        completion: @escaping (TargetResolver.CapturedTargetLandingOutcome) -> Void
    ) {
        if !lateRecovery, !preferCapturedForeignTarget, callbacks.notesWindowIsKey(),
           notesDelivery.insertIntoActiveNote(text) == .delivered {
            Log.write("selection-transform landed via sticky-note bridge (\(text.count) chars)")
            completion(.landed)
            settled()
            return
        }
        if let foreignTarget = foreignTarget {
            if let fake = askSeams.capturedTargetPaste {
                fake(text, foreignTarget, settled, completion)
                return
            }
            if lateRecovery {
                TargetResolver.pasteIntoCapturedTargetWithoutActivation(
                    text, target: foreignTarget, settled: settled, completion: completion)
            } else {
                TargetResolver.pasteIntoCapturedTarget(
                    text, target: foreignTarget, settled: settled, completion: completion)
            }
        } else {
            if lateRecovery {
                TargetResolver.copyToClipboard(text)
                completion(.clipboardOnly(.destinationUnverifiable))
                settled()
            } else {
                completion(TargetResolver.pasteIntoFocus(text, onComplete: settled)
                    ? .landed : .clipboardOnly(.eventDispatchFailed))
            }
        }
    }

    /// The shared "land a one-shot selection-transform RESULT" path for the in-place transform modes
    /// (Option+P Cleanup-selection, Option+M email). On success: paste the transformed text back over
    /// the selection, record provenance to History, and — for undo-wired modes (email) — register the
    /// raw word-vomit as the tier-1 smart-undo source. On any failure: leave the text untouched via
    /// `failInPlace`. `levelLabel` only tunes the success log line (Cleanup-selection logs its picked
    /// level; email has none). Search and the inline cleanup switch in `deliver` deliberately do NOT
    /// route here — their landing surfaces and failure actions differ, so unifying would be false
    /// unification (see `failInPlace`).
    func landInPlaceTransform(_ result: CleanupClient.Result, input: String, mode: HistoryMode,
                                      level: Int?, wireUndo: Bool, uiNoun: String, logNoun: String,
                                      levelLabel: String?, inputSource: NotesBullseyeLogic.InputSource,
                                      noteTarget: NotesDictationTarget?,
                                      foreignTarget: DictationTarget?, historyID: UUID?,
                                      lateRecovery: Bool = false) {
        landInPlaceTransform(result, input: input, mode: mode, level: level, wireUndo: wireUndo,
                             uiNoun: uiNoun, logNoun: logNoun, levelLabel: levelLabel,
                             inputSource: inputSource, noteTarget: noteTarget,
                             foreignTarget: foreignTarget, preferCapturedForeignTarget: false,
                             lateRecovery: lateRecovery, historyID: historyID)
    }

    /// VDASK-7 repair: the Option+P ask path can require its captured foreign destination even if Notes
    /// became key during the review/cards. The ordinary in-place routes keep the legacy active-note bridge.
    func landInPlaceTransform(_ result: CleanupClient.Result, input: String, mode: HistoryMode,
                                      level: Int?, wireUndo: Bool, uiNoun: String, logNoun: String,
                                      levelLabel: String?, inputSource: NotesBullseyeLogic.InputSource,
                                      noteTarget: NotesDictationTarget?,
                                      foreignTarget: DictationTarget?, preferCapturedForeignTarget: Bool,
                                      lateRecovery: Bool, historyID: UUID?) {
        switch result {
        case .ok(let transformed):
            let levelSuffix = levelLabel.map { ", level=\($0)" } ?? ""
            Log.write("\(logNoun) paste-back attempt (\(input.count)->\(transformed.count) chars\(levelSuffix))")
            let recordHistory = {
                TranscriptionHistory.shared.record(
                    delivered: transformed, raw: input, cleaned: transformed,
                    mode: mode, level: level,
                    app: foreignTarget?.label ?? TargetResolver.captureFocused()?.label ?? "",
                    id: historyID ?? UUID())
            }

            // C1 / ADR 0016: this is the same stateful precedence helper raw / `?` delivery calls. A fresh
            // dictation with an in-place landing can route to the bullseye; selection input cannot.
            switch notesDelivery.routeNotesDelivery(
                delivered: transformed, mode: mode,
                landingKind: .inPlace, inputSource: inputSource, noteTarget: noteTarget,
                shouldInsertIntoNotes: false, startedInNotes: false, currentlyKey: false) {
            case .landed(let noteUndo):
                // Preserve the pre-C1 selection undo bookkeeping. Fresh dictation at a bullseye instead owns
                // the cross-focus note undo tier, exactly like raw / `?` delivery.
                let foreignUndo = inputSource == .selection && wireUndo
                    ? makePendingUndo(raw: input, delivered: transformed,
                                      revertable: true, canRevertInPlace: true)
                    : nil
                landDelivery(foreignUndo: foreignUndo,
                             noteUndo: inputSource == .dictation ? noteUndo : nil,
                             toast: nil, keepHUD: false)
                recordHistory()
                Log.write("\(logNoun) paste-back classification=landed")
                return
            case .parked(let toast, let refreshBullseye):
                if refreshBullseye { refreshBullseyeIndicator() }
                let foreignUndo = wireUndo
                    ? makePendingUndo(raw: input, delivered: transformed,
                                      revertable: true, canRevertInPlace: false)
                    : nil
                landDelivery(foreignUndo: foreignUndo, noteUndo: nil, toast: toast, keepHUD: false)
                recordHistory()
                Log.write("\(logNoun) paste-back classification=clipboard_parked")
                return
            case .notNotes:
                break
            }

            // The one-shot's own landing is the delivery in front of any held result: open until its paste check
            // and clipboard restore have finished (the registry's latch drops before this landing starts).
            let settle = beginDelivery()
            landSelectionTransform(transformed, foreignTarget: foreignTarget,
                                   lateRecovery: lateRecovery,
                                   preferCapturedForeignTarget: preferCapturedForeignTarget,
                                   settled: settle) {
                [weak self] outcome in
                guard let self = self else { return }
                if outcome.didLand {
                    if wireUndo {
                        self.pendingUndo = self.makePendingUndo(
                            raw: input, delivered: transformed,
                            revertable: true, canRevertInPlace: true)
                    }
                    self.notesDelivery.pendingNoteUndo = nil
                    recordHistory()
                    Log.write("\(logNoun) paste-back classification=landed")
                    self.hud.hide()
                } else {
                    Log.write("\(logNoun) paste-back classification=\(outcome.logToken) — original text unchanged")
                    self.hud.toast("📋 \(outcome.userMessage). Original text left unchanged.")
                }
            }
        case .unavailable, .timedOut, .badOutput:
            switch CleanupLogic.inPlaceFailureLanding(for: inputSource) {
            case .leaveExistingText:
                failInPlace(result, uiNoun: uiNoun, logNoun: logNoun,
                            timeoutDetail: oneShot.inFlightTimeoutDetail)
            case .deliverRawTranscript:
                let failure = TextTransformClient.safeFailure(for: result)!
                let presentation = TextTransformClient.safeFailurePresentation(for: result, timeoutDetail: oneShot.inFlightTimeoutDetail)!
                Log.write("\(logNoun) fallback classification=\(failure.logToken) — raw")
                hud.toast(
                    "⚠️ \(uiNoun): \(presentation.userMessage) — pasted raw. Retry under Models on the Hotkeys tab.")
                finalize(
                    delivered: input, raw: input, cleaned: nil, mode: .raw,
                    historyID: historyID ?? UUID(), keepHUD: true,
                    lateRecovery: lateRecovery)
            }
        }
    }
}

/// The coordinator's conformance to the one-shot decompose seam (`OneShotContext`, ADR 0010). The single
/// client is the `OneShotRegistry` engine, which drives all Family-2 modes through only these capabilities;
/// the recording state machine and Family-1 stay bespoke on the class above. Most requirements are met by
/// class members directly (`hud` / `note` / `landInPlaceTransform` / the stored `onOpenSearchResultNote`);
/// the projections below are the ones the extension adds.
extension DictationController: OneShotContext {
    /// The recording-state description, for a flow's entry log line only (keeps the pre-extraction
    /// diagnostic verbatim without leaking the state machine itself).
    var stateLabel: String { String(describing: state) }

    /// The BT5 cancellation generation. Esc bumps it so one-shot completions can drop stale work.
    var currentTakeGeneration: Int { takeGeneration }

    /// The level-picker armed flag, backed by the hotkey tap (which reads it to route level-nav keys).
    var levelPickerActive: Bool {
        get { hotkey.levelPickerActive }
        set { hotkey.levelPickerActive = newValue }
    }

    /// The dual-mode discriminator the transcript-acting flows branch on: the recording machine is
    /// capturing AND the VAD flag fired (real speech this take). Reads the private state + `audio`.
    var takeHasSpeech: Bool { (state == .recording || state == .locked) && audio.detectedSpeech }

    /// Return the recording state machine to idle and clear the take's shared target/tint state once a
    /// finalized transcript has been consumed (the take went `.finishing` in
    /// `finalizeTakeAndTranscribe`). The state-only scope leaves audio/activity/HUD ownership with the
    /// one-shot caller while making the trailing right-Option release a no-op.
    func markTakeConsumed() { teardownTake(.stateOnly) }

    /// The current dictation target's app label (empty when none), for the Search answer's History
    /// provenance - the coordinator owns `target`, the non-destructive Search landing only records it.
    var targetLabel: String { target?.label ?? "" }

    /// BT4 (replace highlight): the Option+P pick shows the four-color highlight on the KEY window's active
    /// note. The resolve + tint + note-id return now live on `notesDelivery` (ADR 0012); this projection just
    /// forwards so the `OneShotContext` contract (the registry's client) is unchanged.
    func showReplaceHighlight(level: String) -> String? { notesDelivery.showReplaceHighlight(level: level) }

    /// BT4: recolor the Option+P replace highlight as the pick moves (Cleanup / Tighten / Summarize).
    func updateReplaceHighlight(noteId: String, level: String) {
        notesDelivery.updateReplaceHighlight(noteId: noteId, level: level)
    }

    /// BT4: clear the Option+P replace highlight (the pick was canceled or committed).
    func clearReplaceHighlight(noteId: String) { notesDelivery.clearReplaceHighlight(noteId: noteId) }

    /// refine2 BUG 2: the ONE authoritative note-selection target for the current gesture — the target the
    /// coordinator captured at take-START (`beginRecording` -> `captureNoteTargetForTake`), whose JS snapshot
    /// range is still the live selection. The one-shot selection-transform flow reuses it instead of
    /// re-snapshotting the (by-then collapsed) live selection, so the transform lands BY NOTE ID and REPLACES the
    /// original range. nil when the take did not start in a note (a foreign-app pick). Forwards to `notesDelivery`.
    func authoritativeNoteTargetForGesture() -> NotesDictationTarget? {
        notesDelivery.noteTarget
    }

    /// Foreign-app twin of the note snapshot above. Retained by the retry landing closure so confirming
    /// from Settings restores the original app/field instead of writing into the Settings window.
    func authoritativeForeignTargetForGesture() -> DictationTarget? { target }
}
