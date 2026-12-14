import Foundation
import os

/// File-level withdrawal of published login records.
///
/// Deliberately separate from `LoginSync` (which is `@MainActor` because it
/// caches records): a sync folder may be a network or shared drive, and deleting
/// from one can block for seconds. Callers run this off the main actor.
enum PublishedLoginFiles {
    private static let log = Logger(subsystem: "com.iodevo.goco", category: "login-sync")

    /// `login.json` holds a live `MUSIC_U` session. Owner-only, both the record
    /// and the device directory that contains it.
    static func restrict(deviceID: UUID, in directory: URL) {
        let folder = directory.appendingPathComponent("Devices/\(deviceID.uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent("\(SyncRepository.Domain.login.rawValue).json")
        // 0600 on a directory would clear the owner's traverse bit and make the
        // record unreadable even to its owner, so the folder gets 0700 — still
        // owner-only. Best effort: a provider may refuse mode changes, and that
        // must not fail the synchronization that just succeeded. Skipped when the
        // mode is already no looser, so a 20-second refresh cycle on a network
        // drive does not rewrite the same attributes every round.
        tighten(folder, maximum: 0o700)
        tighten(file, maximum: 0o600)
    }

    /// Lower a mode, but only when group or other can still reach the item.
    private static func tighten(_ url: URL, maximum: UInt16) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let current = (attributes[.posixPermissions] as? NSNumber)?.uint16Value,
              current & 0o077 != 0
        else { return }
        try? FileManager.default.setAttributes([.posixPermissions: maximum], ofItemAtPath: url.path)
    }

    /// Every device's `Devices/<id>/login.json`.
    /// - Returns: how many files were deleted, or `nil` when the folder could not
    ///   even be listed (missing, or its authorization is gone). Callers use
    ///   `nil` to keep a one-shot cleanup retryable.
    @discardableResult
    static func purgeAll(in directory: URL) -> Int? {
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        let devices = directory.appendingPathComponent("Devices", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: devices, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return nil }
        return entries.reduce(into: 0) { count, device in
            if delete(device: device.lastPathComponent, in: directory) { count += 1 }
        }
    }

    /// Delete only a record that still carries cookies. A withdrawal marker (a
    /// record with `payload == nil`) is left in place: it is not a secret, and it
    /// is what tells the other devices this one's offer is gone.
    /// - Returns: `nil` when the folder could not be reached at all, `false` when
    ///   there was nothing to delete, `true` when a live record was removed.
    @discardableResult
    static func purgeCredential(deviceID: UUID, in directory: URL) -> Bool? {
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        guard carriesCredentials(device: deviceID.uuidString, in: directory) else { return false }
        return delete(device: deviceID.uuidString, in: directory)
    }

    /// Whether the published record still holds a session. An unreadable file is
    /// treated as carrying one, so a malformed record is removed rather than kept.
    private static func carriesCredentials(device: String, in directory: URL) -> Bool {
        let file = directory.appendingPathComponent("Devices/\(device)/\(SyncRepository.Domain.login.rawValue).json")
        switch try? Data(contentsOf: file) {
        case .some(let data):
            guard let record = try? JSONDecoder().decode(SyncRecord<SyncedLogin>.self, from: data) else { return true }
            return record.payload != nil
        case .none:
            return false
        }
    }

    private static func delete(device: String, in directory: URL) -> Bool {
        guard UUID(uuidString: device) != nil else { return false }
        let file = directory.appendingPathComponent("Devices/\(device)/\(SyncRepository.Domain.login.rawValue).json")
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        do {
            // Conflict versions are complete copies of the record and therefore
            // hold the same cookies; resolve them only once the item is gone.
            let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: file) ?? []
            try coordinateDeletion(of: file)
            for version in versions {
                version.isResolved = true
                try? version.remove()
            }
            return true
        } catch {
            // Revoked grant or a read-only share. Report without failing the
            // caller's disable or sign-out.
            log.error(
                "Could not withdraw published login for device \(device, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private static func coordinateDeletion(of file: URL) throws {
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var removalError: Error?
        coordinator.coordinate(writingItemAt: file, options: .forDeleting, error: &coordinationError) { url in
            do { try FileManager.default.removeItem(at: url) } catch { removalError = error }
        }
        if let coordinationError { throw coordinationError }
        if let removalError { throw removalError }
    }
}

/// Device records supply publication comparisons. Withdrawal responsibility
/// survives a later read that skips this device's temporarily unreadable file.
@MainActor
final class LoginSync {
    private var cachedLoginRecords: [SyncRecord<SyncedLogin>] = []
    private var hasPublishedLogin = false

    func resetConnection() {
        cachedLoginRecords = []
        hasPublishedLogin = false
    }

    /// Another device still offers this account, so its session may be in use
    /// there. The last device to sign out finds none and revokes it.
    func isAccountSharedElsewhere(accountID: Int, deviceID: UUID) -> Bool {
        Dictionary(grouping: cachedLoginRecords, by: \.id).contains { device, records in
            device != deviceID && records.max { $0.revision < $1.revision }?.payload?.accountID == accountID
        }
    }

