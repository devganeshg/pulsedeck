import Foundation
import Darwin
import Security
import PulseDeckCore
@testable import PulseDeckMac

private func withHookInstaller(_ body: (HookInstaller, URL, URL, URL) throws -> Void) throws {
    try withSessionDirectory { root in
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let source = root.appendingPathComponent("pulsedeck-hook")
        try Data("fixture executable v1".utf8).write(to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)
        let settings = root.appendingPathComponent("home/.claude/settings.json")
        let support = root.appendingPathComponent("home/Library/Application Support/PulseDeck")
        let installer = HookInstaller(settingsURL: settings, supportDirectory: support, helperSource: source, policy: { false }, validateSource: { _ in })
        try body(installer, settings, support, source)
    }
}
private func seedHookSettings(_ settings: URL, _ bytes: Data = Data("{\"env\":{\"SECRET\":\"keep-local\"}}\n".utf8)) throws {
    try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try bytes.write(to: settings)
}
private func hookMode(_ url: URL) throws -> mode_t {
    var info = stat()
    try expect(lstat(url.path, &info) == 0, "expected fixture file")
    return info.st_mode & 0o777
}

func testHookInstallerPreviewIsReadOnlyAndMissingUninstallNoOp() throws {
    try withHookInstaller { installer, settings, support, _ in
        let preview = try installer.preview(.install)
        try expect(!preview.originalExists && preview.originalBytes == nil && preview.proposedBytes != nil && !preview.isNoOp, "missing-file snapshot")
        try expect(!FileManager.default.fileExists(atPath: settings.deletingLastPathComponent().path) && !FileManager.default.fileExists(atPath: support.path), "preview creates no directories or helper")
        let uninstall = try installer.preview(.uninstall)
        try expect(uninstall.isNoOp && uninstall.proposedBytes == nil, "missing uninstall is no-op")
        try installer.apply(uninstall)
        try expect(!FileManager.default.fileExists(atPath: support.path), "no-op apply creates nothing")
    }
}
func testHookInstallerInstallPreviewDisclosesMonitoringLimits() throws {
    try withHookInstaller { installer, settings, _, _ in
        try seedHookSettings(settings)
        let install = try installer.preview(.install)
        try installer.apply(install)
        let noOp = try installer.preview(.install)
        try expect(!install.isNoOp && noOp.isNoOp, "exercise install and no-op previews")
        for preview in [install, noOp] {
            let summary = preview.summary.lowercased()
            try expect(summary.contains("asynchronous") && summary.contains("best-effort"), "install preview must disclose asynchronous best-effort delivery, including no-op")
            try expect(summary.contains("process liveness is unknown") && summary.contains("seven days without activity"), "install preview must disclose unknown-liveness inactivity retention, including no-op")
        }
    }
}

