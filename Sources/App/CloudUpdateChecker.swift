import Cocoa

struct CloudPresetChange: Equatable {
    var route: LLMRouteID
    var fromModelID: String
    var toModelID: String
    var reason: LLMAutoUpdateReason
}

struct CloudUpdateCheckResult: Equatable {
    var checkedAt: String
    var claudeVersion: String?
    var aliasResolutions: [String: ModelFreshnessResolution]
    var codexVendoredVersion: String?
    var codexPinnedVersion: String
    var changes: [CloudPresetChange]
    var failures: [String]
    var claudeAvailability: LLMProviderAvailabilityState
}

final class CloudUpdateRuntimeState {
    static let shared = CloudUpdateRuntimeState()
    static let didChange = Notification.Name("VDCloudUpdateRuntimeDidChange")
    static let checkRequested = Notification.Name("VDCloudUpdateCheckRequested")

    private let lock = NSLock()
    private var storedLatest: CloudUpdateCheckResult?

    var latest: CloudUpdateCheckResult? {
        lock.lock()
        defer { lock.unlock() }
        return storedLatest
    }

    func publish(_ result: CloudUpdateCheckResult) {
        lock.lock()
        storedLatest = result
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

enum CloudUpdateSurface {
    // The preset line's badge and row moved to `StaffPicks` (D11): every built-in default reads "STAFF PICK",
    // and ratification stays internal.

    static func lastCheckedText(cache: ModelFreshnessCache?) -> String {
        "Cloud presets: last checked \(cache?.checkedAt ?? "never")"
    }

    static func toastLines(for result: CloudUpdateCheckResult) -> [String] {
        guard requiresFullToast(result) else { return ["Cloud presets up to date"] }
        let changes = result.changes.sorted { $0.route.rawValue < $1.route.rawValue }.map { change in
            "\(routeName(change.route)) -> \(change.toModelID) \(StaffPicks.newStaffPickSuffix)"
        }
        return changes + result.failures
    }

    static func requiresFullToast(_ result: CloudUpdateCheckResult) -> Bool {
        !result.changes.isEmpty || !result.failures.isEmpty
    }

    static func providerLiveStatus(_ provider: LLMProvider,
                                   latest: CloudUpdateCheckResult?,
                                   cache: ModelFreshnessCache?,
                                   codexOutcome: CodexUpdateOutcomeRecord? = nil,
                                   codexAvailability: LLMProviderAvailabilityState = .disconnected)
        -> String? {
        switch provider {
        case .local:
            return nil
        case .claude:
            let resolutions = latest?.aliasResolutions ?? cache?.resolutions ?? [:]
            let resolved = ModelFreshnessProbe.aliases.compactMap { alias -> String? in
                guard let value = resolutions[alias], value.state == .resolved,
                      let modelID = value.modelID else { return nil }
                return "\(alias) -> \(modelID)"
            }
            if !resolved.isEmpty {
                let prefix = latest?.claudeVersion.map { "Live \($0):" } ?? "Last probe:"
                return "\(prefix) \(resolved.joined(separator: ", "))"
            }
            if latest != nil || cache != nil { return "Live: alias probe failed" }
            return "Live: not checked"
        case .codex:
            if codexOutcome?.state == .compatibilityQuarantinePending {
                return "Live: compatibility quarantine pending"
            }
            if codexOutcome?.state == .compatibilityQuarantineFailed {
                return "Live: compatibility quarantine failed"
            }
            guard let latest = latest else { return "Live: not checked" }
            guard let vendored = latest.codexVendoredVersion else {
                return "Live: vendored CLI unavailable"
            }
            let compatible: Bool
            switch codexAvailability {
            case .available:
                compatible = true
            case .disconnected, .unavailable:
                compatible =
                    codexOutcome?.state == .compatibilityQuarantinePassed
                    || codexOutcome?.lastSuccessfulCatalogTime != nil
            }
            if vendored == latest.codexPinnedVersion {
                return compatible
                    ? "Live: compatible reviewed CLI"
                    : "Live: reviewed CLI; compatibility not established"
            }
            return compatible
                ? "Live: compatible newer CLI \(vendored)"
                : "Live: newer CLI awaiting compatibility quarantine"
        }
    }

    static func routeName(_ route: LLMRouteID) -> String {
        switch route {
        case .cleanupL1: return "cleanup L1"
        case .cleanupL2: return "cleanup L2"
        case .cleanupL3: return "cleanup L3"
        case .promptPrep: return "prompt prep"
        case .email: return "email"
        case .searchRetrieval: return "local search retrieval"
        case .searchLocalSynth: return "local search synthesis"
        case .searchGeminiSynth: return "Gemini search synthesis"
        case .custom(let id): return "custom \(id)"
        }
    }
}

enum CloudUpdateChecker {
    private static let versionTimeout: TimeInterval = 5
    private static let versionCaptureLimit = 65_536

    static func run(settings: ModelsPowerSettingsStore = Settings.modelsPower,
                    claudeSource: ModelCatalogSource = ClaudeModelCatalogSource())
        -> CloudUpdateCheckResult {
        let checkedAt = ModelFreshnessProbe.checkedAtString(Date())
        var failures: [String] = []
        func fail(_ message: String) {
            if !failures.contains(message) { failures.append(message) }
        }

        let claudeBinary = CloudCleanupClient.resolveBinary()
        let claudeConnection = LLMProviderDetection.observeClaude(binary: claudeBinary).state
        let claudeVersion = claudeBinary.flatMap { version(executable: $0) }
        if claudeBinary == nil { fail("Claude: CLI unavailable") }
        switch claudeConnection {
        case .available:
            break
        case .disconnected:
            fail("Claude: signed out")
        case .unavailable(let reason):
            fail("Claude: \(reason)")
        }
        if claudeBinary != nil && claudeVersion == nil { fail("Claude: CLI version check failed") }

        let routes = settings.routeIDs().compactMap { route -> PresetUpdateRoute? in
            guard let bundle = settings.rememberedBundle(for: .claude, route: route) else { return nil }
            return PresetUpdateRoute(route: route, bundle: bundle)
        }
        var cache: ModelFreshnessCache
        do {
            cache = try ModelFreshnessProbe.probeAliases(at: Date(), binary: claudeBinary)
        } catch {
            let failed = Dictionary(uniqueKeysWithValues: ModelFreshnessProbe.aliases.map {
                ($0, ModelFreshnessResolution.failed("cache-write"))
            })
            cache = ModelFreshnessCache(checkedAt: checkedAt, resolutions: failed)
            fail("Claude: freshness results could not be saved")
        }

        let aliasFailures = ModelFreshnessProbe.aliases.filter {
            cache.resolutions[$0]?.state != .resolved
        }
        for alias in aliasFailures {
            let kind = cache.resolutions[alias]?.failureKind ?? "no-result"
            fail("Claude \(alias): live probe failed (\(kind))")
        }
        let claudeAvailability = LLMProviderDetection.claudeState(
            connectionState: claudeConnection,
            versionResolved: claudeVersion != nil,
            aliasProbeFailed: !aliasFailures.isEmpty)

        // ADR 0014 retirement detection for Claude: the catalog, not the alias probe.
        let refreshed = claudeSource.discover(checkedAt: checkedAt)
        let migration: [LLMRouteID: ModelMigrationAction]
        if !refreshed.isStale, refreshed.diagnostic == .current, let catalog = refreshed.catalog {
            migration = migrationActions(
                routes: routes, catalog: catalog, source: claudeSource)
        } else {
            migration = [:]
            fail("Claude: model catalog unavailable (\(refreshed.diagnostic.rawValue))")
        }

        let decisions = PresetUpdatePolicy.decide(
            routes: routes, checkedAt: checkedAt, migration: migration)
        var changes: [CloudPresetChange] = []
        for decision in decisions {
            switch decision.disposition {
            case .swapped(let reason):
                switch applyIfUnchanged(decision, settings: settings) {
                case .applied:
                    changes.append(CloudPresetChange(
                        route: decision.route,
                        fromModelID: decision.originalBundle.modelID,
                        toModelID: decision.resultingBundle.modelID,
                        reason: reason))
                case .changed:
                    fail("\(CloudUpdateSurface.routeName(decision.route)): settings changed during check - update not applied")
                case .failed:
                    fail("\(CloudUpdateSurface.routeName(decision.route)): auto-update could not be saved")
                }
            case .held(let reason):
                fail("\(CloudUpdateSurface.routeName(decision.route)): \(decision.originalBundle.modelID) not judged by the Claude catalog (\(reason.rawValue))")
            case .unchanged, .catalogUnavailable, .codexDetectOnly:
                break
            }
        }
        do { try ModelFreshnessProbe.save(cache) }
        catch { fail("Cloud presets: final check results could not be saved") }

        let codexPinned = CodexIsolationFoundation.pinnedCLIVersion
        let codexVendored = FileManager.default.isExecutableFile(
            atPath: CodexIsolationFoundation.codexBinary)
            ? version(executable: CodexIsolationFoundation.codexBinary) : nil
        if codexVendored == nil { fail("Codex: vendored CLI unavailable") }

        return CloudUpdateCheckResult(
            checkedAt: cache.checkedAt,
            claudeVersion: claudeVersion,
            aliasResolutions: Dictionary(uniqueKeysWithValues: ModelFreshnessProbe.aliases.compactMap {
                alias in cache.resolutions[alias].map { (alias, $0) }
            }),
            codexVendoredVersion: codexVendored,
            codexPinnedVersion: codexPinned,
            changes: changes,
            failures: failures,
            claudeAvailability: claudeAvailability)
    }

    private static func version(executable: String) -> String? {
        boundedVersion(executable: executable, timeout: versionTimeout)
    }

    private static func boundedVersion(executable: String, timeout: TimeInterval) -> String? {
        guard let run = CloudCleanupClient.runProcessForTest(
                executable: executable, arguments: ["--version"], timeout: timeout),
              !run.timedOut, !run.terminatedBySignal, run.exitCode == 0,
              CloudCleanupClient.processGroupExitWasClean(
                leaderReaped: run.leaderReaped,
                residualProcessGroup: run.residualProcessGroup),
              run.stdout.count <= versionCaptureLimit,
              run.stderr.count <= versionCaptureLimit else { return nil }
        let data = run.stdout + run.stderr
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

#if SELFTEST
    static func versionForTest(executable: String, timeout: TimeInterval) -> String? {
        boundedVersion(executable: executable, timeout: timeout)
    }
#endif

    /// Correlate the seam's index-keyed plan back onto routes. The planner is deliberately
    /// content-free and returns `inputIndex` as its only route correlation, so this is the one place
    /// the two orderings have to agree; it is a pure function precisely so a fixture can prove they do.
    static func migrationActions(routes: [PresetUpdateRoute],
                                 catalog: ModelCatalog,
                                 source: ModelCatalogSource) -> [LLMRouteID: ModelMigrationAction] {
        let claudeRoutes = routes.filter { $0.bundle.provider == .claude }
        let plan = source.plan(
            requests: claudeRoutes.map {
                ModelMigrationRequest(model: $0.bundle.modelID, effort: $0.bundle.effort)
            },
            catalog: catalog)
        var actions: [LLMRouteID: ModelMigrationAction] = [:]
        for decision in plan.decisions where claudeRoutes.indices.contains(decision.inputIndex) {
            actions[claudeRoutes[decision.inputIndex].route] = decision.action
        }
        return actions
    }

    private enum ApplyResult { case applied, changed, failed }

    /// UI settings mutations are main-thread gestures. Compare and write in one main-queue block so a
    /// long provider smoke can never overwrite a route that the user edited while the check was running.
    ///
    /// The `main.sync` below is deadlock-audited (2026-08-19), not merely guarded. `Thread.isMainThread` alone
    /// would NOT be enough: it defends against a hop from main, never against a hop from a context that main is
    /// itself blocked on, which is exactly how the 2026-08-18 retained-take deadlock closed. What makes this one
    /// safe is the CALLER. `CloudUpdateChecker.run` is the only production caller, it is dispatched on
    /// `DispatchQueue.global(qos: .utility)` (concurrent — nothing ever `sync`s onto it), and it reaches here
    /// from its own top-level loop holding no lock and no queue. Every `ModelsPowerSettingsStore` lock
    /// acquisition happens inside `body`, i.e. on main, and `mutate` already unlocks before posting `didChange`.
    /// Keep it that way: never call this from inside a `withLock` or `queue.sync` scope.
    /// See Projects/viddydictate/wiki/reference/retained-take-deadlock.md.
    private static func applyIfUnchanged(_ decision: PresetUpdateDecision,
                                         settings: ModelsPowerSettingsStore) -> ApplyResult {
        let body = { () -> ApplyResult in
            guard settings.rememberedBundle(for: .claude, route: decision.route)
                    == decision.originalBundle else { return .changed }
            do {
                try settings.setRememberedBundle(
                    decision.resultingBundle, for: .claude, route: decision.route)
                return .applied
            } catch {
                return .failed
            }
        }
        return Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)
    }
}
