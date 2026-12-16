import AppKit
import HexwerkCore
import Sparkle

/// Updates through Sparkle: checks the appcast of the latest release
/// automatically once a day unless `checkForUpdates` is off, and from
/// "Check for Updates…"; Sparkle downloads, verifies (EdDSA, see
/// SUPublicEDKey in Info.plist) and installs after asking. The appcast URL
/// is SUFeedURL in Info.plist.
@MainActor
final class UpdateChecker {
    static let shared = UpdateChecker()

    /// Settings key in settings.json; Sparkle keeps its own copy in UserDefaults.
    static let enabledKey = "checkForUpdates"

    /// Only release builds update: no `dev` build (swift run) and no local
    /// build after a tag (`0.3.2+5.gabc1234`), whose build number 1 Sparkle
    /// would take for older than every release.
    static var isReleaseBuild: Bool {
        let v = BuildInfo.current.version
        return v != "dev" && !v.contains("+")
    }

    private var controller: SPUStandardUpdaterController?

    var isEnabled: Bool {
        get { Settings.shared.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            Settings.shared.set(newValue, forKey: Self.enabledKey)
            controller?.updater.automaticallyChecksForUpdates = newValue
        }
    }

    /// At launch; starts Sparkle's scheduler for release builds.
    func start() {
        guard Self.isReleaseBuild, controller == nil else { return }
        let c = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        c.updater.automaticallyChecksForUpdates = isEnabled
        c.startUpdater()
        controller = c
    }

    /// "Check for Updates…".
    func checkManually() {
        guard let controller else {
            let a = NSAlert()
            a.messageText = L("Update checks are not available for development builds.")
            a.runModal()
            return
        }
        controller.checkForUpdates(nil)
    }
}
