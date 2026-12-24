import Foundation
import CryptoKit
import Observation

#if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
import FirebaseCore
import FirebaseAuth
import FirebaseFirestore
import FirebaseFunctions
#endif

/// Current cloud connectivity state, surfaced to the UI.
enum CloudSyncStatus: Equatable {
    case unavailable
    case signedOut
    case signedIn
    case syncing
    case pending
    case error(String)

    var isSignedIn: Bool {
        switch self {
        case .signedIn, .syncing, .pending, .error:
            return true
        default:
            return false
        }
    }
}

/// Drives Firebase Authentication + Firestore synchronization for a family.
///
/// Invariants that prevent data loss:
/// 1. Local unpushed work is never overwritten by a cloud pull.
/// 2. Point balances are server-authoritative during full snapshot pushes.
/// 3. Push failures are visible and retried (never silently dropped).
/// 4. Local deletes are tombstoned, pushed to the server, then acknowledged.
/// 5. A co-parent can join via family code with their own email/password.
@MainActor
@Observable
final class CloudSyncEngine {
    let inbox = FamilyInbox()
    private unowned let store: LocalFamilyDataStore

    private var familyListener: Any?
    private var refreshTask: Task<Void, Never>?
    private var kidsRefreshTask: Task<Void, Never>?
    private var pendingPush: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var isRefreshing = false
    private var refreshQueuedWhileBusy = false
    private var isRefreshingKids = false
    private var isPushing = false
    /// Set when a push is requested while one is already in flight. Without this,
    /// concurrent local edits (e.g. approving several missions in a row) were
    /// silently dropped and then marked synced — leaving cloud one approval behind.
    private var pushQueuedWhileBusy = false
    private var pushRetryAttempt = 0
    private var lastFetchedFingerprint: String?

    /// True when local mutations exist that have not been acknowledged by a
    /// successful push. Never apply a cloud pull over this state.
    var hasUnsyncedLocalChanges: Bool { store.hasPendingPush }

    /// True when the Firebase SDK is linked AND the app was configured with a
    /// GoogleService-Info.plist at launch.
    var isAvailable: Bool {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        return FirebaseApp.app() != nil
        #else
        return false
        #endif
    }

    /// True when an account is signed in with Firebase Auth.
    var isSignedIn: Bool {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        return Auth.auth().currentUser != nil
        #else
        return false
        #endif
    }

    /// Current sync status, observable by the UI.
    private(set) var status: CloudSyncStatus = .unavailable

    /// HMAC token from `openKidsSession` — used for wishlist callables when
    /// there is no parent Firebase Auth session (shared iPad PIN unlock).
    private(set) var kidsAccessToken: String?

    /// Wishlist flag returned by `openKidsSession` (mirrors family settings).
    private(set) var kidsSessionWishlistEnabled: Bool = false

    init(store: LocalFamilyDataStore) {
        self.store = store
        if let family = store.family, let parent = store.parent {
            inbox.activate(familyID: family.id, parentID: parent.id)
        }
    }

    // MARK: - Lifecycle

    func start() {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        guard isAvailable else {
            status = .unavailable
            return
        }
        store.onLocalChanges = { [weak self] in
            Task { @MainActor [weak self] in
                self?.schedulePush()
            }
        }
        status = Auth.auth().currentUser == nil ? .signedOut : .signedIn
        if Auth.auth().currentUser != nil {
            Task { [weak self] in
                await self?.autoRestoreIfPossible()
            }
        }
        #else
        status = .unavailable
        #endif
    }

    /// Restores a previously signed-in Firebase user.
    ///
    /// If local work is still pending a push, it is pushed FIRST so a relaunch
    /// can never clobber un-synced edits with a stale cloud snapshot.
    func autoRestoreIfPossible() async {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        guard isAvailable, let user = Auth.auth().currentUser else {
            status = isAvailable ? .signedOut : .unavailable
            return
        }
        do {
            if store.family != nil, hasUnsyncedLocalChanges {
                status = .pending
                do {
                    try await pushSnapshotAndWait()
                } catch {
                    // Keep local work; still wire listeners so we can retry later.
                    startListening()
                    startPeriodicRefresh()
                    scheduleRetryPush()
                    status = .error(error.localizedDescription)
                    return
                }
            }
            let snapshot = try await fetchSnapshot(uid: user.uid, email: user.email ?? "")
            if hasUnsyncedLocalChanges {
                // Push reported success but local is dirty again (raced edit).
                // Keep local; do not apply remote over it.
                status = .pending
                startListening()
                startPeriodicRefresh()
                return
            }
            applyFromCloud(snapshot)
            startListening()
            startPeriodicRefresh()
            status = .signedIn
        } catch {
            // Fetch failed. If we have usable local family data, keep it and
            // retry instead of signing the parent out (that caused data loss).
            if store.family != nil {
                startListening()
                startPeriodicRefresh()
                if hasUnsyncedLocalChanges {
                    scheduleRetryPush()
                    status = .pending
                } else {
                    status = .error(error.localizedDescription)
                }
                return
            }
            try? Auth.auth().signOut()
            status = .signedOut
        }
        #endif
    }

    // MARK: - Auth (email + password)

    func signUp(email: String, password: String, familyName: String, parentName: String) async throws -> String {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }

        let uid: String
        let createdUser: FirebaseAuth.User?
        do {
            let authResult = try await Auth.auth().createUser(withEmail: email, password: password)
            uid = authResult.user.uid
            createdUser = authResult.user
        } catch {
            // Account already exists (common after Reset all data, which wipes
            // family docs but leaves the Firebase Auth user). Recover by signing
            // in — signIn re-bootstraps a family if the docs are gone.
            if Self.isEmailAlreadyInUse(error) {
                try await signIn(email: email, password: password)
                return store.family?.settings.kidsStationPIN ?? FamilySettings.randomPIN()
            }
            throw error
        }