func testHookInstallerApplyPrivateBackupAtomicAndIdempotent() throws {
    try withHookInstaller { installer, settings, support, source in
        try seedHookSettings(settings)
        let original = try Data(contentsOf: settings)
        var before = stat(); _ = lstat(settings.path, &before)
        let preview = try installer.preview(.install)
        try expectStore(try hookMode(settings) == 0o644, "preview does not chmod existing settings")
        try installer.apply(preview)
        var after = stat(); _ = lstat(settings.path, &after)
        let backup = support.appendingPathComponent("settings.last-backup.json")
        try expectStore(try Data(contentsOf: backup) == original && hookMode(backup) == 0o600, "exact private backup before replacement")
        try expectStore(before.st_ino != after.st_ino && hookMode(settings) == 0o600 && hookMode(support) == 0o700, "atomic replacement and private authorized files")
        try expectStore(try Data(contentsOf: support.appendingPathComponent("pulsedeck-hook")) == Data(contentsOf: source) && hookMode(support.appendingPathComponent("pulsedeck-hook")) == 0o755, "helper copied after apply")
        try expect(installer.status() == .installed, "real installed status")
        let again = try installer.preview(.install)
        try expect(again.isNoOp, "no-op preview")
        try installer.apply(again)
        var unchanged = stat(); _ = lstat(settings.path, &unchanged)
        try expectStore(unchanged.st_ino == after.st_ino && Data(contentsOf: backup) == original, "no-op does not rewrite or rotate backup")
    }
}
func testHookInstallerRefusesByteAndExistenceDriftAndForeignCapability() throws {
    try withHookInstaller { installer, settings, support, source in
        let missing = try installer.preview(.install)
        try seedHookSettings(settings)
        try expectHookFailure { try installer.apply(missing) }
        let preview = try installer.preview(.install)
        try Data("{ \"env\": {\"SECRET\": \"keep-local\"}}\n".utf8).write(to: settings)
        try expectHookFailure { try installer.apply(preview) }
        try expect(!FileManager.default.fileExists(atPath: support.path), "drift refused before staging or backup")
        let other = HookInstaller(settingsURL: settings, supportDirectory: support, helperSource: source, policy: { false })
        try expectHookFailure { try other.apply(installer.preview(.install)) }
        let deleted = try installer.preview(.install)
        try FileManager.default.removeItem(at: settings)
        try expectHookFailure { try installer.apply(deleted) }
    }
}
func testHookInstallerRejectsInvalidSettingsAndMissingSource() throws {
    try withHookInstaller { installer, settings, support, source in
        try seedHookSettings(settings, Data("{\"hooks\":null}".utf8))
        try expectHookFailure { _ = try installer.preview(.install) }
        try expect(!FileManager.default.fileExists(atPath: support.path), "invalid does not write")
        try seedHookSettings(settings)
        try FileManager.default.removeItem(at: source)
        try expectHookFailure { _ = try installer.preview(.install) }
        try expect(installer.status() == .notInstalled, "absence is not fake installed status")
        _ = try installer.preview(.uninstall)
    }
}
func testHookInstallerRefusesSymlinksHardlinksAndUnsafeParents() throws {
    try withHookInstaller { installer, settings, support, source in
        try seedHookSettings(settings)
        let foreign = source.deletingLastPathComponent().appendingPathComponent("foreign")
        try Data("{}".utf8).write(to: foreign)
        try FileManager.default.removeItem(at: settings)
        try FileManager.default.createSymbolicLink(at: settings, withDestinationURL: foreign)
        try expectHookFailure { _ = try installer.preview(.install) }
        try FileManager.default.removeItem(at: settings)
        try FileManager.default.linkItem(at: foreign, to: settings)
        try expectHookFailure { _ = try installer.preview(.install) }
        try FileManager.default.removeItem(at: settings)
        try seedHookSettings(settings)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: settings.deletingLastPathComponent().path)
        try expectHookFailure { _ = try installer.preview(.install) }
        try expect(!FileManager.default.fileExists(atPath: support.path), "unsafe input never staged")
    }
}
func testHookInstallerRefusesSupportSymlinkAndForeignHelper() throws {
    try withHookInstaller { installer, settings, support, source in
        try seedHookSettings(settings)
        try FileManager.default.createDirectory(at: support.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: support, withDestinationURL: source.deletingLastPathComponent())
        try expectHookFailure { _ = try installer.preview(.install) }
        try FileManager.default.removeItem(at: support)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let helper = support.appendingPathComponent("pulsedeck-hook")
        try Data("foreign".utf8).write(to: helper)
        try expectHookFailure { _ = try installer.preview(.install) }
        try expectStore(try Data(contentsOf: helper) == Data("foreign".utf8), "never overwrite unowned helper")
    }
}
func testHookInstallerUninstallPreservesForeignAndLeavesHelperExplicitly() throws {
    try withHookInstaller { installer, settings, support, _ in
        let original = try hookData(["hooks": ["Stop": [["hooks": [["type": "command", "command": "foreign --pulsedeck-owned=v1"]]]]], "env": ["secret": "local"]])
        try seedHookSettings(settings, original)
        try installer.apply(installer.preview(.install))
        let preview = try installer.preview(.uninstall)
        try expect(preview.summary.contains("helper remains"), "explicit bounded helper retention")
        try installer.apply(preview)
        try expectStore(NSDictionary(dictionary: try hookJSON(Data(contentsOf: settings))).isEqual(to: hookJSON(original)), "foreign hooks preserved")
        try expect(FileManager.default.fileExists(atPath: support.appendingPathComponent("pulsedeck-hook").path), "helper intentionally retained, never recursive delete")
        try expectStore(installer.status() == .notInstalled && (try installer.preview(.uninstall)).isNoOp, "honest removed status")
    }
}
func testHookInstallerSourceDriftAndPolicyRefused() throws {
    try withHookInstaller { installer, settings, support, source in
        let preview = try installer.preview(.install)
        try Data("changed".utf8).write(to: source)
        try expectHookFailure { try installer.apply(preview) }
        try expect(!FileManager.default.fileExists(atPath: support.path), "source drift refused before staging")
        let blocked = HookInstaller(settingsURL: settings, supportDirectory: support, helperSource: source, policy: { true })
        try expectHookFailure { _ = try blocked.preview(.install) }
        try expect(blocked.status() == .blocked, "managed policy is honest")
    }
}
func testHookInstallerAcceptsIntactSignedDevelopmentHelperOnlyInTemporaryHome() throws {
    try withHookInstaller { _, settings, support, source in
        let builtHelper = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("pulsedeck-hook")
        let bytes = try Data(contentsOf: builtHelper)
        try bytes.write(to: source)
        let installer = HookInstaller(settingsURL: settings, supportDirectory: support, helperSource: source, policy: { false })
        let preview = try installer.preview(.install)
        try installer.apply(preview)
        try expect(installer.status() == .installed, "public signature validator accepts intact signed development helper")
        try expectStore(try Data(contentsOf: support.appendingPathComponent("pulsedeck-hook")) == bytes, "signed source copied byte-for-byte into temporary home only")
    }
}

