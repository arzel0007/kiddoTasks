import Foundation
import Observation
import SwiftUI

/// Root application state. Uses the local family store so the app is fully usable
/// on device without Firebase. When Firebase is configured, `cloudSync` takes
/// over authentication and keeps the store synchronized across all devices.
@Observable
@MainActor
final class AppState {
    let store: LocalFamilyDataStore
    let cloudSync: CloudSyncEngine

    var currentChildProfile: Child?
    var interfaceOverride: InterfaceOverride = .automatic
    var authenticationError: String?
    var successMessage: String?
    var isLoading: Bool = false
    var errorMessage: String?
    /// Set after a cloud sign-up so the UI can reveal the Kids Station PIN.
    var familyBootstrapPIN: String?
    /// Kids unlocked this session via PIN (may be without a parent UI session).
    var kidsSessionUnlocked = false
    /// One-shot: Kids Station should land on the Games tab this appearance.
    var gamesTabRequested = false
    /// Persistent: user is in shared Games mode without a selected child.
    /// Stays true until they pick a kid, go back to Parent, or lock the session.
    var gamesModeActive = false
    /// Where a push notification wants us to go after launch.
    var pendingDeepLink: String?
    /// Set when a notification arrived in foreground/background.
    var lastNotificationRoute: String?
    var showFamilyInbox = false

    /// True when the Firebase SDK is linked and configured with a plist.
    var isCloudEnabled: Bool { cloudSync.isAvailable }

    /// Pull the latest family snapshot (safe no-op when cloud is off).
    func refreshFamilyFromCloud(showStatus: Bool = false) async {
        guard cloudSync.isAvailable else { return }
        if let token = cloudSync.kidsAccessToken, !token.isEmpty {
            await cloudSync.refreshKidsSessionFromCloud(showStatus: showStatus)
        } else {
            await cloudSync.refreshFromCloud(showStatus: showStatus)
        }
    }

    /// Force a hard sync: invalidate fingerprint and re-fetch fresh data from cloud.
    /// Use after migrations or when local data is stale.
    /// Does NOT clear local data, so UI stays stable.
    func forceSyncFromCloud() async {
        guard cloudSync.isAvailable else { return }
        // Invalidate the fingerprint so forceRefreshFromCloud bypasses the cache check
        await cloudSync.invalidateFingerprintAndRefresh()
    }

    var cloudSyncStatus: CloudSyncStatus { cloudSync.status }

    func retryCloudSync() async {
        if let token = cloudSync.kidsAccessToken, !token.isEmpty {
            await cloudSync.refreshKidsSessionFromCloud(showStatus: true)
            return
        }
        do {
            if cloudSync.hasUnsyncedLocalChanges {
                try await cloudSync.pushSnapshot()
            } else {
                await cloudSync.invalidateFingerprintAndRefresh()
            }
        } catch {
            toastError("Couldn’t sync yet. Your changes are saved on this device.")
        }
    }

    init() {
        let storeInstance = LocalFamilyDataStore()
        store = storeInstance
        cloudSync = CloudSyncEngine(store: storeInstance)
        cloudSync.start()
    }

    enum InterfaceOverride: String, CaseIterable, Identifiable {
        case automatic
        case parent
        case kids

        var id: String { rawValue }

        var label: String {
            switch self {
            case .automatic: return "Automatic"
            case .parent: return "Parent Center"
            case .kids: return "Kids Station"
            }
        }
    }

    var isAuthenticated: Bool { store.isAuthenticated }
    var currentFamily: Family? { store.family }
    var currentParent: Parent? { store.parent }
    var familyChildren: [Child] { store.children }

    var isIPad: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    var applicationMode: ApplicationMode {
        if !isAuthenticated {
            // PIN-unlocked kids session (shared iPad / web without parent UI).
            if kidsSessionUnlocked, store.family != nil {
                if currentChildProfile == nil && !gamesModeActive {
                    return .kidsSelection
                }
                return .kidsStation
            }
            return .login
        }
        switch interfaceOverride {
        case .parent:
            return .parentControl
        case .kids:
            if currentChildProfile == nil && !gamesModeActive {
                return .kidsSelection
            }
            return .kidsStation
        case .automatic:
            if isIPad {
                if currentChildProfile == nil && !gamesModeActive {
                    return .kidsSelection
                }
                return .kidsStation
            }
            return .parentControl
        }
    }