    /// `directory` is the connected sync root. It is optional so a caller that
    /// only merges records keeps the previous shape.
    func read(
        repository: SyncRepository, connectionID: UUID, clock: SyncRevisionClock,
        directory: URL? = nil
    ) async throws {
        try Task.checkCancellation()
        let records = try await repository.read(.login, as: SyncedLogin.self, connectionID: connectionID)
        try Task.checkCancellation()
        cachedLoginRecords = records
        for record in records { clock.observe(record.revision.counter) }
        if let latestLocalRecord = records.lazy.filter({ $0.id == clock.deviceID }).max(by: { $0.revision < $1.revision }) {
            hasPublishedLogin = latestLocalRecord.payload != nil
        }
        // A record written by an earlier build carries the folder's default mode.
        // Tighten this device's own record here as well as on write — it is the
        // only one this installation is responsible for — and do it off the main
        // actor, since the folder may be on a network share.
        if let directory, records.contains(where: { $0.id == clock.deviceID && $0.payload != nil }) {
            let deviceID = clock.deviceID
            await Self.offMain { PublishedLoginFiles.restrict(deviceID: deviceID, in: directory) }
        }
    }

    func publish(
        repository: SyncRepository, connectionID: UUID, clock: SyncRevisionClock,
        directory: URL? = nil
    ) async throws -> [SyncRecord<SyncedLogin>] {
        try Task.checkCancellation()
        let previousLocalRecord = cachedLoginRecords.lazy.filter { $0.id == clock.deviceID }.max { $0.revision < $1.revision }
        let accountStore = AccountStore.shared
        let outgoingLogin: SyncedLogin?
        if let profile = accountStore.profile, accountStore.authenticatedAccountID == profile.userId {
            let cookies = NeteaseClient.shared.authenticationCookies()
            let login = SyncedLogin(accountID: profile.userId, nickname: profile.nickname, cookies: cookies)
            outgoingLogin = (try? login.validate()) == nil ? nil : login
        } else if !accountStore.hasAuthCookie {
            outgoingLogin = nil
        } else {
            // Bootstrap has not verified the local cookie's account yet. Keep
            // the published offer until authentication becomes authoritative.
            return SyncedLogin.availableAccounts(in: cachedLoginRecords, excluding: clock.deviceID)
        }
        if previousLocalRecord?.payload != outgoingLogin || (outgoingLogin == nil && hasPublishedLogin) {
            let record = try clock.makeRecord(outgoingLogin)
            try await repository.write(record, domain: .login, connectionID: connectionID)
            // An atomic write creates a fresh file with the folder's default mode,
            // so the mode has to be applied after every write rather than once.
            // A withdrawal marker carries no cookies and needs no tightening.
            if let directory, record.payload != nil {
                let deviceID = clock.deviceID
                await Self.offMain { PublishedLoginFiles.restrict(deviceID: deviceID, in: directory) }
            }
            try Task.checkCancellation()
            cachedLoginRecords.removeAll { $0.id == clock.deviceID }
            cachedLoginRecords.append(record)
            hasPublishedLogin = outgoingLogin != nil
        }
        clock.persistCounter()
        return SyncedLogin.availableAccounts(in: cachedLoginRecords, excluding: clock.deviceID)
    }

    // MARK: - Credential withdrawal

    /// Delete every published `login.json` under `<directory>/Devices/*`.
    ///
    /// The sync folder is not necessarily iCloud Drive: a sideloaded build lets
    /// the user choose any directory, including a shared or network drive, so a
    /// published session must not outlive the sync connection that created it.
    /// `SyncService.disable()` calls this, and an iCloud identity change disables
    /// first, so turning sync off does not leave live cookies behind in a folder
    /// the app will never look at again.
    ///
    /// Scope is deliberately narrow: `preferences.json`, `playback.json` and
    /// `Queues` in the same device folders are untouched, and the record schema
    /// and file name are unchanged, so other readers keep working. Every device's
    /// offer is withdrawn, not only this one's — a record left by a device that
    /// never syncs again would otherwise stay behind forever. A device that still
    /// holds a session republishes its own offer on its next successful sync.
    @discardableResult
    func purgePublishedLogins(in directory: URL) async -> Int? {
        let removed = await Self.offMain { PublishedLoginFiles.purgeAll(in: directory) }
        // The files are gone, so the in-memory comparison must forget them too;
        // otherwise the next publication would write a withdrawal marker back
        // over the purge and re-create a file that was just deleted.
        resetConnection()
        return removed
    }

    /// Withdraw this device's own offer, e.g. when the platform session it
    /// carried is being signed out while sync stays enabled.
    ///
    /// Only a record that still carries cookies is deleted: a withdrawal marker
    /// (`payload == nil`) is not a secret and is what tells the other devices this
    /// offer is gone, so it must survive a sign-out.
    @discardableResult
    func purgePublishedLogin(for deviceID: UUID, in directory: URL) async -> Bool? {
        let removed = await Self.offMain { PublishedLoginFiles.purgeCredential(deviceID: deviceID, in: directory) }
        if removed == true {
            cachedLoginRecords.removeAll { $0.id == deviceID }
            hasPublishedLogin = false
        }
        return removed
    }

    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .utility, operation: work).value
    }
}