func testHookInstallerRejectsUnsignedSourceAndDiscoversOnlyExpectedSibling() throws {
    try withHookInstaller { _, settings, support, source in
        // The default validator must reject an arbitrary executable text file.
        let strict = HookInstaller(settingsURL: settings, supportDirectory: support, helperSource: source, policy: { false })
        try expectHookFailure { _ = try strict.preview(.install) }
        try expect(!FileManager.default.fileExists(atPath: support.path), "unsigned executable creates no installation")
        let candidate = HookInstaller.discoverHelper(bundle: Bundle.main, executable: source.deletingLastPathComponent().appendingPathComponent("PulseDeck"))
        try expect(candidate == source, "only the exact development sibling is discovered")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source.path)
        try expect(HookInstaller.discoverHelper(bundle: Bundle.main, executable: source.deletingLastPathComponent().appendingPathComponent("PulseDeck")) == nil, "nonexecutable sibling is not offered")
    }
}

func testHookInstallerAtomicReadersAndPermissionsAcrossInstallUninstall() throws {
    try withHookInstaller { installer, settings, support, _ in
        try seedHookSettings(settings)
        // Observe through a separately opened descriptor while rename-based transactions run.
        let state = InstallerReaderState()
        let reader = DispatchGroup(); reader.enter()
        DispatchQueue.global().async {
            defer { reader.leave() }
            while true {
                state.lock.lock(); let done = state.done; state.lock.unlock()
                if done { return }
                do {
                    let bytes = try Data(contentsOf: settings)
                    let root = try JSONSerialization.jsonObject(with: bytes)
                    state.lock.lock(); state.reads += 1
                    if !(root is [String: Any]) { state.invalid = true }
                    state.lock.unlock()
                } catch { state.lock.lock(); state.invalid = true; state.lock.unlock() }
            }
        }
        defer { state.lock.lock(); state.done = true; state.lock.unlock(); reader.wait() }
        for _ in 0..<8 {
            try installer.apply(installer.preview(.install))
            try installer.apply(installer.preview(.uninstall))
        }
        state.lock.lock(); let invalid = state.invalid; let reads = state.reads; state.lock.unlock()
        try expect(!invalid && reads > 0, "external readers see complete JSON across atomic replacements")
        try expectStore(try hookMode(support.appendingPathComponent(".hook-installer.lock")) == 0o600, "private app-only sidecar lock")
    }
}
private final class InstallerReaderState: @unchecked Sendable {
    let lock = NSLock()
    var done = false
    var invalid = false
    var reads = 0
}

func testHookInstallerHelperOnlyUpdateDoesNotRewriteSettingsOrBackup() throws {
    try withHookInstaller { installer, settings, support, source in
        try seedHookSettings(settings)
        try installer.apply(installer.preview(.install))
        var before = stat(); _ = lstat(settings.path, &before)
        let backup = try Data(contentsOf: support.appendingPathComponent("settings.last-backup.json"))
        try Data("fixture executable v2".utf8).write(to: source)
        let update = try installer.preview(.install)
        try expect(!update.isNoOp && update.originalBytes == update.proposedBytes, "helper-only update needs explicit confirmation")
        try installer.apply(update)
        var after = stat(); _ = lstat(settings.path, &after)
        try expectStore(before.st_ino == after.st_ino && Data(contentsOf: support.appendingPathComponent("settings.last-backup.json")) == backup, "helper-only update does not touch settings or backup")
        try expectStore(try installer.preview(.install).isNoOp, "updated helper is idempotent")
    }
}