    /// Opens the shared Games hub without requiring a kid profile.
    func openGamesHub() {
        currentChildProfile = nil
        gamesTabRequested = true
        gamesModeActive = true
        if !isAuthenticated {
            kidsSessionUnlocked = true
        }
        interfaceOverride = .kids
    }

    /// Kids PIN session (shared device) — not a signed-in parent.
    var isKidsSessionOnly: Bool {
        store.parent?.id == "kids-session"
    }

    /// Kid-facing actions should write to the shared backend first whenever
    /// cloud is available, even if this shared iPad still has a parent session.
    /// Otherwise the iPad sees local changes before the rest of the family does.
    var isKidInteractionActive: Bool {
        isKidsSessionOnly
            || !isAuthenticated
            || interfaceOverride == .kids
            || currentChildProfile != nil
            || gamesModeActive
    }

    func shouldUseCloudForKidAction(cloudAvailable: Bool? = nil) -> Bool {
        (cloudAvailable ?? cloudSync.isAvailable) && isKidInteractionActive
    }

    /// True when opening Parent Center must go through the family Kids PIN.
    private var needsParentGate: Bool {
        isKidsSessionOnly || !isAuthenticated
    }

    /// Requests entry to Parent Center. When a real parent is signed in this
    /// switches immediately; otherwise it returns false so the caller can show
    /// the Kids PIN gate (see `unlockParentAccess`).
    @discardableResult
    func requestParentAccess() -> Bool {
        if needsParentGate {
            return false
        }
        enterParentMode()
        return true
    }

    /// Completes a successful Kids PIN check at the parent gate.
    /// Kids-session identity stays non-owner even after unlocking.
    func unlockParentAccess(pin: String) async -> Bool {
        let ok = await unlockKidsStation(pin: pin)
        if ok {
            enterParentMode()
        }
        return ok
    }

    private func enterParentMode() {
        interfaceOverride = .parent
        currentChildProfile = nil
        gamesModeActive = false
        gamesTabRequested = false
    }

    /// Leaves shared Games mode and returns to Parent Center (or kid picker).
    func exitGamesMode() {
        gamesModeActive = false
        gamesTabRequested = false
        currentChildProfile = nil
        if requestParentAccess() {
            return
        }
        // PIN session: stay unlocked, show kid picker until parent gate passes.
        interfaceOverride = .kids
    }

    /// Unlocks Kids Station with the family PIN (local cache or cloud callable).
    func unlockKidsStation(pin: String) async -> Bool {
        let trimmed = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return false }

        // 1) Local family already on this device
        if let family = store.family, family.settings.kidsStationPIN == trimmed {
            kidsSessionUnlocked = true
            interfaceOverride = .kids
            currentChildProfile = nil
            return true
        }

