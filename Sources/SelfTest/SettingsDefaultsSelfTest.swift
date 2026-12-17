import Foundation

/// Pure synthetic coverage for defaults whose fallback behavior must not overwrite stored preferences.
enum SettingsDefaultsSelfTest {
    static func run() -> Bool {
        print("=== ViddyDictate settings defaults and stored preferences - selftest ===")
        let reporter = SelfTestReporter()
        let expectedDefault = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
        let storedPreference = "/synthetic/custom-notes"

        reporter.record(
            "sticky notes default save directory is Documents",
            Settings.defaultStickyNotesSaveDirectory == expectedDefault
        )
        reporter.record(
            "missing sticky notes preference falls back to the default",
            Settings.resolvedStickyNotesSaveDirectory(storedPath: nil) == expectedDefault.path
        )
        reporter.record(
            "empty sticky notes preference falls back to the default",
            Settings.resolvedStickyNotesSaveDirectory(storedPath: "") == expectedDefault.path
        )
        reporter.record(
            "non-empty sticky notes preference is preserved",
            Settings.resolvedStickyNotesSaveDirectory(storedPath: storedPreference) == storedPreference
        )
        reporter.record(
            "recent dictation audio retention defaults on for future debugging",
            Settings.retainDictationAudio
        )
        reporter.record("screenshot tray folder defaults to automatic", Settings.screenshotTrayFolderPath == "")
        let originalTrayFolder = Settings.screenshotTrayFolderPath
        Settings.screenshotTrayFolderPath = "/synthetic/screenshots"
        reporter.record("screenshot tray custom folder persists", Settings.screenshotTrayFolderPath == "/synthetic/screenshots")
        Settings.screenshotTrayFolderPath = originalTrayFolder
        checkTrayPositionDefaults(reporter)
        checkLocalModelSettings(reporter)
        checkBundleIdentifierMigration(reporter)
        checkLiveViewCleanup(reporter)
        checkHUDSizeSetting(reporter)
        checkLaunchAgentIdentity(reporter)
        HUDPointerPlacementSelfTest.run(reporter)
        PasteTargetPlacementSelfTest.run(reporter)
        CaptureExclusionSelfTest.run(reporter)

        print("\n=== RESULT ===")
        print(reporter.summaryLine(prefix: "Settings defaults"))
        return reporter.passed
    }