func testHookInstallerUninstallDoesNotClaimForeignHelperAndDisabledStatusHonest() throws {
    try withHookInstaller { installer, settings, support, _ in
        try seedHookSettings(settings)
        try installer.apply(installer.preview(.install))
        let helper = support.appendingPathComponent("pulsedeck-hook")
        try Data("foreign replacement".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: helper.path)
        let preview = try installer.preview(.uninstall)
        try installer.apply(preview)
        try expectStore(try Data(contentsOf: helper) == Data("foreign replacement".utf8), "uninstall never replaces foreign helper")
    }
    try withHookInstaller { installer, settings, _, _ in
        try seedHookSettings(settings)
        try installer.apply(installer.preview(.install))
        var root = try hookJSON(Data(contentsOf: settings))
        root["disableAllHooks"] = true
        try hookData(root).write(to: settings)
        try expect(installer.status() == .blocked, "disabled hooks cannot claim active installation")
    }
}

func testHookInstallerRollbackRestoresPreviousHelperOnSettingsFailure() throws {
    try withHookInstaller { installer, settings, support, source in
        try seedHookSettings(settings)
        try installer.apply(installer.preview(.install))
        let oldHelper = try Data(contentsOf: support.appendingPathComponent("pulsedeck-hook"))
        let oldReceipt = try Data(contentsOf: support.appendingPathComponent("helper.sha256"))
        // Force both a helper update and settings rewrite, then deny staging settings.
        try Data("fixture executable v2".utf8).write(to: source)
        try seedHookSettings(settings)
        let preview = try installer.preview(.install)
        let parent = settings.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
        try expectHookFailure { try installer.apply(preview) }
        try expectStore(try Data(contentsOf: settings) == preview.originalBytes, "settings failure leaves original bytes")
        try expectStore(try Data(contentsOf: support.appendingPathComponent("pulsedeck-hook")) == oldHelper && Data(contentsOf: support.appendingPathComponent("helper.sha256")) == oldReceipt, "helper and receipt rolled back")
        try expectStore(try FileManager.default.contentsOfDirectory(atPath: support.path).allSatisfy { !$0.hasPrefix(".hook-") || !$0.hasSuffix(".tmp") }, "no staging debris")
    }
}
func testHookInstallerLockRefusedAndReplacementSourceSymlinkDenied() throws {
    try withHookInstaller { installer, settings, support, source in
        try seedHookSettings(settings)
        try installer.apply(installer.preview(.install))
        try Data("fixture executable v2".utf8).write(to: source)
        let preview = try installer.preview(.install)
        let lock = open(support.appendingPathComponent(".hook-installer.lock").path, O_RDWR)
        defer { close(lock) }
        try expect(flock(lock, LOCK_EX | LOCK_NB) == 0, "hold app lock")
        try expectHookFailure { try installer.apply(preview) }
        let linked = source.deletingLastPathComponent().appendingPathComponent("source-copy")
        try FileManager.default.moveItem(at: source, to: linked)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: linked)
        try expectHookFailure { _ = try installer.preview(.install) }
    }
}

func testHookInstallerUninstallIgnoresDamagedRetainedFiles() throws {
    for name in ["pulsedeck-hook", "helper.sha256"] {
        for damage in ["symlink", "hardlink", "oversize", "unreadable"] {
            try withHookInstaller { installer, settings, support, source in
                try installer.apply(installer.preview(.install))
                let target = support.appendingPathComponent(name)
                try FileManager.default.removeItem(at: target)
                let foreign = source.deletingLastPathComponent().appendingPathComponent("retained-foreign")
                let sentinel = Data("never read or rewrite retained files".utf8)
                try sentinel.write(to: foreign)
                switch damage {
                case "symlink": try FileManager.default.createSymbolicLink(at: target, withDestinationURL: foreign)
                case "hardlink": try FileManager.default.linkItem(at: foreign, to: target)
                case "oversize":
                    try sentinel.write(to: target)
                    let fd = open(target.path, O_WRONLY); defer { close(fd) }
                    try expect(ftruncate(fd, 33 * 1_048_576) == 0, "sparse oversized fixture")
                default:
                    try sentinel.write(to: target)
                    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: target.path)
                }
                defer { if damage == "unreadable" { _ = chmod(target.path, 0o600) } }
                try FileManager.default.removeItem(at: source)
                try FileManager.default.createSymbolicLink(at: source, withDestinationURL: foreign)
                var before = stat(); try expect(lstat(target.path, &before) == 0, "retained fixture exists")
                let preview = try installer.preview(.uninstall)
                try expect(!preview.isNoOp, "damaged \(name) \(damage) must not prevent removing hooks")
                try installer.apply(preview)
                var after = stat(); try expect(lstat(target.path, &after) == 0, "retained fixture remains")
                try expect(before.st_ino == after.st_ino && before.st_mode == after.st_mode && before.st_size == after.st_size && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec, "uninstall never rewrites retained \(name) \(damage)")
                try expectStore(try HookConfiguration(helperPath: support.appendingPathComponent("pulsedeck-hook").path).transform(Data(contentsOf: settings), operation: .uninstall).isNoOp, "owned hooks removed")
                try expectStore(try Data(contentsOf: foreign) == sentinel, "source/foreign target untouched")
            }
        }
    }
}