        // 2) Cloud lookup (works without parent password when functions are deployed)
        guard isCloudEnabled else { return false }
        do {
            let ok = try await cloudSync.openKidsSession(pin: trimmed)
            if ok {
                kidsSessionUnlocked = true
                interfaceOverride = .kids
                currentChildProfile = nil
                return true
            }
            return false
        } catch {
            #if DEBUG
            print("[KidsPIN] unlock failed: \(error.localizedDescription)")
            #endif
            return false
        }
    }

    func lockKidsSession() {
        kidsSessionUnlocked = false
        currentChildProfile = nil
        gamesModeActive = false
        gamesTabRequested = false
        interfaceOverride = .automatic
    }

    /// Routes from a push notification tap (or local notification).
    func handleNotificationRoute(_ route: String?) {
        lastNotificationRoute = route
        guard let route, isAuthenticated || kidsSessionUnlocked else {
            pendingDeepLink = route
            return
        }
        applyDeepLink(route)
    }

    func applyDeepLink(_ route: String) {
        if route == "kids" {
            interfaceOverride = .kids
            currentChildProfile = nil
            return
        }
        guard requestParentAccess() else {
            pendingDeepLink = route
            return
        }
        pendingDeepLink = nil
        switch route {
        case "inbox":
            showFamilyInbox = true
        case "approvals", "today":
            toastInfo("Open Today to review approvals")
        case "rewards":
            toastInfo("Open Rewards to review requests")
        default:
            break
        }
    }

    func selectChildProfile(_ child: Child) {
        currentChildProfile = child
        gamesModeActive = false
        gamesTabRequested = false
    }

    func clearChildProfile() {
        currentChildProfile = nil
        // Keep gamesModeActive — user may still be browsing Games.
    }

    /// Signs up a new family. Uses Firebase when configured (cloud account,
    /// remote family bootstrap, all starter content pushed up), otherwise falls
    /// back to the local-only store so the prototype keeps working unchanged.
    func signUp(
        familyName: String,
        parentName: String,
        email: String,
        password: String,
        completion: (() -> Void)? = nil
    ) {
        authenticationError = nil
        familyBootstrapPIN = nil
        Task { @MainActor in
            if cloudSync.isAvailable {
                do {
                    isLoading = true
                    defer { isLoading = false }
                    let pin = try await cloudSync.signUp(
                        email: email,
                        password: password,
                        familyName: familyName,
                        parentName: parentName
                    )
                    familyBootstrapPIN = pin
                    guard store.isAuthenticated else {
                        authenticationError = "Account created but your family did not load. Try signing in."
                        return
                    }
                    completion?()
                    await registerForPushWhenCloudEnabled()
                } catch {
                    authenticationError = friendlyAuthError(error)
                }
            } else {
                do {
                    try store.signUp(
                        familyName: familyName,
                        parentName: parentName,
                        email: email,
                        password: password
                    )
                    completion?()
                } catch {
                    authenticationError = friendlyAuthError(error)
                }
            }
        }
    }

    /// Signs in an existing account. With Firebase this pulls the family down
    /// from the cloud — which is exactly what lets an existing user switch
    /// devices and keep their data.
    func signIn(
        email: String,
        password: String,
        completion: (() -> Void)? = nil
    ) {
        authenticationError = nil
        Task { @MainActor in
            if cloudSync.isAvailable {
                do {
                    isLoading = true
                    defer { isLoading = false }
                    try await cloudSync.signIn(email: email, password: password)
                    // Only dismiss the sheet when a family is actually loaded.
                    guard store.isAuthenticated else {
                        authenticationError = "Sign-in did not finish loading your family. Please try again."
                        return
                    }
                    completion?()
                    await registerForPushWhenCloudEnabled()
                } catch {
                    #if DEBUG
                    print("[Auth] signIn UI error: \(error.localizedDescription)")
                    #endif
                    authenticationError = friendlyAuthError(error)
                }
            } else {
                do {
                    try store.signIn(email: email, password: password)
                    guard store.isAuthenticated else {
                        authenticationError = "Sign-in did not finish loading your family. Please try again."
                        return
                    }
                    completion?()
                } catch {
                    authenticationError = friendlyAuthError(error)
                }
            }
        }
    }

    /// Join an existing family using a shared family code.
    /// Cloud path: co-parent creates their own Firebase account and attaches
    /// to the existing family. Local fallback only when Firebase is absent.
    func joinWithCode(
        code: String,
        email: String,
        password: String,
        completion: (() -> Void)? = nil
    ) {
        authenticationError = nil
        Task { @MainActor in
            if cloudSync.isAvailable {
                do {
                    isLoading = true
                    defer { isLoading = false }
                    // Founder/test account is always allowed (payments not live yet).
                    // Premium is checked against the *current* family only after owner check.
                    let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isPremium = (store.family?.settings.plan ?? "free") != "free"
                    guard KiddoPlan.canJoinWithCode(email: trimmedEmail, isPremium: isPremium) else {
                        authenticationError = KiddoPlan.upgradePrompt(for: .joinFamily)
                        return
                    }
                    try await cloudSync.joinFamilyWithCode(
                        code: code,
                        email: trimmedEmail,
                        password: password
                    )
                    completion?()
                    await registerForPushWhenCloudEnabled()
                } catch {
                    authenticationError = friendlyAuthError(error)
                }
            } else {
                do {
                    try store.joinFamily(withCode: code, email: email, password: password)
                    completion?()
                } catch {
                    authenticationError = friendlyAuthError(error)
                }
            }
        }
    }

    func signOut() {
        showFamilyInbox = false
        pendingDeepLink = nil
        currentChildProfile = nil
        gamesModeActive = false
        gamesTabRequested = false
        interfaceOverride = .automatic
        familyBootstrapPIN = nil
        authenticationError = nil
        successMessage = nil
        isLoading = false
        cloudSync.signOut()
        #if canImport(FirebaseFunctions) && canImport(FirebaseMessaging) && canImport(FirebaseCore)
        Task { @MainActor in
            await NotificationService.shared.unregisterToken()
        }
        #endif
    }

    /// Clears auth-sheet messages so a failed Sign in does not reappear when
    /// the user opens Create family or Join.
    func clearAuthMessages() {
        authenticationError = nil
        successMessage = nil
    }

    /// After a successful cloud sign-in/sign-up, request notification
    /// permission and upload this device's FCM token. Runs on the main actor
    /// so NotificationService (which is @MainActor) can be touched safely.
    private func registerForPushWhenCloudEnabled() async {
        #if canImport(UserNotifications)
        let granted = await NotificationService.shared.requestAuthorizationIfNeeded()
        if granted {
            await NotificationService.shared.uploadTokenIfNeeded()
        }
        #endif
    }

    /// Sends a password reset email via Firebase.
    func sendPasswordReset(email: String) {
        authenticationError = nil
        successMessage = nil
        Task { @MainActor in
            do {
                try await cloudSync.sendPasswordReset(email: email)
                successMessage = "Password reset email sent. Check your inbox."
            } catch {
                authenticationError = friendlyAuthError(error)
            }
        }
    }

    /// Maps low-level auth errors to friendly, actionable messages.
    private func friendlyAuthError(_ error: Error) -> String {
        if let firebaseError = error as? FirebaseError {
            return firebaseError.errorDescription ?? "Something went wrong. Please try again."
        }
        let message = error.localizedDescription.lowercased()
        if message.contains("already") {
            return "An account with this email already exists. Try signing in instead."
        }
        if message.contains("wrong") || message.contains("invalid") || message.contains("incorrect") {
            return "Email or password is incorrect."
        }
        if message.contains("network") || message.contains("offline") || message.contains("internet")
            || message.contains("unavailable") || message.contains("connectivity") {
            return "Can't reach the cloud right now. Check your connection and try again."
        }
        if message.contains("too many") {
            return "Too many attempts. Please wait a moment and try again."
        }
        return error.localizedDescription
    }

    func child(id: String) -> Child? {
        store.children.first { $0.id == id }
    }

    /// Submit a mission. Kid-facing sessions write via cloud callables first so
    /// every parent device sees the completion from the same source of truth.
    func submitMission(taskId: String, childId: String, completedAt: Date = Date()) async throws {
        guard let familyId = store.family?.id else {
            throw FirebaseError.invalidFamily
        }
        if shouldUseCloudForKidAction() {
            let cloudCompletion = try await cloudSync.submitTaskCompletion(
                familyId: familyId,
                taskId: taskId,
                childId: childId,
                completedAt: completedAt
            )
            store.recordCloudSubmittedCompletion(
                id: cloudCompletion.id,
                taskId: taskId,
                childId: childId,
                status: cloudCompletion.status,
                pointsAwarded: cloudCompletion.pointsAwarded,
                completedAt: completedAt
            )
            await refreshFamilyFromCloud()
            return
        }
        _ = try store.submitCompletion(
            taskId: taskId,
            childId: childId,
            completedAt: completedAt
        )
    }

    /// Request a reward. Same split as `submitMission`.
    @discardableResult
    func requestReward(rewardId: String, childId: String) async throws -> RewardClaim {
        guard let familyId = store.family?.id else {
            throw FirebaseError.invalidFamily
        }
        if shouldUseCloudForKidAction() {
            let claimId = try await cloudSync.claimReward(
                familyId: familyId,
                rewardId: rewardId,
                childId: childId
            )
            if let local = store.recordCloudRewardClaim(id: claimId, rewardId: rewardId, childId: childId) {
                await refreshFamilyFromCloud()
                return local
            }
            await refreshFamilyFromCloud()
            return RewardClaim(familyId: familyId, rewardId: rewardId, childId: childId)
        }
        return try store.claimReward(rewardId: rewardId, childId: childId)
    }

    // MARK: - Parent approvals

    /// Commits the decision to the server before reporting success so every
    /// client receives the same completion state and point balance.
    func approveMission(_ completion: TaskCompletion, message: String? = nil) async throws {
        guard let familyId = store.family?.id else { throw FirebaseError.invalidFamily }
        if cloudSync.isAvailable {
            try await cloudSync.approveTaskCompletion(
                familyId: familyId,
                completion: completion,
                task: task(id: completion.taskId),
                message: message
            )
            // The callable has committed before returning. Refresh in the
            // background so approvals stay responsive; the family listener
            // and queued-refresh guard reconcile rapid consecutive actions.
            Task { await refreshFamilyFromCloud() }
            return
        }
        try store.approveCompletion(completion.id, message: message)
    }

    func rejectMission(_ completion: TaskCompletion, reason: String) async throws {
        guard let familyId = store.family?.id else { throw FirebaseError.invalidFamily }
        if cloudSync.isAvailable {
            try await cloudSync.rejectTaskCompletion(
                familyId: familyId,
                completionId: completion.id,
                reason: reason
            )
            Task { await refreshFamilyFromCloud() }
            return
        }
        try store.rejectCompletion(completion.id, reason: reason)
    }

    func approveRewardRequest(_ claim: RewardClaim, message: String? = nil) async throws {
        guard let familyId = store.family?.id else { throw FirebaseError.invalidFamily }
        if cloudSync.isAvailable {
            try await cloudSync.approveRewardClaim(
                familyId: familyId,
                claim: claim,
                reward: reward(id: claim.rewardId),
                message: message
            )
            await refreshFamilyFromCloud()
            return
        }
        try store.approveClaim(claim.id, message: message)
    }

    func rejectRewardRequest(_ claim: RewardClaim, reason: String) async throws {
        guard let familyId = store.family?.id else { throw FirebaseError.invalidFamily }
        if cloudSync.isAvailable {
            try await cloudSync.rejectRewardClaim(
                familyId: familyId,
                claimId: claim.id,
                reason: reason
            )
            await refreshFamilyFromCloud()
            return
        }
        try store.rejectClaim(claim.id, reason: reason)
    }

    func task(id: String) -> KiddoTask? {
        store.tasks.first { $0.id == id }
    }

    func reward(id: String) -> Reward? {
        store.rewards.first { $0.id == id }
    }

    func presentError(_ error: Error) {
        errorMessage = error.localizedDescription
    }

    func clearError() {
        errorMessage = nil
    }

    /// Toast helpers so feature code stays short.
    func toastSuccess(_ message: String) {
        ToastCenter.shared.success(message)
    }

    func toastError(_ message: String) {
        ToastCenter.shared.error(message)
    }

    func toastInfo(_ message: String) {
        ToastCenter.shared.info(message)
    }

    func toastSuccessUndo(_ message: String, action: @escaping () -> Void) {
        ToastCenter.shared.successUndo(message, action: action)
    }
}

enum ApplicationMode {
    case login
    case parentControl
    case kidsSelection
    case kidsStation
}