        // Email confirmation (anti-spam / security). Parent still gets a local
        // family immediately; cloud features stay available after they confirm.
        if let createdUser, !createdUser.isEmailVerified, !KiddoPlan.isOwner(email: email) {
            do {
                try await createdUser.sendEmailVerification()
            } catch {
                #if DEBUG
                print("[Auth] sendEmailVerification failed: \(error.localizedDescription)")
                #endif
            }
        }

        let callResult = try await Functions.functions()
            .httpsCallable("bootstrapFamily")
            .call([
                "familyName": familyName,
                "displayName": parentName,
                "email": email,
            ])
        guard let data = callResult.data as? [String: Any],
              let familyId = data["familyId"] as? String else {
            throw FirebaseError.operationFailed("Family bootstrap failed")
        }
        let pin = (data["kidsStationPIN"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? FamilySettings.randomPIN()
        let familyCode = data["familyCode"] as? String

        try store.seedLocalFamilyAfterCloudBootstrap(
            familyId: familyId,
            parentId: uid,
            familyName: familyName,
            parentName: parentName,
            email: email
        )

        store.family?.settings.kidsStationPIN = pin
        if let familyCode, let family = store.family {
            family.familyCode = familyCode
        }
        store.family?.updatedAt = Date()

        try await pushSnapshotAndWait()
        store.markPushAcknowledged()
        startListening()
        startPeriodicRefresh()
        status = .signedIn
        return pin
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    /// Signs in an existing account.
    ///
    /// Always ends with a loaded local family, or throws. Never returns
    /// success while the store is unauthenticated — that dismissed the sheet
    /// and bounced the user back to Welcome.
    func signIn(email: String, password: String) async throws {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        #if DEBUG
        print("[Auth] signIn begin")
        #endif
        do {
            _ = try await Auth.auth().signIn(withEmail: email, password: password)
            #if DEBUG
            print("[Auth] Firebase Auth ok")
            #endif
        } catch {
            #if DEBUG
            print("[Auth] Firebase Auth failed: \(error.localizedDescription)")
            #endif
            throw FirebaseError.invalidCredentials
        }
        guard let user = Auth.auth().currentUser else {
            throw FirebaseError.notAuthenticated
        }
        let uid = user.uid

        // Require confirmed email before entering Parent Center (anti-spam).
        // Founder/test accounts skip the gate so real-device QA isn't blocked
        // when Firebase email templates aren't configured yet.
        if !user.isEmailVerified, !KiddoPlan.isOwner(email: email) {
            do {
                try await user.sendEmailVerification()
            } catch {
                // Don't claim an email was sent when Firebase rejected the request
                // (template missing, rate limit, network).
                throw FirebaseError.operationFailed(
                    "Couldn’t send the confirmation email. Check spam, or try again in a few minutes."
                )
            }
            throw FirebaseError.emailNotVerified
        }

        // Keep unpushed local work when we have a family; never block restore
        // when local is empty (post-reset) — cloud must win in that case.
        if store.family != nil, hasUnsyncedLocalChanges {
            #if DEBUG
            print("[Auth] pushing dirty local work before pull")
            #endif
            try? await pushSnapshotAndWait()
        }

        let snapshot: FamilySnapshot
        do {
            snapshot = try await fetchSnapshot(uid: uid, email: email)
            #if DEBUG
            print("[Auth] fetched family=\(snapshot.family.id) kids=\(snapshot.children.count) tasks=\(snapshot.tasks.count)")
            #endif
        } catch {
            #if DEBUG
            print("[Auth] fetch failed: \(error.localizedDescription)")
            #endif
            // Only recreate family docs when they are actually missing/unreadable.
            // A network blip must NOT create a duplicate family.
            if Self.isMissingCloudFamily(error) {
                #if DEBUG
                print("[Auth] missing cloud family — rebootstrap")
                #endif
                try await rebootstrapFamilyAfterMissingDocs(
                    uid: uid,
                    email: email,
                    reason: error.localizedDescription
                )
                startListening()
                startPeriodicRefresh()
                status = .signedIn
                guard store.isAuthenticated else {
                    throw FirebaseError.operationFailed("Could not restore your family. Try again.")
                }
                #if DEBUG
                print("[Auth] rebootstrap done family=\(store.family?.id ?? "nil")")
                #endif
                return
            }
            throw error
        }

        if store.family == nil || !hasUnsyncedLocalChanges {
            applyFromCloud(snapshot)
        } else {
            // Still dirty after push attempt — keep local, but only succeed
            // if this device actually has a signed-in family to show.
            #if DEBUG
            print("[Auth] still dirty after push; keeping local")
            #endif
            startListening()
            startPeriodicRefresh()
            status = .pending
            guard store.isAuthenticated else {
                throw FirebaseError.operationFailed(
                    "Could not finish sign-in. Check your connection and try again."
                )
            }
            return
        }

        startListening()
        startPeriodicRefresh()
        status = .signedIn
        guard store.isAuthenticated else {
            throw FirebaseError.operationFailed("Sign-in did not load your family. Try again.")
        }
        #if DEBUG
        print("[Auth] signIn success family=\(store.family?.id ?? "nil")")
        #endif
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    /// Recreates family + parent docs for an Auth user whose cloud family was
    /// deleted or is unreadable.
    ///
    /// Uses `forceNewFamily: true` so the server always issues a brand-new
    /// familyId and wipes leftover docs for the previous family. Reusing the
    /// old id after a partial reset is what caused old kids/tasks to resurrect
    /// and duplicate next to newly created ones.
    private func rebootstrapFamilyAfterMissingDocs(uid: String, email: String, reason: String = "") async throws {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        #if DEBUG
        print("[Auth] rebootstrap start")
        #endif
        let displayName = store.parent?.displayName ?? "Parent"
        let familyName = store.family?.name ?? "Our family"
        store.clearSyncMeta()
        store.deleteAllLocalData()

        let callResult = try await Functions.functions()
            .httpsCallable("bootstrapFamily")
            .call([
                "familyName": familyName,
                "displayName": displayName,
                "email": email,
                "forceNewFamily": true,
            ])
        guard let data = callResult.data as? [String: Any],
              let familyId = data["familyId"] as? String else {
            #if DEBUG
            print("[Auth] bootstrapFamily bad response")
            #endif
            throw FirebaseError.operationFailed("Could not restore your family. Try again.")
        }
        let pin = (data["kidsStationPIN"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? FamilySettings.randomPIN()
        let familyCode = data["familyCode"] as? String
        #if DEBUG
        print("[Auth] bootstrapFamily ok")
        #endif

        try store.seedLocalFamilyAfterCloudBootstrap(
            familyId: familyId,
            parentId: uid,
            familyName: familyName,
            parentName: displayName,
            email: email
        )
        store.family?.settings.kidsStationPIN = pin
        if let familyCode, let family = store.family {
            family.familyCode = familyCode
        }
        try await pushSnapshotAndWait()
        store.markPushAcknowledged()
        #endif
    }

    private static func isEmailAlreadyInUse(_ error: Error) -> Bool {
        let nsError = error as NSError
        // FIRAuthErrorCodeEmailAlreadyInUse = 17007
        if nsError.domain.contains("FIRAuthErrorDomain"), nsError.code == 17007 {
            return true
        }
        let message = error.localizedDescription.lowercased()
        return message.contains("already in use")
            || message.contains("already exists")
            || message.contains("email address is already")
    }

    private static func isMissingCloudFamily(_ error: Error) -> Bool {
        if let firebaseError = error as? FirebaseError {
            switch firebaseError {
            case .documentNotFound, .invalidFamily:
                return true
            default:
                return false
            }
        }
        let nsError = error as NSError
        // Firestore not-found
        if nsError.domain.contains("FIRFirestoreErrorDomain"), nsError.code == 5 {
            return true
        }
        let message = error.localizedDescription.lowercased()
        return message.contains("no document")
            || message.contains("document not found")
            || message.contains("not found")
    }

    /// Co-parent joins an existing cloud family with their own Firebase account.
    func joinFamilyWithCode(code: String, email: String, password: String) async throws {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }

        // Create the co-parent account if needed, then sign in.
        do {
            _ = try await Auth.auth().createUser(withEmail: email, password: password)
        } catch {
            // Account may already exist — fall through to sign-in.
        }
        do {
            _ = try await Auth.auth().signIn(withEmail: email, password: password)
        } catch {
            throw FirebaseError.invalidCredentials
        }
        guard Auth.auth().currentUser != nil else {
            throw FirebaseError.notAuthenticated
        }

        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let result = try await Functions.functions()
            .httpsCallable("joinFamilyWithCode")
            .call(["familyCode": normalized])
        guard let data = result.data as? [String: Any],
              let familyId = data["familyId"] as? String else {
            throw FirebaseError.operationFailed("Join failed")
        }

        // Fresh co-parent join: local store should become the cloud family.
        // Drop any unrelated local cache so the pull is authoritative.
        store.clearSyncMeta()
        store.deleteAllLocalData()

        let snapshot = try await fetchSnapshot(
            uid: Auth.auth().currentUser?.uid ?? "",
            email: email
        )
        _ = familyId
        applyFromCloud(snapshot)
        startListening()
        startPeriodicRefresh()
        status = .signedIn
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    func signOut() {
        inbox.reset()
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        if isAvailable {
            try? Auth.auth().signOut()
        }
        #endif
        #if canImport(FirebaseFirestore)
        (familyListener as? ListenerRegistration)?.remove()
        #endif
        familyListener = nil
        refreshTask?.cancel()
        refreshTask = nil
        clearKidsSessionAuth()
        kidsRefreshTask?.cancel()
        kidsRefreshTask = nil
        pendingPush?.cancel()
        pendingPush = nil
        retryTask?.cancel()
        retryTask = nil
        lastFetchedFingerprint = nil
        pushRetryAttempt = 0
        isRefreshing = false
        isPushing = false
        store.signOut()
        status = isAvailable ? .signedOut : .unavailable
    }

    /// Keeps the server-side kidsPins index in sync after a parent changes the PIN.
    func syncKidsPINIndex(pin: String, previousPin: String? = nil) async throws {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { return }
        var payload: [String: Any] = ["pin": pin]
        if let previousPin, !previousPin.isEmpty, previousPin != pin {
            payload["previousPin"] = previousPin
        }
        _ = try await Functions.functions()
            .httpsCallable("updateKidsStationPIN")
            .call(payload)
        #endif
    }

    /// Kids PIN unlock: pulls a family snapshot via `openKidsSession` without
    /// requiring the parent password (shared iPad).
    func openKidsSession(pin: String) async throws -> Bool {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { return false }
        let result = try await Functions.functions()
            .httpsCallable("openKidsSession")
            .call(["pin": pin])
        guard let data = result.data as? [String: Any],
              let familyId = data["familyId"] as? String else {
            return false
        }
        // Decode snapshot pieces into the local store so Kids UI can run.
        try applyKidsSessionPayload(data, familyId: familyId)
        startKidsSessionRefresh()
        return true
        #else
        return false
        #endif
    }

    private func applyKidsSessionPayload(_ data: [String: Any], familyId: String) throws {
        #if canImport(FirebaseFirestore)
        func decodeList<T: Decodable>(_ type: T.Type, key: String) -> [T] {
            guard let arr = data[key] as? [[String: Any]] else { return [] }
            return arr.compactMap { dict in
                try? decodeJSON(type, from: dict)
            }
        }
        guard var familyDict = data["family"] as? [String: Any] else {
            throw FirebaseError.invalidFamily
        }
        familyDict["id"] = familyId
        let family = try decodeJSON(Family.self, from: familyDict)
        let children = decodeList(Child.self, key: "children")
        let tasks = decodeList(KiddoTask.self, key: "tasks")
        let completions = decodeList(TaskCompletion.self, key: "completions")
        let rewards = decodeList(Reward.self, key: "rewards")
        let claims = decodeList(RewardClaim.self, key: "claims")
        let transactions = decodeList(PointTransaction.self, key: "transactions")
        let achievements = decodeList(Achievement.self, key: "achievements")
        let wishlistItems = decodeList(WishlistItem.self, key: "wishlistItems")
        let wishlistEnabled = (data["wishlistEnabled"] as? Bool)
            ?? family.settings.enableWishlist
        kidsAccessToken = data["kidsAccessToken"] as? String
        kidsSessionWishlistEnabled = wishlistEnabled

        // Lightweight parent shell so the store treats the device as signed-in
        // for kids-only mutations (completions/claims need a family, not a real UID).
        let parent = Parent(
            id: "kids-session",
            email: "",
            displayName: "Kids Station",
            familyId: familyId,
            role: .kidsSession,
            lastSignInAt: Date()
        )
        let snapshot = FamilySnapshot(
            family: family,
            parent: parent,
            passwordHash: "",
            passwordSalt: "",
            children: children,
            tasks: tasks,
            completions: completions,
            rewards: rewards,
            claims: claims,
            transactions: transactions,
            achievements: achievements,
            wishlistItems: wishlistItems
        )
        inbox.reset()
        store.clearSyncMeta()
        store.applyRemote(snapshot)
        store.markPushAcknowledged()
        #endif
    }

    func refreshKidsSessionFromCloud(showStatus: Bool = false) async {
        #if canImport(FirebaseFunctions) && canImport(FirebaseFirestore)
        guard isAvailable,
              let token = kidsAccessToken,
              !token.isEmpty,
              !isRefreshingKids else { return }
        isRefreshingKids = true
        defer { isRefreshingKids = false }
        if showStatus { status = .syncing }
        do {
            let result = try await Functions.functions()
                .httpsCallable("refreshKidsSession")
                .call(["kidsAccessToken": token])
            guard let data = result.data as? [String: Any],
                  let familyId = data["familyId"] as? String else {
                throw FirebaseError.invalidFamily
            }
            try applyKidsSessionPayload(data, familyId: familyId)
            status = .signedIn
        } catch {
            status = .error(error.localizedDescription)
            #if DEBUG
            print("[KidsPIN] refresh failed: \(error.localizedDescription)")
            #endif
        }
        #endif
    }

    // MARK: - Kid/parent mission + reward callables (cloud source of truth)

    /// Submit a task completion for the family (parent Auth or kids HMAC token).
    @discardableResult
    func submitTaskCompletion(
        familyId: String,
        taskId: String,
        childId: String,
        completedAt: Date = Date()
    ) async throws -> (id: String, status: String, pointsAwarded: Int?) {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        let write = inbox.beginWrite()
        var localEvents: [String] = []
        defer { inbox.finishWrite(write, ignoring: localEvents) }
        let payload = wishlistCallablePayload(familyId: familyId, childId: childId)
        var body = payload
        body["taskId"] = taskId
        body["completedAt"] = ISO8601DateFormatter().string(from: completedAt)
        // The server derives the family-local occurrence key from this, so it
        // reaches the same verdict as this device's Kids Station.
        body["timezone"] = TimeZone.current.identifier
        let result = try await Functions.functions()
            .httpsCallable("submitTaskCompletion")
            .call(body)
        let data = result.data as? [String: Any]
        if let id = data?["completionId"] as? String {
            switch data?["status"] as? String {
            case "APPROVED": localEvents = ["taskApproved:\(id)"]
            case "COMPLETED": localEvents = ["taskAutoCompleted:\(id)"]
            default: localEvents = ["taskSubmitted:\(id)"]
            }
        }
        return (
            data?["completionId"] as? String ?? UUID().uuidString,
            data?["status"] as? String ?? "AWAITING_APPROVAL",
            data?["pointsAwarded"] as? Int
        )
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    /// Request a reward claim (parent Auth or kids HMAC token).
    @discardableResult
    func claimReward(familyId: String, rewardId: String, childId: String) async throws -> String {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        let write = inbox.beginWrite()
        var localEvents: [String] = []
        defer { inbox.finishWrite(write, ignoring: localEvents) }
        var body = wishlistCallablePayload(familyId: familyId, childId: childId)
        body["rewardId"] = rewardId
        let result = try await Functions.functions()
            .httpsCallable("claimReward")
            .call(body)
        let data = result.data as? [String: Any]
        let id = data?["claimId"] as? String ?? UUID().uuidString
        localEvents = ["rewardClaimed:\(id)"]
        return id
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    func approveTaskCompletion(
        familyId: String,
        completion: TaskCompletion,
        task: KiddoTask?,
        message: String?
    ) async throws {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        let write = inbox.beginWrite()
        var localEvents: [String] = []
        defer { inbox.finishWrite(write, ignoring: localEvents) }
        var payload: [String: Any] = [
            "familyId": familyId,
            "completionId": completion.id,
            "taskId": completion.taskId,
            "childId": completion.childId,
            "pointValue": task?.pointValue ?? 0,
            "taskName": task?.name ?? "",
        ]
        if let message, !message.isEmpty {
            payload["message"] = message
        }
        _ = try await Functions.functions()
            .httpsCallable("approveTaskCompletion")
            .call(payload)
        localEvents = ["taskApproved:\(completion.id)"]
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    func adjustChildPoints(
        familyId: String,
        childId: String,
        amount: Int?,
        targetBalance: Int?,
        reason: String
    ) async throws {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        let write = inbox.beginWrite()
        var localEvents: [String] = []
        defer { inbox.finishWrite(write, ignoring: localEvents) }
        var payload: [String: Any] = ["familyId": familyId, "childId": childId, "reason": reason]
        if let amount { payload["amount"] = amount }
        if let targetBalance { payload["targetBalance"] = targetBalance }
        let result = try await Functions.functions().httpsCallable("adjustChildPoints").call(payload)
        if let id = (result.data as? [String: Any])?["transactionId"] as? String {
            localEvents = ["pointsAdjusted:\(id)"]
        }
        await invalidateFingerprintAndRefresh()
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    func rejectTaskCompletion(familyId: String, completionId: String, reason: String) async throws {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        let write = inbox.beginWrite()
        var localEvents: [String] = []
        defer { inbox.finishWrite(write, ignoring: localEvents) }
        _ = try await Functions.functions()
            .httpsCallable("rejectTaskCompletion")
            .call([
                "familyId": familyId,
                "completionId": completionId,
                "reason": reason,
            ])
        localEvents = ["taskRejected:\(completionId)"]
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    func approveRewardClaim(
        familyId: String,
        claim: RewardClaim,
        reward: Reward?,
        message: String?
    ) async throws {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        let write = inbox.beginWrite()
        var localEvents: [String] = []
        defer { inbox.finishWrite(write, ignoring: localEvents) }
        var payload: [String: Any] = [
            "familyId": familyId,
            "claimId": claim.id,
            "rewardId": claim.rewardId,
            "childId": claim.childId,
            "pointCost": reward?.pointCost ?? 0,
            "rewardName": reward?.name ?? "",
        ]
        if let message, !message.isEmpty {
            payload["message"] = message
        }
        _ = try await Functions.functions()
            .httpsCallable("approveRewardClaim")
            .call(payload)
        localEvents = ["rewardApproved:\(claim.id)"]
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    func rejectRewardClaim(familyId: String, claimId: String, reason: String) async throws {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        let write = inbox.beginWrite()
        var localEvents: [String] = []
        defer { inbox.finishWrite(write, ignoring: localEvents) }
        _ = try await Functions.functions()
            .httpsCallable("rejectRewardClaim")
            .call([
                "familyId": familyId,
                "claimId": claimId,
                "reason": reason,
            ])
        localEvents = ["rewardRejected:\(claimId)"]
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    // MARK: - Wishlist callables

    /// Clears the kids-session token (parent sign-in/out path).
    func clearKidsSessionAuth() {
        kidsAccessToken = nil
        kidsSessionWishlistEnabled = false
        kidsRefreshTask?.cancel()
        kidsRefreshTask = nil
    }

    private func wishlistCallablePayload(
        familyId: String,
        childId: String? = nil,
        itemId: String? = nil
    ) -> [String: Any] {
        var payload: [String: Any] = ["familyId": familyId]
        if let childId { payload["childId"] = childId }
        if let itemId { payload["itemId"] = itemId }
        #if canImport(FirebaseAuth)
        // Prefer parent Auth when present; otherwise attach the kids HMAC token.
        if Auth.auth().currentUser == nil, let token = kidsAccessToken, !token.isEmpty {
            payload["kidsAccessToken"] = token
        }
        #else
        if let token = kidsAccessToken, !token.isEmpty {
            payload["kidsAccessToken"] = token
        }
        #endif
        return payload
    }

    /// Kid/parent add — NEVER touches points. Returns the server document id.
    @discardableResult
    func addWishlistItem(
        familyId: String,
        childId: String,
        title: String,
        message: String,
        occasion: String?
    ) async throws -> (id: String, status: String) {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        var payload = wishlistCallablePayload(familyId: familyId, childId: childId)
        payload["title"] = title
        payload["message"] = message
        if let occasion { payload["occasion"] = occasion }
        let result = try await Functions.functions()
            .httpsCallable("addWishlistItem")
            .call(payload)
        let data = result.data as? [String: Any]
        let id = data?["id"] as? String ?? UUID().uuidString
        let status = data?["status"] as? String ?? WishlistStatus.pending.rawValue
        return (id, status)
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    /// Kid/parent update of title/message/occasion (status unchanged).
    func updateWishlistItem(
        familyId: String,
        itemId: String,
        title: String,
        message: String,
        occasion: String?,
        version: Int?
    ) async throws {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        var payload = wishlistCallablePayload(familyId: familyId, itemId: itemId)
        payload["title"] = title
        payload["message"] = message
        if let occasion { payload["occasion"] = occasion }
        if let version { payload["version"] = version }
        _ = try await Functions.functions()
            .httpsCallable("updateWishlistItem")
            .call(payload)
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    /// Delete a wishlist item. Does not touch points.
    func deleteWishlistItem(familyId: String, itemId: String, childId: String?) async throws {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        let payload = wishlistCallablePayload(familyId: familyId, childId: childId, itemId: itemId)
        _ = try await Functions.functions()
            .httpsCallable("deleteWishlistItem")
            .call(payload)
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    /// Parent approve/reject. Server-side: no points, no child balance changes.
    @discardableResult
    func reviewWishlistItem(
        familyId: String,
        itemId: String,
        decision: String,
        parentResponse: String?,
        version: Int?
    ) async throws -> String {
        #if canImport(FirebaseFunctions)
        guard isAvailable else { throw FirebaseError.authNotAvailable }
        var payload = wishlistCallablePayload(familyId: familyId, itemId: itemId)
        payload["decision"] = decision
        if let parentResponse { payload["parentResponse"] = parentResponse }
        if let version { payload["version"] = version }
        let result = try await Functions.functions()
            .httpsCallable("reviewWishlistItem")
            .call(payload)
        let data = result.data as? [String: Any]
        return data?["status"] as? String ?? decision
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    func deleteCloudData() async throws {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        guard isAvailable else { return }
        defer { store.clearSyncMeta() }
        _ = try await Functions.functions()
            .httpsCallable("deleteFamilyData")
            .call([:])
        #endif
    }

    func sendPasswordReset(email: String) async throws {
        #if canImport(FirebaseAuth)
        guard isAvailable else {
            throw FirebaseError.authNotAvailable
        }
        try await Auth.auth().sendPasswordReset(withEmail: email)
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    // MARK: - Sync

    /// Pulls the latest family state when it is safe to apply.
    func refreshFromCloud(showStatus: Bool = false) async {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        guard isAvailable,
              let user = Auth.auth().currentUser else { return }
        if isRefreshing {
            refreshQueuedWhileBusy = true
            return
        }
        // Never pull over unpushed local work.
        guard !hasUnsyncedLocalChanges else {
            scheduleRetryPush()
            status = .pending
            return
        }
        isRefreshing = true
        defer {
            isRefreshing = false
            if refreshQueuedWhileBusy {
                refreshQueuedWhileBusy = false
                Task { @MainActor [weak self] in
                    await self?.refreshFromCloud()
                }
            }
        }
        if showStatus { status = .syncing }
        do {
            let email = user.email ?? store.parent?.email ?? ""
            let snapshot = try await fetchSnapshot(uid: user.uid, email: email)
            let incomingFingerprint = fingerprint(of: snapshot)
            if let last = lastFetchedFingerprint, incomingFingerprint == last {
                status = .signedIn
                return
            }
            // Fingerprint differs → something actually changed (e.g. a web
            // approval/submission). Always apply when local is clean, even if
            // families.serverUpdatedAt is not newer — callables that only write
            // taskCompletions/claims used to leave that stamp stale and iOS
            // never saw web-only items.
            guard !hasUnsyncedLocalChanges else {
                scheduleRetryPush()
                status = .pending
                return
            }
            applyFromCloud(snapshot)
            lastFetchedFingerprint = incomingFingerprint
            status = .signedIn
        } catch {
            // Transient network or rules failure; keep current local state.
            status = .error(Self.detailedError(error))
        }
        #endif
    }

    /// Force a hard refresh from cloud, bypassing fingerprint check.
    /// Used after clearing local cache to ensure fresh data is pulled.
    func forceRefreshFromCloud() async {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        guard isAvailable,
              let user = Auth.auth().currentUser,
              !isRefreshing else { return }
        // Never pull over unpushed local work.
        guard !hasUnsyncedLocalChanges else {
            scheduleRetryPush()
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            status = .syncing
            let email = user.email ?? store.parent?.email ?? ""
            let snapshot = try await fetchSnapshot(uid: user.uid, email: email)
            
            #if DEBUG
            print("[ForceSync] Fetched snapshot:")
            print("  - Family: \(snapshot.family.name)")
            print("  - Children: \(snapshot.children.count)")
            print("  - Tasks: \(snapshot.tasks.count)")
            print("  - Rewards: \(snapshot.rewards.count)")
            let oldSnapshot = store.currentSnapshot()
            print("[ForceSync] Previous local snapshot:")
            print("  - Children: \(oldSnapshot?.children.count ?? 0)")
            print("  - Tasks: \(oldSnapshot?.tasks.count ?? 0)")
            print("  - Rewards: \(oldSnapshot?.rewards.count ?? 0)")
            #endif
            
            // Apply without fingerprint check so we get fresh data even if it "hasn't changed"
            applyFromCloud(snapshot)
            lastFetchedFingerprint = fingerprint(of: snapshot)
            status = .signedIn
            
            #if DEBUG
            print("[ForceSync] Applied snapshot, new local state:")
            let newSnapshot = store.currentSnapshot()
            print("  - Children: \(newSnapshot?.children.count ?? 0)")
            print("  - Tasks: \(newSnapshot?.tasks.count ?? 0)")
            print("  - Rewards: \(newSnapshot?.rewards.count ?? 0)")
            #endif
        } catch {
            // Fetch failed
            status = .error(Self.detailedError(error))
            #if DEBUG
            print("[ForceSync] Error: \(error.localizedDescription)")
            #endif
        }
        #endif
    }

    /// Invalidate the cached fingerprint and force a refresh.
    /// Does not clear local data, so UI remains stable.
    func invalidateFingerprintAndRefresh() async {
        lastFetchedFingerprint = nil
        await forceRefreshFromCloud()
    }

    private func schedulePush() {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        guard isAvailable, Auth.auth().currentUser != nil, store.family != nil else { return }
        pendingPush?.cancel()
        pendingPush = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.performPushWithRetryBudget(attempt: 0)
        }
        #endif
    }

    private func scheduleRetryPush() {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        retryTask?.cancel()
        let delays: [UInt64] = [2, 8, 30, 60]
        let index = min(pushRetryAttempt, delays.count - 1)
        let nanos = delays[index] * 1_000_000_000
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            await self.performPushWithRetryBudget(attempt: self.pushRetryAttempt + 1)
        }
        #endif
    }

    private func performPushWithRetryBudget(attempt: Int) async {
        guard hasUnsyncedLocalChanges else { return }
        do {
            try await pushSnapshotAndWait()
            pushRetryAttempt = 0
        } catch {
            pushRetryAttempt = attempt
            status = .error(error.localizedDescription)
            scheduleRetryPush()
        }
    }

    /// Pushes the current local snapshot to the cloud right now.
    func pushSnapshot() async throws {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        try await pushSnapshotAndWait()
        #endif
    }

    private func pushSnapshotAndWait() async throws {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        guard isAvailable,
              let user = Auth.auth().currentUser,
              let snapshot = store.currentSnapshot() else { return }
        // Never drop a requested push — queue a follow-up instead.
        guard !isPushing else {
            pushQueuedWhileBusy = true
            return
        }
        isPushing = true
        // Local edits that land while this call is in flight must not be
        // marked synced by the ack below.
        let revisionAtCapture = store.dataRevision
        defer {
            isPushing = false
            if pushQueuedWhileBusy {
                pushQueuedWhileBusy = false
                schedulePush()
            }
        }

        pendingPush?.cancel()
        status = .syncing
        do {
            let removals = store.pendingRemovals
            let payload = try makePushPayload(snapshot, removals: removals)
            let result = try await Functions.functions()
                .httpsCallable("pushFamilySnapshot")
                .call(payload)

            // Keep the parent doc fresh (rules allow only these two fields).
            if let parent = store.parent {
                try? await Firestore.firestore()
                    .collection(FirestoreCollections.parents)
                    .document(user.uid)
                    .updateData([
                        "displayName": parent.displayName,
                        "lastSignInAt": FieldValue.serverTimestamp(),
                    ])
            }

            // Ack tombstones the server confirmed.
            if let data = result.data as? [String: Any],
               let deleted = data["deleted"] as? [String: Any] {
                store.acknowledgeRemovals(
                    children: deleted["children"] as? [String] ?? [],
                    tasks: deleted["tasks"] as? [String] ?? [],
                    completions: deleted["completions"] as? [String] ?? [],
                    rewards: deleted["rewards"] as? [String] ?? [],
                    claims: deleted["claims"] as? [String] ?? [],
                    transactions: deleted["transactions"] as? [String] ?? [],
                    achievements: deleted["achievements"] as? [String] ?? [],
                    wishlistItems: deleted["wishlistItems"] as? [String] ?? []
                )
            } else {
                store.acknowledgeRemovals(
                    children: removals.children,
                    tasks: removals.tasks,
                    completions: removals.completions,
                    rewards: removals.rewards,
                    claims: removals.claims,
                    transactions: removals.transactions,
                    achievements: removals.achievements,
                    wishlistItems: removals.wishlistItems
                )
            }

            // Only clear the dirty flag when nothing changed mid-push.
            if store.dataRevision == revisionAtCapture {
                store.markPushAcknowledged()
            } else {
                // Approvals/edits landed while the callable was in flight —
                // keep dirty and push again so they aren't lost.
                pushQueuedWhileBusy = true
            }
            status = .signedIn
        } catch {
            status = .error(error.localizedDescription)
            throw error
        }
        #endif
    }

    private func applyFromCloud(_ snapshot: FamilySnapshot) {
        let incomingFingerprint = fingerprint(of: snapshot)
        let previous = store.currentSnapshot()
        store.applyRemote(snapshot)
        lastFetchedFingerprint = incomingFingerprint

        let sameAccount = previous?.family.id == snapshot.family.id && previous?.parent.id == snapshot.parent.id
        inbox.activate(familyID: snapshot.family.id, parentID: snapshot.parent.id)
        let childNames = Dictionary(
            uniqueKeysWithValues: snapshot.children.map { ($0.id, $0.name) }
        )
        let taskNames = Dictionary(
            uniqueKeysWithValues: snapshot.tasks.map { ($0.id, $0.name) }
        )
        let rewardNames = Dictionary(
            uniqueKeysWithValues: snapshot.rewards.map { ($0.id, ($0.name, $0.pointCost)) }
        )
        let events = FamilyChangeDetector.detectChanges(
            older: sameAccount ? previous : nil,
            newer: snapshot,
            childNames: childNames,
            taskNames: taskNames,
            rewardNames: rewardNames,
            catchUpSince: inbox.lastCheck ?? Date().addingTimeInterval(-FamilyChangeDetector.recencyWindow)
        )
        inbox.receive(
            events,
            enabled: snapshot.family.settings.enableNotifications,
            initial: !sameAccount
        )
    }

    // MARK: - Cloud reads

    private func fetchSnapshot(uid: String, email: String) async throws -> FamilySnapshot {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        let db = Firestore.firestore()

        guard let familyId = try await fetchFamilyId(for: uid) else {
            throw FirebaseError.documentNotFound
        }
        guard let family = try await fetchFamily(id: familyId) else {
            throw FirebaseError.invalidFamily
        }

        async let children = fetch(Child.self, collection: FirestoreCollections.children, familyId: familyId)
        async let tasks = fetch(KiddoTask.self, collection: FirestoreCollections.tasks, familyId: familyId)
        async let completions = fetch(TaskCompletion.self, collection: FirestoreCollections.taskCompletions, familyId: familyId)
        async let rewards = fetch(Reward.self, collection: FirestoreCollections.rewards, familyId: familyId)
        async let claims = fetch(RewardClaim.self, collection: FirestoreCollections.rewardClaims, familyId: familyId)
        async let transactions = fetch(PointTransaction.self, collection: FirestoreCollections.pointTransactions, familyId: familyId)
        async let achievements = fetch(Achievement.self, collection: FirestoreCollections.achievements, familyId: familyId)
        async let wishlistItems = fetch(WishlistItem.self, collection: FirestoreCollections.wishlistItems, familyId: familyId)

        let parentDoc = try? await db.collection(FirestoreCollections.parents)
            .document(uid)
            .getDocument(source: .server)
        let parentData = parentDoc?.data() ?? [:]
        let parent = Parent(
            id: uid,
            email: email,
            displayName: parentData["displayName"] as? String ?? "Parent",
            familyId: familyId,
            role: .owner,
            lastSignInAt: Date()
        )

        return FamilySnapshot(
            family: family,
            parent: parent,
            passwordHash: "",
            passwordSalt: "",
            children: try await children,
            tasks: try await tasks,
            completions: try await completions,
            rewards: try await rewards,
            claims: try await claims,
            transactions: try await transactions,
            achievements: try await achievements,
            wishlistItems: try await wishlistItems
        )
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    private func fetchFamilyId(for uid: String) async throws -> String? {
        #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
        let doc = try await Firestore.firestore()
            .collection(FirestoreCollections.parents)
            .document(uid)
            .getDocument(source: .server)
        return doc.data()?["familyId"] as? String
        #else
        return nil
        #endif
    }

    private func fetchFamily(id: String) async throws -> Family? {
        #if canImport(FirebaseFirestore)
        let doc = try await Firestore.firestore()
            .collection(FirestoreCollections.families)
            .document(id)
            .getDocument(source: .server)
        guard doc.exists, var data = doc.data() else { return nil }
        data["id"] = doc.documentID
        return try decodeJSON(Family.self, from: data)
        #else
        return nil
        #endif
    }

    private func fetch<T: Decodable>(
        _ type: T.Type,
        collection: String,
        familyId: String
    ) async throws -> [T] {
        #if canImport(FirebaseFirestore)
        let snapshot = try await Firestore.firestore()
            .collection(collection)
            .whereField("familyId", isEqualTo: familyId)
            .getDocuments(source: .server)
        // Skip undecodable docs instead of failing the entire pull.
        return snapshot.documents.compactMap { doc in
            var data = doc.data()
            data["id"] = doc.documentID
            do {
                return try decodeJSON(type, from: data)
            } catch {
                print("[CloudSync] skip undecodable \(collection)/\(doc.documentID): \(error)")
                return nil
            }
        }
        #else
        return []
        #endif
    }

    // MARK: - Serialization helpers

    private func makePushPayload(
        _ snapshot: FamilySnapshot,
        removals: (
            children: [String],
            tasks: [String],
            completions: [String],
            rewards: [String],
            claims: [String],
            transactions: [String],
            achievements: [String],
            wishlistItems: [String]
        )
    ) throws -> [String: Any] {
        #if canImport(FirebaseFirestore)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        func enc<T: Encodable>(_ value: T) throws -> Any {
            let data = try encoder.encode(value)
            let json = try JSONSerialization.jsonObject(with: data)
            return strippingEmbeddedPhotoData(json)
        }

        /// Drop `photoData` when a Storage `photoURL` exists so snapshot pushes
        /// stay small; clients load images from Storage instead.
        func strippingEmbeddedPhotoData(_ any: Any) -> Any {
            if var dict = any as? [String: Any] {
                if let url = dict["photoURL"] as? String, !url.isEmpty {
                    dict.removeValue(forKey: "photoData")
                }
                return dict.mapValues { strippingEmbeddedPhotoData($0) }
            }
            if let array = any as? [Any] {
                return array.map { strippingEmbeddedPhotoData($0) }
            }
            return any
        }

        return [
            "familyId": snapshot.family.id,
            "family": try enc(snapshot.family),
            "children": try enc(snapshot.children),
            "tasks": try enc(snapshot.tasks),
            "completions": try enc(snapshot.completions),
            "rewards": try enc(snapshot.rewards),
            "claims": try enc(snapshot.claims),
            "transactions": try enc(snapshot.transactions),
            "achievements": try enc(snapshot.achievements),
            "wishlistItems": try enc(snapshot.wishlistItems),
            "removedChildren": removals.children,
            "removedTasks": removals.tasks,
            "removedCompletions": removals.completions,
            "removedRewards": removals.rewards,
            "removedClaims": removals.claims,
            "removedTransactions": removals.transactions,
            "removedAchievements": removals.achievements,
            "removedWishlistItems": removals.wishlistItems,
        ]
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from dict: [String: Any]) throws -> T {
        #if canImport(FirebaseFirestore)
        let clean = dict.mapValues { value in jsonSafe(value) }
        let data = try JSONSerialization.data(withJSONObject: clean)
        let decoder = JSONDecoder()
        // Accept ISO-8601 with or without fractional seconds (web `toISOString()`).
        decoder.dateDecodingStrategy = .custom { decoder in
            try CloudDateDecoding.decode(decoder)
        }
        return try decoder.decode(T.self, from: data)
        #else
        throw FirebaseError.authNotAvailable
        #endif
    }

    private static func detailedError(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) (\(nsError.code)): \(error.localizedDescription)"
    }

    private func jsonSafe(_ value: Any) -> Any {
        #if canImport(FirebaseFirestore)
        switch value {
        case let ts as Timestamp:
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.string(from: ts.dateValue())
        case let date as Date:
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.string(from: date)
        case let dict as [String: Any]:
            return dict.mapValues { jsonSafe($0) }
        case let array as [Any]:
            return array.map { jsonSafe($0) }
        case let string as String:
            return string
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue
            }
            return number
        case is NSNull, is Void:
            return NSNull()
        case let data as Data:
            return data.base64EncodedString()
        case let data as NSData:
            return data.base64EncodedString()
        default:
            return String(describing: value)
        }
        #else
        return String(describing: value)
        #endif
    }

    /// Fingerprint of the incoming cloud snapshot (computed before local apply
    /// mutates shared model instances).
    private func fingerprint(of snapshot: FamilySnapshot) -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return "" }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Live refresh wiring

    private func startListening() {
        #if canImport(FirebaseFirestore)
        guard isAvailable, familyListener == nil,
              let uid = Auth.auth().currentUser?.uid else { return }
        Task { [weak self] in
            guard let self,
                  let familyId = try? await self.fetchFamilyId(for: uid) else { return }
            self.familyListener = Firestore.firestore()
                .collection(FirestoreCollections.families)
                .document(familyId)
                .addSnapshotListener { [weak self] snapshot, _ in
                    guard snapshot?.exists == true else { return }
                    Task { [weak self] in
                        await self?.refreshFromCloud()
                    }
                }
        }
        #endif
    }

    private func startPeriodicRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, let self else { break }
                #if canImport(FirebaseAuth) && canImport(FirebaseFirestore) && canImport(FirebaseFunctions)
                await self.refreshFromCloud()
                #else
                break
                #endif
            }
        }
    }

    private func startKidsSessionRefresh() {
        kidsRefreshTask?.cancel()
        kidsRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled, let self else { break }
                await self.refreshKidsSessionFromCloud()
            }
        }
    }
}

/// Decodes the date shapes present across historical Firestore writes:
/// ISO-8601 strings, epoch milliseconds, and epoch seconds.
enum CloudDateDecoding {
    static func decode(_ decoder: Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        if let raw = try? container.decode(String.self) {
            let withFrac = ISO8601DateFormatter()
            withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = withFrac.date(from: raw) { return date }
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            if let date = plain.date(from: raw) { return date }
            if let value = Double(raw), value.isFinite {
                return date(fromEpochValue: value)
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unrecognized date: \(raw)"
            )
        }
        if let value = try? container.decode(Double.self), value.isFinite {
            return date(fromEpochValue: value)
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Expected an ISO-8601 string or numeric epoch date"
        )
    }

    private static func date(fromEpochValue value: Double) -> Date {
        // Existing migration functions treat numeric Firestore dates as
        // JavaScript milliseconds. Also accept seconds from older exports.
        let seconds = abs(value) >= 100_000_000_000 ? value / 1_000 : value
        return Date(timeIntervalSince1970: seconds)
    }
}