func testHookInstallerUninstallStillRefusesUnsafeSettingsBackupAndSupport() throws {
    for unsafe in ["settings", "backup", "support"] {
        try withHookInstaller { installer, settings, support, source in
            try seedHookSettings(settings)
            try installer.apply(installer.preview(.install))
            let target = unsafe == "settings" ? settings : unsafe == "backup" ? support.appendingPathComponent("settings.last-backup.json") : support
            try FileManager.default.removeItem(at: target)
            try FileManager.default.createSymbolicLink(at: target, withDestinationURL: unsafe == "support" ? source.deletingLastPathComponent() : source)
            try expectHookFailure { _ = try installer.preview(.uninstall) }
        }
    }
}

func testHookInstallerCanonicalForeignPositionsRemainInstalledNoOp() throws {
    try withHookInstaller { installer, settings, support, _ in
        try seedHookSettings(settings)
        try installer.apply(installer.preview(.install))
        let canonical = try hookJSON(Data(contentsOf: settings))["hooks"] as! [String: [[String: Any]]]
        let foreign: [String: Any] = ["type": "command", "command": "foreign"]
        for layout in 0..<4 {
            var hooks = canonical
            for event in HookConfiguration.events {
                var group = canonical[event]![0]
                let foreignGroup: [String: Any] = ["metadata": "keep", "hooks": [foreign]]
                if layout < 2 { hooks[event] = layout == 0 ? [group, foreignGroup] : [foreignGroup, group] }
                else {
                    let own = (group["hooks"] as! [[String: Any]])[0]
                    group["hooks"] = layout == 2 ? [own, foreign] : [foreign, own]
                    group["metadata"] = "keep"
                    hooks[event] = [group]
                }
            }
            let bytes = try hookData(["hooks": hooks])
            try bytes.write(to: settings)
            let preview = try installer.preview(.install)
            try expect(preview.isNoOp && installer.status() == .installed, "canonical layout \(layout) is installed, not needsRepair")
            var before = stat(); _ = lstat(settings.path, &before)
            let backup = try Data(contentsOf: support.appendingPathComponent("settings.last-backup.json"))
            try installer.apply(preview)
            var after = stat(); _ = lstat(settings.path, &after)
            try expectStore(before.st_ino == after.st_ino && Data(contentsOf: settings) == bytes && Data(contentsOf: support.appendingPathComponent("settings.last-backup.json")) == backup, "canonical no-op never rewrites settings or backup")
        }
    }
}

func testHookInstallerNormalVarTemporaryAliasAndNestedSymlinkRefusal() throws {
    var buffer = [CChar](repeating: 0, count: 4096)
    let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
    try expect(length > 0 && length < buffer.count, "actual macOS temporary URL")
    let actual = URL(fileURLWithPath: String(cString: buffer))
    try expect(actual.path.hasPrefix("/var/") || actual.path.hasPrefix("/private/var/"), "normal macOS temp uses system var alias")
    let physical = URL(fileURLWithPath: actual.path.hasPrefix("/var/") ? "/private" + actual.path : actual.path)
    let alias = URL(fileURLWithPath: String(physical.path.dropFirst("/private".count)))
    let missing = "pulsedeck-absent-\(UUID().uuidString)/settings.json"
    // Read-only previews traverse the actual temp path; all created fixtures remain in TMPDIR.
    for directory in [alias, physical] {
        let installer = HookInstaller(settingsURL: directory.appendingPathComponent(missing), supportDirectory: directory.appendingPathComponent("pulsedeck-absent-\(UUID().uuidString)"), helperSource: nil, policy: { false })
        let preview = try installer.preview(.uninstall)
        try expect(preview.isNoOp && preview.originalBytes == nil, "actual temporary URL alias traverses safely")
    }
    try withHookInstaller { _, _, support, source in
        let root = source.deletingLastPathComponent()
        let foreign = root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let linked = root.appendingPathComponent("nested-link")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: foreign)
        let unsafe = HookInstaller(settingsURL: linked.appendingPathComponent("settings.json"), supportDirectory: support, helperSource: source, policy: { false }, validateSource: { _ in })
        try expectHookFailure { _ = try unsafe.preview(.install) }
    }
}