    private static func checkTrayPositionDefaults(_ reporter: SelfTestReporter) {
        guard let appDomain = Bundle.main.bundleIdentifier else {
            reporter.record("tray position test requires an identifiable defaults domain", false)
            return
        }
        let keys = ["screenshotTrayHoverEnlarge", "screenshotTrayCustomPositions",
                    "screenshotTrayCustomDisplayUUID", "screenshotTrayCorner"]
        // Preserve raw persistent values, not decoded fallbacks or registration values.
        let stored = UserDefaults.standard.persistentDomain(forName: appDomain) ?? [:]
        defer {
            for key in keys {
                if let value = stored[key] { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        let domain = "test.viddydictate.selftest.tray-position." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }
        Settings.registerDefaults(defaults, migrate: false)
        reporter.record("registered hover default is off", !defaults.bool(forKey: "screenshotTrayHoverEnlarge"))
        for choice in [true, false] {
            defaults.set(choice, forKey: "screenshotTrayHoverEnlarge")
            defaults.set("custom", forKey: "screenshotTrayCorner")
            defaults.set(["version": 1], forKey: "screenshotTrayCustomPositions")
            defaults.set("saved-identity", forKey: "screenshotTrayCustomDisplayUUID")
            Settings.registerDefaults(defaults, migrate: false)
            Settings.resetToDefaults(defaults)
            reporter.record("registration and audio reset preserve tray preferences",
                defaults.bool(forKey: "screenshotTrayHoverEnlarge") == choice &&
                defaults.string(forKey: "screenshotTrayCorner") == "custom" &&
                defaults.string(forKey: "screenshotTrayCustomDisplayUUID") == "saved-identity" &&
                defaults.dictionary(forKey: "screenshotTrayCustomPositions")?["version"] as? Int == 1)
        }
        // Reset only after capturing the original raw tuple, even if it is unsupported.
        Settings.resetScreenshotTrayPosition()
        for choice in [true, false] {
            Settings.screenshotTrayHoverEnlarge = choice
            let id = UUID()
            reporter.record("validated custom commit", Settings.commitScreenshotTrayPosition(display: id, point: .init(u: 0.2, v: 0.8)))
            let saved = Settings.screenshotTrayCustomLocations
            reporter.record("failed drop leaves saved location", !Settings.commitScreenshotTrayPosition(display: nil, point: .init(u: 0, v: 0)) && Settings.screenshotTrayCustomLocations == saved)
            Settings.resetScreenshotTrayPosition()
            reporter.record("position reset clears only position", Settings.screenshotTrayCustomLocations.displays.isEmpty && Settings.screenshotTrayCorner == "lowerRight" && Settings.screenshotTrayHoverEnlarge == choice)
        }
    }

    private static func checkLocalModelSettings(_ reporter: SelfTestReporter) {
        print("--- local model defaults and persistence ---")
        let originalIdleSeconds = Settings.modelIdleUnloadSeconds
        let originalBudgetPosition = Settings.modelMemoryBudgetSliderPosition
        let originalPreferredBackend = Settings.preferredLocalBackend
        defer {
            Settings.modelIdleUnloadSeconds = originalIdleSeconds
            Settings.modelMemoryBudgetSliderPosition = originalBudgetPosition
            Settings.preferredLocalBackend = originalPreferredBackend
        }

        reporter.record("local model idle unload defaults to 600 seconds",
                        originalIdleSeconds == 600)
        reporter.record("local model memory budget slider defaults to position 54",
                        originalBudgetPosition == 54)
        // Automatic is "no explicit choice", not a stored LM Studio: with only Ollama installed, automatic
        // must follow it, which a registered default would silently prevent.
        Settings.preferredLocalBackend = nil
        reporter.record("preferred local app defaults to automatic (no explicit choice stored)",
                        Settings.preferredLocalBackend == nil)
        reporter.record("automatic with nothing installed resolves to LM Studio",
                        LocalBackendPreference.effective(explicit: Settings.preferredLocalBackend,
                                                         installed: []) == .lmStudio)

        Settings.modelIdleUnloadSeconds = 420
        Settings.modelMemoryBudgetSliderPosition = 73.5
        reporter.record("local model idle unload setting persists",
                        Settings.modelIdleUnloadSeconds == 420)
        reporter.record("local model memory budget slider position persists",
                        Settings.modelMemoryBudgetSliderPosition == 73.5)
        Settings.preferredLocalBackend = .ollama
        reporter.record("preferred local app setting persists",
                        Settings.preferredLocalBackend == .ollama)
        Settings.preferredLocalBackend = nil
        reporter.record("choosing automatic again clears the explicit choice",
                        Settings.preferredLocalBackend == nil)

        Settings.modelMemoryBudgetSliderPosition = -1
        reporter.record("local model memory budget slider clamps below zero",
                        Settings.modelMemoryBudgetSliderPosition == 0)
        Settings.modelMemoryBudgetSliderPosition = 101
        reporter.record("local model memory budget slider clamps above 100",
                        Settings.modelMemoryBudgetSliderPosition == 100)
    }

    private static func checkBundleIdentifierMigration(_ reporter: SelfTestReporter) {
        print("--- bundle identifier defaults migration ---")
        // Fixed names (not UUID) so repeated runs reuse one prefs domain instead of leaking an empty
        // plist per run; safe because the house rule runs one heavy suite at a time on this Mac.
        let legacyDomain = "test.viddydictate.selftest.settings-legacy"
        let currentDomain = "test.viddydictate.selftest.settings-current"
        let unrelatedDomain = "test.viddydictate.selftest.settings-unrelated"
        guard let defaults = UserDefaults(suiteName: currentDomain) else {
            reporter.record("synthetic defaults suite opens", false)
            return
        }
        // Clear every domain this site uses before first use so a crashed earlier run cannot leave
        // stale state (e.g. the one-time migration marker) that would turn a later run red.
        defaults.removePersistentDomain(forName: legacyDomain)
        defaults.removePersistentDomain(forName: currentDomain)
        defaults.removePersistentDomain(forName: unrelatedDomain)
        defer {
            defaults.removePersistentDomain(forName: legacyDomain)
            defaults.removePersistentDomain(forName: currentDomain)
            defaults.removePersistentDomain(forName: unrelatedDomain)
        }

        defaults.setPersistentDomain([
            "hotkeyMap": "legacy-hotkeys",
            "samplePreference": "finalOnly",
            "cloudPresetEnabled": true,
        ], forName: legacyDomain)
        defaults.setPersistentDomain([
            "samplePreference": "live",
            "newDomainOnly": "keep-me",
        ], forName: currentDomain)

        Settings.migrateLegacyDefaultsDomainIfNeeded(
            defaults: defaults,
            currentDomain: currentDomain,
            legacyDomain: legacyDomain,
            expectedCurrentDomain: currentDomain)
        let migrated = defaults.persistentDomain(forName: currentDomain) ?? [:]
        reporter.record(
            "legacy preferences copy into the new bundle domain",
            migrated["hotkeyMap"] as? String == "legacy-hotkeys"
                && migrated["cloudPresetEnabled"] as? Bool == true)
        reporter.record(
            "existing new-domain preferences win over legacy values",
            migrated["samplePreference"] as? String == "live"
                && migrated["newDomainOnly"] as? String == "keep-me")
        reporter.record(
            "defaults migration records its one-time guard",
            migrated[Settings.legacyDefaultsMigrationMarker] as? Bool == true)

        defaults.setPersistentDomain([
            "hotkeyMap": "changed-after-migration",
        ], forName: legacyDomain)
        Settings.migrateLegacyDefaultsDomainIfNeeded(
            defaults: defaults,
            currentDomain: currentDomain,
            legacyDomain: legacyDomain,
            expectedCurrentDomain: currentDomain)
        let guarded = defaults.persistentDomain(forName: currentDomain) ?? [:]
        reporter.record(
            "the one-time guard prevents a later legacy overwrite",
            guarded["hotkeyMap"] as? String == "legacy-hotkeys"
                && guarded["samplePreference"] as? String == "live")

        Settings.migrateLegacyDefaultsDomainIfNeeded(
            defaults: defaults,
            currentDomain: unrelatedDomain,
            legacyDomain: legacyDomain,
            expectedCurrentDomain: currentDomain)
        reporter.record(
            "non-shipping bundle domains never import production preferences",
            defaults.persistentDomain(forName: unrelatedDomain) == nil)
    }

    private static func checkLiveViewCleanup(_ reporter: SelfTestReporter) {
        print("--- live-view orphan cleanup ---")
        // Final-only is the only behaviour now: the removed mode's keys are deleted once, and the four
        // surviving HUD display keys must be left exactly as the user set them.
        let domain = "test.viddydictate.selftest.settings-live-view-cleanup"
        guard let defaults = UserDefaults(suiteName: domain) else {
            reporter.record("live-view cleanup scratch suite opens", false)
            return
        }
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }

        defaults.set("finalOnly", forKey: "power" + "Mode")
        defaults.set(true, forKey: "low" + "Power" + "Mode")
        defaults.set(Data([0x7b, 0x7d]), forKey: "battery" + "Advisory" + "Dismissal")
        defaults.set("bottomCenter", forKey: "hudPosition")
        defaults.set(1.25, forKey: "hudScale")
        defaults.set(1.5, forKey: "hudLowPowerScale")
        defaults.set(1.75, forKey: "hudSpinnerScale")

        Settings.removeOrphanedLiveViewKeys(defaults)

        reporter.record("live-view cleanup removes powerMode/lowPowerMode/batteryAdvisoryDismissal",
                        defaults.object(forKey: "power" + "Mode") == nil
                            && defaults.object(forKey: "low" + "Power" + "Mode") == nil
                            && defaults.object(forKey: "battery" + "Advisory" + "Dismissal") == nil)
        reporter.record("live-view cleanup keeps the four HUD display keys",
                        defaults.string(forKey: "hudPosition") == "bottomCenter"
                            && defaults.double(forKey: "hudScale") == 1.25
                            && defaults.double(forKey: "hudLowPowerScale") == 1.5
                            && defaults.double(forKey: "hudSpinnerScale") == 1.75)
    }

    private static func checkHUDSizeSetting(_ reporter: SelfTestReporter) {
        print("--- hud size setting and migration ---")
        reporter.record("hud size: the range is 70 to 160 percent",
                        Settings.hudUIScaleRange.lowerBound == 0.7
                            && Settings.hudUIScaleRange.upperBound == 1.6)

        let defaults = UserDefaults.standard
        let domain = Bundle.main.bundleIdentifier ?? AppIdentity.bundleID
        let hudKeys = ["hudUIScale", "hudLowPowerScale", "hudScale", "hudSpinnerScale", "hudPosition"]
        let saved = (defaults.persistentDomain(forName: domain) ?? [:]).filter { hudKeys.contains($0.key) }
        defer {
            for key in hudKeys { defaults.removeObject(forKey: key) }
            for (key, value) in saved { defaults.set(value, forKey: key) }
        }
        func clearHUDKeys() { for key in hudKeys { defaults.removeObject(forKey: key) } }
        func persistedHUDValue(_ key: String) -> Any? {
            (defaults.persistentDomain(forName: domain) ?? [:])[key]
        }

        clearHUDKeys()
        defaults.set(1.5, forKey: "hudLowPowerScale")
        defaults.set(1.25, forKey: "hudScale")
        Settings.migrateHUDSizeKeys(defaults)
        reporter.record("hud size: the migration takes the old pill scale first",
                        defaults.double(forKey: "hudUIScale") == 1.5)

        clearHUDKeys()
        defaults.set(1.25, forKey: "hudScale")
        Settings.migrateHUDSizeKeys(defaults)
        reporter.record("hud size: the migration falls back to the old HUD scale",
                        defaults.double(forKey: "hudUIScale") == 1.25)

        clearHUDKeys()
        defaults.set(0.0, forKey: "hudLowPowerScale")
        defaults.set(1.2, forKey: "hudScale")
        Settings.migrateHUDSizeKeys(defaults)
        reporter.record("hud size: a zero pill scale falls through to the HUD scale",
                        defaults.double(forKey: "hudUIScale") == 1.2)

        clearHUDKeys()
        defaults.set(1.75, forKey: "hudSpinnerScale")
        defaults.set("bottomCenter", forKey: "hudPosition")
        Settings.migrateHUDSizeKeys(defaults)
        reporter.record("hud size: with no old size nothing is stored",
                        persistedHUDValue("hudUIScale") == nil)

        clearHUDKeys()
        defaults.set(2.0, forKey: "hudLowPowerScale")
        Settings.migrateHUDSizeKeys(defaults)
        let clampHigh = defaults.double(forKey: "hudUIScale") == 1.6
        clearHUDKeys()
        defaults.set(0.5, forKey: "hudLowPowerScale")
        Settings.migrateHUDSizeKeys(defaults)
        let clampLow = defaults.double(forKey: "hudUIScale") == 0.7
        reporter.record("hud size: the migration clamps to the new range",
                        clampHigh && clampLow)

        clearHUDKeys()
        defaults.set(1.3, forKey: "hudUIScale")
        defaults.set(1.5, forKey: "hudLowPowerScale")
        Settings.migrateHUDSizeKeys(defaults)
        reporter.record("hud size: the migration never overwrites an existing value",
                        defaults.double(forKey: "hudUIScale") == 1.3)

        clearHUDKeys()
        defaults.set(1.5, forKey: "hudLowPowerScale")
        defaults.set(1.25, forKey: "hudScale")
        defaults.set(1.75, forKey: "hudSpinnerScale")
        defaults.set("bottomCenter", forKey: "hudPosition")
        Settings.migrateHUDSizeKeys(defaults)
        let removesWithPick = defaults.double(forKey: "hudUIScale") == 1.5
            && persistedHUDValue("hudLowPowerScale") == nil
            && persistedHUDValue("hudScale") == nil
            && persistedHUDValue("hudSpinnerScale") == nil
            && persistedHUDValue("hudPosition") == nil
        clearHUDKeys()
        defaults.set(0.0, forKey: "hudLowPowerScale")
        defaults.set(0.0, forKey: "hudScale")
        defaults.set(1.75, forKey: "hudSpinnerScale")
        defaults.set("bottomCenter", forKey: "hudPosition")
        Settings.migrateHUDSizeKeys(defaults)
        let removesWithoutPick = persistedHUDValue("hudLowPowerScale") == nil
            && persistedHUDValue("hudScale") == nil
            && persistedHUDValue("hudSpinnerScale") == nil
            && persistedHUDValue("hudPosition") == nil
        reporter.record("hud size: the migration removes all four old keys",
                        removesWithPick && removesWithoutPick)

        clearHUDKeys()
        defaults.set(1.5, forKey: "hudLowPowerScale")
        Settings.migrateHUDSizeKeys(defaults)
        Settings.migrateHUDSizeKeys(defaults)
        reporter.record("hud size: the migration is idempotent",
                        defaults.double(forKey: "hudUIScale") == 1.5
                            && persistedHUDValue("hudLowPowerScale") == nil
                            && persistedHUDValue("hudScale") == nil
                            && persistedHUDValue("hudSpinnerScale") == nil
                            && persistedHUDValue("hudPosition") == nil)

        clearHUDKeys()
        let suiteName = "com.viddydictate.app.tests.hudsize-migration"
        var suiteKeepsExisting = false
        if let suite = UserDefaults(suiteName: suiteName) {
            suite.removePersistentDomain(forName: suiteName)
            suite.set(1.3, forKey: "hudUIScale")
            suite.set(1.5, forKey: "hudLowPowerScale")
            Settings.migrateHUDSizeKeys(suite, domain: suiteName)
            let suiteDomain = suite.persistentDomain(forName: suiteName) ?? [:]
            let keptValue = suiteDomain["hudUIScale"] as? Double
            suiteKeepsExisting = keptValue == 1.3 && suiteDomain["hudLowPowerScale"] == nil
            suite.removePersistentDomain(forName: suiteName)
        }
        reporter.record("hud size: the migration keeps an existing value in the given defaults",
                        suiteKeepsExisting)

        clearHUDKeys()
        Settings.hudUIScale = 3.0
        let storedHigh = persistedHUDValue("hudUIScale") as? Double
        let setterClampsHigh = storedHigh == 1.6 && Settings.hudUIScale == 1.6
        Settings.hudUIScale = 0.1
        let storedLow = persistedHUDValue("hudUIScale") as? Double
        let setterClampsLow = storedLow == 0.7 && Settings.hudUIScale == 0.7
        reporter.record("hud size: the setter clamps to the range",
                        setterClampsHigh && setterClampsLow)

        reporter.record("hud size: the preview capsule scales with the setting",
                        HUDSizePreviewMetrics.capsuleSize(forScale: 1.0) == NSSize(width: 150, height: 32)
                            && HUDSizePreviewMetrics.capsuleSize(forScale: 1.6) == NSSize(width: 240, height: 51)
                            && HUDSizePreviewMetrics.capsuleSize(forScale: 0.7) == NSSize(width: 105, height: 22))
    }

    private static func checkLaunchAgentIdentity(_ reporter: SelfTestReporter) {
        print("--- bundle and LaunchAgent identities ---")
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let appPlist = root.appendingPathComponent("com.viddydictate.app.plist")
        let daemonPlist = root.appendingPathComponent("com.viddydictate.whisperd.plist")

        reporter.record("shipping bundle identifier is handle-free",
                        AppIdentity.bundleID == "com.viddydictate.app")
        reporter.record("Application Support keeps the ViddyDictate folder",
                        AppPaths.applicationSupportDirectory().lastPathComponent == "ViddyDictate")
        reporter.record("renamed app LaunchAgent plist exists", FileManager.default.fileExists(atPath: appPlist.path))
        reporter.record("renamed daemon LaunchAgent plist exists",
                        FileManager.default.fileExists(atPath: daemonPlist.path))
        let launchAgentPlists = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { $0.hasPrefix("com.") && $0.hasSuffix(".plist") }
        reporter.record("only current LaunchAgent plist names ship",
                        Set(launchAgentPlists) == Set([
                            "com.viddydictate.app.plist",
                            "com.viddydictate.whisperd.plist",
                        ]))

        reporter.record("app plist Label matches the new bundle identifier",
                        plistLabel(appPlist) == AppIdentity.bundleID)
        reporter.record("daemon plist Label is handle-free",
                        plistLabel(daemonPlist) == DaemonClient.agentLabel)
        checkInstallerOrder(
            reporter,
            root: root,
            filename: "install-app-agent.sh",
            legacyLabel: AppIdentity.legacyBundleID,
            newLabel: AppIdentity.bundleID)
        checkDaemonArtifactNaming(reporter, root: root, daemonPlist: daemonPlist)
        checkDaemonDocMatchesTheLiveLabel(reporter, root: root)
    }

    private static func checkDaemonArtifactNaming(_ reporter: SelfTestReporter,
                                                  root: URL,
                                                  daemonPlist: URL) {
        let installer = (try? String(
            contentsOf: root.appendingPathComponent("install-daemon.sh"), encoding: .utf8)) ?? ""
        let plist = (try? String(contentsOf: daemonPlist, encoding: .utf8)) ?? ""

        reporter.record("daemon installer uses the public source and destination name",
                        installer.contains("SRC=\"$ROOT/viddydictate_whisperd.py\"")
                            && installer.contains("DEST=\"$SUPPORT/viddydictate_whisperd.py\""))
        reporter.record("daemon installer uses the public port variable without changing its default",
                        installer.contains("PORT=\"${VIDDYDICTATE_WHISPER_PORT:-8765}\""))
        reporter.record("daemon installer carries no legacy-label migration shim",
                        !installer.contains("OLD_LABEL=") && !installer.contains("OLD_PLIST_DST="))
        reporter.record("daemon plist uses the public filename and environment prefix",
                        plist.contains("/ViddyDictate/viddydictate_whisperd.py")
                            && plist.contains("<key>VIDDYDICTATE_WHISPER_PORT</key>")
                            && plist.contains("<string>8765</string>"))
        reporter.record("daemon plist uses the public log paths",
                        plist.contains("/tmp/viddydictate-whisperd.out.log")
                            && plist.contains("/tmp/viddydictate-whisperd.err.log"))
    }

    /// The rename has to reach the prose a stranger reads, not just the code. `docs/stt-daemon.md`
    /// went on stating that the label "keeps its `com.lifeos.` prefix ... renaming it is a separate,
    /// app-side change" after that rename had already shipped, which sends a new user hunting for an
    /// agent that no longer exists and re-publishes the old private prefix as a current fact.
    private static func checkDaemonDocMatchesTheLiveLabel(_ reporter: SelfTestReporter, root: URL) {
        let doc = (try? String(
            contentsOf: root.appendingPathComponent("docs/stt-daemon.md"), encoding: .utf8)) ?? ""
        reporter.record("stt-daemon doc names the live LaunchAgent label",
                        doc.contains(DaemonClient.agentLabel))
        reporter.record("stt-daemon doc does not present the retired label as current",
                        !doc.contains("com.lifeos."))
    }

    private static func plistLabel(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let plist = object as? [String: Any] else { return nil }
        return plist["Label"] as? String
    }

    private static func checkInstallerOrder(_ reporter: SelfTestReporter,
                                            root: URL,
                                            filename: String,
                                            legacyLabel: String,
                                            newLabel: String) {
        guard let script = try? String(
            contentsOf: root.appendingPathComponent(filename), encoding: .utf8),
              let oldDeclaration = script.range(of: "OLD_LABEL=\"\(legacyLabel)\""),
              let newDeclaration = script.range(of: "LABEL=\"\(newLabel)\""),
              let oldBootout = script.range(of: "launchctl bootout \"gui/$U/$OLD_LABEL\""),
              let bootstrap = script.range(of: "launchctl bootstrap \"gui/$U\" \"$PLIST_DST\"") else {
            reporter.record("\(filename) declares and migrates both LaunchAgent labels", false)
            return
        }
        reporter.record("\(filename) declares both old and new LaunchAgent labels",
                        oldDeclaration.lowerBound < newDeclaration.lowerBound)
        reporter.record("\(filename) boots out the old label before the new bootstrap",
                        oldBootout.lowerBound < bootstrap.lowerBound)
    }
}