func testHookInstallerApplicationsSourceScopeWithRealMetadata() throws {
    let root = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    try expect(root >= 0, "open canonical root read-only")
    defer { close(root) }
    let applications = openat(root, "Applications", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    try expect(applications >= 0, "open canonical Applications without following links")
    defer { close(applications) }
    var info = stat()
    try expect(fstat(applications, &info) == 0, "descriptor-verified real Applications metadata")
    try expect(info.st_uid == 0 && info.st_gid == 80 && info.st_mode & 0o777 == 0o775, "confirmed normal root:admin Applications 0775")
    let bundle = URL(fileURLWithPath: "/Applications/PulseDeck.app")
    let source = bundle.appendingPathComponent("Contents/Helpers/pulsedeck-hook")
    try expect(HookInstaller.isSafeDirectory(info, path: "/Applications", sealedBundledSource: source, bundleURL: bundle), "normal root:admin 0775 Applications must allow only a sealed exact bundled source read")
    try expect(!HookInstaller.isSafeDirectory(info, path: "/Applications"), "real Applications remains unsafe for strict destination access")
    try withHookInstaller { _, settings, support, helper in
        let absent = URL(fileURLWithPath: "/Applications/pulsedeck-absent-\(UUID().uuidString)")
        let unsafeSettings = HookInstaller(settingsURL: absent.appendingPathComponent("settings.json"), supportDirectory: support, helperSource: helper, policy: { false }, validateSource: { _ in })
        try expectHookFailure { _ = try unsafeSettings.preview(.uninstall) }
        let unsafeSupport = HookInstaller(settingsURL: settings, supportDirectory: absent, helperSource: helper, policy: { false }, validateSource: { _ in })
        try expectHookFailure { _ = try unsafeSupport.preview(.install) }
        let development = HookInstaller(settingsURL: settings, supportDirectory: support, helperSource: URL(fileURLWithPath: "/Applications/pulsedeck-hook"), policy: { false }, validateSource: { _ in })
        try expectHookFailure { _ = try development.preview(.install) }
        try expect(!FileManager.default.fileExists(atPath: absent.path), "strict read-only probes never create anything in Applications")
    }
}

func testHookInstallerApplicationsSourceScopeMatrix() throws {
    let bundle = URL(fileURLWithPath: "/Applications/PulseDeck.app")
    let source = bundle.appendingPathComponent("Contents/Helpers/pulsedeck-hook")
    var info = stat(); info.st_uid = 0; info.st_gid = 80; info.st_mode = S_IFDIR | 0o775
    func allowed(_ metadata: stat, _ path: String = "/Applications", _ candidate: URL? = source, _ app: URL = bundle) -> Bool {
        HookInstaller.isSafeDirectory(metadata, path: path, sealedBundledSource: candidate, bundleURL: app)
    }
    try expect(allowed(info), "only trusted canonical root Applications may use the admin-write exception")
    for owner: uid_t in [geteuid(), 502] {
        var wrong = info; wrong.st_uid = owner
        try expect(!allowed(wrong), "non-root Applications owner rejected")
    }
    for group: gid_t in [0, 20, 81] {
        var wrong = info; wrong.st_gid = group
        try expect(!allowed(wrong), "non-admin Applications group rejected")
    }
    for mode: mode_t in [0o777, 0o1777, 0o773, 0o757] {
        var wrong = info; wrong.st_mode = S_IFDIR | mode
        try expect(!allowed(wrong), "world-writable Applications rejected even when sticky")
    }
    for type in [S_IFLNK, S_IFREG] {
        var wrong = info; wrong.st_mode = type | 0o775
        try expect(!allowed(wrong), "directory descriptor must refer to a directory, never a link or file")
    }
    for path in ["/Applications/Nested", "/Applications/PulseDeck.app", "/Applications/PulseDeck.app/Contents/Helpers", "/tmp/Applications", "/private/tmp/Applications", "/Users/fixture/Applications", "/ApplicationsElsewhere"] {
        try expect(!allowed(info, path), "no group-write exception for another ancestor: \(path)")
    }
    try expect(!allowed(info, "/Applications", nil), "settings/support/backup/receipt/destination and create/write scopes stay strict")
    for candidate in [bundle.appendingPathComponent("Contents/MacOS/pulsedeck-hook"), URL(fileURLWithPath: "/Applications/Other.app/Contents/Helpers/pulsedeck-hook"), URL(fileURLWithPath: "/Applications/pulsedeck-hook"), URL(fileURLWithPath: "/tmp/pulsedeck-hook")] {
        try expect(!allowed(info, "/Applications", candidate), "foreign or development source cannot borrow bundled scope")
    }
    for app in [URL(fileURLWithPath: "/tmp/Applications/PulseDeck.app"), URL(fileURLWithPath: "/Applications/PulseDeck"), URL(fileURLWithPath: "/tmp/PulseDeck.app")] {
        try expect(!allowed(info, "/Applications", app.appendingPathComponent("Contents/Helpers/pulsedeck-hook"), app), "only an actual app beneath root Applications can bind the source scope")
    }
    var safe = info; safe.st_mode = S_IFDIR | 0o755
    try expect(HookInstaller.isSafeDirectory(safe, path: "/Applications"), "normal non-writable ancestors retain strict behavior")
    var sticky = info; sticky.st_mode = S_IFDIR | 0o1777
    try expect(HookInstaller.isSafeDirectory(sticky, path: "/private/tmp"), "existing root-owned sticky temporary ancestor behavior is unchanged")
    for path in ["/Applications/PulseDeck.app", "/Applications/PulseDeck.app/Contents/Helpers", "/private/tmp"] {
        try expect(!allowed(sticky, path), "sealed root Applications source scope never allows another writable ancestor, even root-owned sticky: \(path)")
    }
}

func testHookInstallerSigningIdentityRequiresMatchingTeamsOrBothAdHoc() throws {
    let adhoc = SecCodeSignatureFlags.adhoc.rawValue
    try expect(HookInstaller.signingIdentitiesMatch(appTeam: "TEAM_A", appFlags: 0, helperTeam: "TEAM_A", helperFlags: 0), "regular teams match")
    try expect(!HookInstaller.signingIdentitiesMatch(appTeam: "TEAM_A", appFlags: 0, helperTeam: "TEAM_B", helperFlags: 0), "team mismatch rejected")
    try expect(!HookInstaller.signingIdentitiesMatch(appTeam: "TEAM_A", appFlags: 0, helperTeam: nil, helperFlags: adhoc), "team app cannot use ad-hoc helper")
    try expect(!HookInstaller.signingIdentitiesMatch(appTeam: nil, appFlags: adhoc, helperTeam: "TEAM_A", helperFlags: 0), "ad-hoc app cannot use team helper")
    try expect(!HookInstaller.signingIdentitiesMatch(appTeam: nil, appFlags: 0, helperTeam: nil, helperFlags: 0), "absent teams alone are not ad-hoc proof")
    try expect(!HookInstaller.signingIdentitiesMatch(appTeam: nil, appFlags: adhoc, helperTeam: nil, helperFlags: 0), "both signatures must explicitly be ad-hoc")
    try expect(HookInstaller.signingIdentitiesMatch(appTeam: nil, appFlags: adhoc, helperTeam: nil, helperFlags: adhoc), "explicit ad-hoc pair supported after seal validation")
}

private func runSigningFixture(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil) throws -> (Int32, String) {
    let process = Process(); process.executableURL = executable; process.arguments = arguments
    if let environment { process.environment = environment }
    let output = Pipe(); process.standardOutput = output; process.standardError = output
    try process.run()
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: bytes, as: UTF8.self))
}

func testHookInstallerBundledSignatureProbe() throws {
    guard let source = ProcessInfo.processInfo.environment["PULSEDECK_SIGNATURE_SOURCE"] else { return }
    try expect(Bundle.main.bundleURL.pathExtension == "app", "signature probe runs as an app-bundled executable")
    try withHookInstaller { _, settings, support, _ in
        let installer = HookInstaller(settingsURL: settings, supportDirectory: support, helperSource: URL(fileURLWithPath: source), policy: { false })
        if ProcessInfo.processInfo.environment["PULSEDECK_SIGNATURE_ACCEPT"] == "yes" {
            let preview = try installer.preview(.install)
            try expect(!preview.isNoOp && preview.proposedBytes != nil, "public preview accepts sealed ad-hoc nested helper")
            var applications = stat(); applications.st_uid = 0; applications.st_gid = 80; applications.st_mode = S_IFDIR | 0o775
            let bundle = Bundle.main.bundleURL
            let canonicalSource = bundle.appendingPathComponent("Contents/Helpers/pulsedeck-hook")
            try expect(!HookInstaller.isSafeDirectory(applications, path: bundle.deletingLastPathComponent().path, sealedBundledSource: canonicalSource), "sealed temporary bundle does not relax its own group-writable parent")
            // An exact bundle URL is not sufficient when the caller uses destination scope.
            try expect(!HookInstaller.isSafeDirectory(applications, path: "/Applications"), "bundled process destination scope remains strict")
        } else { try expectHookFailure { _ = try installer.preview(.install) } }
        try expect(!FileManager.default.fileExists(atPath: support.path) && !FileManager.default.fileExists(atPath: settings.path), "signature probe is preview-only")
    }
}

func testHookInstallerAdHocBundleRequiresSealedExactNestedHelper() throws {
    try withSessionDirectory { root in
        let fm = FileManager.default
        let app = root.appendingPathComponent("PulseDeckFixture.app")
        let executable = app.appendingPathComponent("Contents/MacOS/PulseDeckFixture")
        let helper = app.appendingPathComponent("Contents/Helpers/pulsedeck-hook")
        try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let running = URL(fileURLWithPath: CommandLine.arguments[0])
        try fm.copyItem(at: running, to: executable)
        try fm.copyItem(at: running.deletingLastPathComponent().appendingPathComponent("pulsedeck-hook"), to: helper)
        let info: [String: Any] = ["CFBundleIdentifier": "local.pulsedeck.signature-fixture", "CFBundleExecutable": "PulseDeckFixture", "CFBundlePackageType": "APPL", "CFBundleVersion": "1"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let resource = app.appendingPathComponent("Contents/Resources/sealed.txt")
        try fm.createDirectory(at: resource.deletingLastPathComponent(), withIntermediateDirectories: false)
        try Data("sealed resource".utf8).write(to: resource)
        func sign(_ url: URL) throws {
            let result = try runSigningFixture(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", url.path])
            try expect(result.0 == 0, "fixture signing failed: \(result.1)")
        }
        try sign(helper); try sign(app)
        let external = root.appendingPathComponent("external/pulsedeck-hook")
        try fm.createDirectory(at: external.deletingLastPathComponent(), withIntermediateDirectories: false)
        try fm.copyItem(at: helper, to: external)
        func probe(_ source: URL, accepts: Bool) throws {
            var environment = ProcessInfo.processInfo.environment
            environment["PULSEDECK_SIGNATURE_SOURCE"] = source.path
            environment["PULSEDECK_SIGNATURE_ACCEPT"] = accepts ? "yes" : "no"
            let result = try runSigningFixture(executable, ["HookInstaller.bundledSignatureProbe"], environment: environment)
            try expect(result.0 == 0, "bundled signature probe (accept=\(accepts)): \(result.1)")
        }
        try probe(helper, accepts: true)
        try probe(external, accepts: false)
        try Data("broken seal".utf8).write(to: resource)
        try probe(helper, accepts: false)
        try sign(app)
        try probe(helper, accepts: true)
        // A newly valid nested signature is still not the helper sealed by the app.
        let resigned = try runSigningFixture(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", "--identifier", "local.pulsedeck.replacement-helper", helper.path])
        try expect(resigned.0 == 0, "resign nested helper independently")
        let validHelper = try runSigningFixture(URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--strict", helper.path])
        try expect(validHelper.0 == 0, "replacement helper is valid in isolation")
        try probe(helper, accepts: false)
        try sign(app)
        try probe(helper, accepts: true)
        let removed = try runSigningFixture(URL(fileURLWithPath: "/usr/bin/codesign"), ["--remove-signature", helper.path])
        try expect(removed.0 == 0, "remove nested signature")
        try probe(helper, accepts: false)
    }
}

func testHookInstallerBackupSymlinkFailsBeforeSettingsOrHelperWrite() throws {
    try withHookInstaller { installer, settings, support, source in
        try seedHookSettings(settings)
        let preview = try installer.preview(.install)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(at: support.appendingPathComponent("settings.last-backup.json"), withDestinationURL: source)
        try expectHookFailure { try installer.apply(preview) }
        try expectStore(try Data(contentsOf: settings) == preview.originalBytes, "settings unchanged")
        try expect(!FileManager.default.fileExists(atPath: support.appendingPathComponent("pulsedeck-hook").path), "helper not staged before unsafe backup refusal")
    }
}
