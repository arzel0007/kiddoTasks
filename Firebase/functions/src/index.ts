import * as functions from "firebase-functions";
import * as crypto from "crypto";
import { admin, db } from "./firebase-init";
import {
  addWishlistItem,
  deleteWishlistItem,
  reviewWishlistItem,
  signKidToken,
  verifyKidToken,
  updateWishlistItem,
} from "./wishlist";
import {
  getWebPushPublicKey,
  registerWebPushSubscription,
  unregisterWebPushSubscription,
} from "./webpush";
import {
  computeOccurrenceKey,
  findBlockingCompletion,
  occurrenceDateRange,
  normalizeTimeZone,
  resolveRequiresApproval,
} from "./occurrence";

export { addWishlistItem, updateWishlistItem, deleteWishlistItem, reviewWishlistItem };
export {
  getWebPushPublicKey,
  registerWebPushSubscription,
  unregisterWebPushSubscription,
};

/** Create family + parent docs after Auth signup. Client cannot write these collections. */
export const bootstrapFamily = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
  }

  const familyName = String(data.familyName || "Our family");
  const displayName = String(data.displayName || "Parent");
  const email = String(data.email || context.auth.token.email || "");
  const uid = context.auth.uid;
  const forceNewFamily = data?.forceNewFamily === true;

  const existing = await db.collection("parents").doc(uid).get();

  // Normal path: parent already has a family — return it (unless forcing a
  // clean slate after Reset / recovery, which must NEVER reuse the old id).
  if (existing.exists && !forceNewFamily) {
    return { familyId: existing.data()?.familyId, parentId: uid };
  }

  // Force-new or first-time: wipe any leftover docs for the previous family
  // so they cannot resurrect into the new session (duplicate kids/tasks bug).
  const previousFamilyId = existing.exists
    ? String(existing.data()?.familyId || "")
    : "";
  if (previousFamilyId && forceNewFamily) {
    const previousRole = String(existing.data()?.role || "parent");
    if (previousRole !== "owner") {
      throw new functions.https.HttpsError(
        "permission-denied",
        "Only the family owner can reset this family"
      );
    }
    await deleteAllDocsForFamily(previousFamilyId);
    await db.collection("parents").doc(uid).delete().catch(() => {});
  }

  const familyRef = db.collection("families").doc();
  const now = admin.firestore.FieldValue.serverTimestamp();
  const kidsStationPIN = generateKidsPIN();
  const familyCode = generateFamilyCode();

  await db.runTransaction(async (tx) => {
    tx.set(familyRef, {
      name: familyName,
      members: [uid],
      familyCode,
      settings: {
        pointDisplaySymbol: "⭐",
        enableNotifications: true,
        celebrationAnimationsEnabled: true,
        requireApprovalByDefault: true,
        weekStartsOn: 1,
        kidsStationPIN,
        // Wishlist (H1): default OFF for new families until parent enables it.
        enableWishlist: false,
      },
      createdAt: now,
      updatedAt: now,
      serverUpdatedAt: now,
    });
    tx.set(db.collection("parents").doc(uid), {
      email,
      displayName,
      familyId: familyRef.id,
      role: "owner",
      createdAt: now,
      lastSignInAt: now,
    });
    tx.set(db.collection("familyCodes").doc(familyCode), {
      familyId: familyRef.id,
      createdAt: now,
    });
    tx.set(db.collection("kidsPins").doc(kidsStationPIN), {
      familyId: familyRef.id,
      createdAt: now,
    });
  });

  return { familyId: familyRef.id, parentId: uid, kidsStationPIN, familyCode };
});

/** Simple Firestore-backed throttle for unauthenticated PIN attempts. */
async function assertPinAttemptAllowed(scope: string): Promise<void> {
  const ref = db.collection("pinAttemptGuards").doc(scope.slice(0, 120));
  const snap = await ref.get();
  const now = Date.now();
  const data = snap.data() || {};
  const windowStart = Number(data.windowStart || 0);
  const count = Number(data.count || 0);
  const WINDOW_MS = 15 * 60 * 1000;
  const MAX_ATTEMPTS = 20;
  if (now - windowStart > WINDOW_MS) {
    await ref.set({ windowStart: now, count: 1 }, { merge: true });
    return;
  }
  if (count >= MAX_ATTEMPTS) {
    throw new functions.https.HttpsError(
      "resource-exhausted",
      "Too many attempts. Try again later."
    );
  }
  await ref.set({ windowStart, count: count + 1 }, { merge: true });
}

async function clearPinAttemptGuard(scope: string): Promise<void> {
  await db.collection("pinAttemptGuards").doc(scope.slice(0, 120)).delete().catch(() => {});
}

/**
 * Kids Station PIN unlock (no parent password).
 * Looks up the family by Kids PIN and returns a kid-safe snapshot the iPad can
 * use without a parent Firebase Auth session.
 */
export const openKidsSession = functions.https.onCall(async (data, context) => {
  const pin = String(data?.pin || "").trim();
  if (!/^\d{4,6}$/.test(pin)) {
    throw new functions.https.HttpsError("invalid-argument", "Enter the family PIN");
  }

  const ip =
    (context.rawRequest?.headers?.["x-forwarded-for"] as string | undefined)?.split(",")[0]?.trim() ||
    (context.rawRequest?.ip as string | undefined) ||
    "unknown";
  await assertPinAttemptAllowed(`pin:${pin}`);
  await assertPinAttemptAllowed(`ip:${ip}`);

  const pinDoc = await db.collection("kidsPins").doc(pin).get();
  if (!pinDoc.exists) {
    // Fallback: scan families settings (legacy families without kidsPins index)
    const scan = await db.collection("families")
      .where("settings.kidsStationPIN", "==", pin)
      .limit(1)
      .get();
    if (scan.empty) {
      throw new functions.https.HttpsError("not-found", "Wrong PIN");
    }
    await clearPinAttemptGuard(`ip:${ip}`);
    return buildKidsSnapshot(scan.docs[0].id, scan.docs[0].data());
  }

  const familyId = String(pinDoc.data()?.familyId || "");
  const familyDoc = await db.collection("families").doc(familyId).get();
  if (!familyDoc.exists) {
    throw new functions.https.HttpsError("not-found", "Family not found");
  }
  await clearPinAttemptGuard(`ip:${ip}`);
  return buildKidsSnapshot(familyId, familyDoc.data() || {});
});

export const refreshKidsSession = functions.https.onCall(async (data, context) => {
  const token = String(data?.kidsAccessToken || "").trim();
  const tokenPayload = verifyKidToken(token);
  if (!tokenPayload) {
    throw new functions.https.HttpsError("unauthenticated", "Unlock Kids Station again");
  }
  const familyId = tokenPayload.familyId;
  const familyDoc = await db.collection("families").doc(familyId).get();
  if (!familyDoc.exists) {
    throw new functions.https.HttpsError("not-found", "Family not found");
  }
  return buildKidsSnapshot(familyId, familyDoc.data() || {});
});

/** Strip server/parent-only fields before returning data to a kids session. */
function sanitizeKidsFamily(familyId: string, familyData: any) {
  const iso = (v: any) => {
    if (v && typeof v.toDate === "function") return v.toDate().toISOString();
    return v ?? null;
  };
  const settings = { ...(familyData?.settings || {}) };
  delete settings.kidsStationPIN;
  delete settings.plan;
  // iOS Family Codable reads `members` (not memberIds).
  return {
    id: familyId,
    name: familyData?.name,
    members: familyData?.members ?? familyData?.memberIds ?? [],
    settings: {
      pointDisplaySymbol: settings.pointDisplaySymbol ?? "⭐",
      enableNotifications: settings.enableNotifications ?? true,
      celebrationAnimationsEnabled: settings.celebrationAnimationsEnabled ?? true,
      requireApprovalByDefault: settings.requireApprovalByDefault ?? true,
      weekStartsOn: settings.weekStartsOn ?? 1,
      enableWishlist: settings.enableWishlist === true,
    },
    createdAt: iso(familyData?.createdAt),
    updatedAt: iso(familyData?.updatedAt),
    serverUpdatedAt: iso(familyData?.serverUpdatedAt),
  };
}

async function buildKidsSnapshot(familyId: string, familyData: any) {
  const family = sanitizeKidsFamily(familyId, familyData);

  const col = async (name: string) => {
    const snap = await db.collection(name).where("familyId", "==", familyId).get();
    return snap.docs.map((d) => {
      const row: any = { id: d.id, ...d.data() };
      for (const key of Object.keys(row)) {
        if (row[key] && typeof row[key].toDate === "function") {
          row[key] = row[key].toDate().toISOString();
        }
      }
      // Only strip parent UIDs from the ledger. Tasks/rewards require
      // `createdBy` on the client Codable — do not remove those fields.
      if (name === "pointTransactions") {
        delete row.createdBy;
        delete row.approvedBy;
        delete row.reviewedBy;
      }
      return row;
    });
  };

  const [children, tasks, completions, rewards, claims, transactions, achievements, wishlistItems] =
    await Promise.all([
      col("children"),
      col("tasks"),
      col("taskCompletions"),
      col("rewards"),
      col("rewardClaims"),
      col("pointTransactions"),
      col("achievements"),
      col("wishlistItems"),
    ]);

  const wishlistEnabled = familyData?.settings?.enableWishlist === true;
  // Kid session token for wishlist callables (separate from parent Auth).
  const kidsAccessToken = signKidToken({ familyId });

  return {
    familyId,
    family,
    children,
    tasks,
    completions,
    rewards,
    claims,
    transactions,
    achievements,
    wishlistItems,
    wishlistEnabled,
    kidsAccessToken,
  };
}

/**
 * Parent-only: rotate Kids PIN and update the lookup index.
 */
export const updateKidsStationPIN = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
  }
  const uid = context.auth.uid;
  const pin = String(data?.pin || "").trim();
  const previousPin = String(data?.previousPin || "").trim();
  if (!/^\d{4,6}$/.test(pin)) {
    throw new functions.https.HttpsError("invalid-argument", "PIN must be 4–6 digits");
  }
  const parentDoc = await db.collection("parents").doc(uid).get();
  if (!parentDoc.exists) {
    throw new functions.https.HttpsError("permission-denied", "Not a parent");
  }
  const familyId = parentDoc.data()?.familyId;
  if (!familyId) {
    throw new functions.https.HttpsError("not-found", "Family not found");
  }

  // Ownership: never steal another family's PIN mapping.
  const existingPinDoc = await db.collection("kidsPins").doc(pin).get();
  if (existingPinDoc.exists && existingPinDoc.data()?.familyId !== familyId) {
    throw new functions.https.HttpsError(
      "already-exists",
      "That PIN is already in use. Choose another."
    );
  }

  const batch = db.batch();
  batch.update(db.collection("families").doc(familyId), {
    "settings.kidsStationPIN": pin,
    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    serverUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
  });
  batch.set(db.collection("kidsPins").doc(pin), {
    familyId,
    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
  });
  if (previousPin && previousPin !== pin) {
    const stale = await db.collection("kidsPins").doc(previousPin).get();
    if (stale.exists && stale.data()?.familyId === familyId) {
      batch.delete(db.collection("kidsPins").doc(previousPin));
    }
  }
  await batch.commit();
  return { ok: true, pin };
});

/**
 * Deletes every family-scoped document for `familyId` (paginated, batched).
 * Used by deleteFamilyData and by bootstrapFamily(forceNewFamily).
 */
async function deleteAllDocsForFamily(familyId: string): Promise<void> {
  if (!familyId) return;
  const collections = [
    "children",
    "tasks",
    "taskCompletions",
    "rewards",
    "rewardClaims",
    "pointTransactions",
    "achievements",
    "taskInstances",
    "wishlistItems",
  ];

  for (const collection of collections) {
    // Loop until empty so we never stop at the first page / 500-op batch limit.
    for (;;) {
      const snap = await db
        .collection(collection)
        .where("familyId", "==", familyId)
        .limit(400)
        .get();
      if (snap.empty) break;
      const batch = db.batch();
      snap.docs.forEach((doc) => batch.delete(doc.ref));
      await batch.commit();
    }
  }

  // Drop join-code index entries that still point at this family.
  const codes = await db
    .collection("familyCodes")
    .where("familyId", "==", familyId)
    .limit(400)
    .get();
  if (!codes.empty) {
    const batch = db.batch();
    codes.docs.forEach((doc) => batch.delete(doc.ref));
    await batch.commit();
  }

  // Device tokens are keyed by fcmToken with familyId field — best-effort.
  const tokens = await db
    .collection("deviceTokens")
    .where("familyId", "==", familyId)
    .limit(400)
    .get();
  if (!tokens.empty) {
    const batch = db.batch();
    tokens.docs.forEach((doc) => batch.delete(doc.ref));
    await batch.commit();
  }

  await db.collection("families").doc(familyId).delete();
}

/**
 * Co-parent join: authenticates a second parent and attaches them to an
 * existing family identified by the shared family code. The caller must have
 * their own Firebase Auth account (created client-side before this call).
 */
export const joinFamilyWithCode = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
  }
  const uid = context.auth.uid;
  const familyCode = String(data?.familyCode || "").trim().toUpperCase();
  if (!familyCode) {
    throw new functions.https.HttpsError("invalid-argument", "familyCode is required");
  }

  const codeDoc = await db.collection("familyCodes").doc(familyCode).get();
  if (!codeDoc.exists) {
    throw new functions.https.HttpsError("not-found", "Family code not found");
  }
  const familyId = codeDoc.data()?.familyId;
  if (!familyId || typeof familyId !== "string") {
    throw new functions.https.HttpsError("not-found", "Family not found for code");
  }

  const familyDoc = await db.collection("families").doc(familyId).get();
  if (!familyDoc.exists) {
    throw new functions.https.HttpsError("not-found", "Family not found");
  }

  const existingParent = await db.collection("parents").doc(uid).get();
  if (existingParent.exists && existingParent.data()?.familyId === familyId) {
    return { familyId, parentId: uid, alreadyMember: true };
  }
  if (existingParent.exists) {
    throw new functions.https.HttpsError("already-exists", "Account already belongs to another family");
  }

  const email = String(context.auth.token.email || "").trim().toLowerCase();
  const OWNER_EMAILS = new Set(["xxarzelxx@gmail.com"]);
  const displayName = String(data?.displayName || "Parent");
  const now = admin.firestore.FieldValue.serverTimestamp();

  // Server-side premium check (owner exempt). Client UI gates are UX only.
  const isOwner = OWNER_EMAILS.has(email);
  if (!isOwner) {
    const plan = String(familyDoc.data()?.settings?.plan || "").toLowerCase();
    const premiumPlan = plan === "plus" || plan === "pro";
    let hasActiveSub = false;
    if (!premiumPlan) {
      const subs = await db
        .collection("subscriptions")
        .where("familyId", "==", familyId)
        .where("status", "==", "active")
        .limit(1)
        .get();
      hasActiveSub = !subs.empty;
    }
    if (!premiumPlan && !hasActiveSub) {
      throw new functions.https.HttpsError(
        "failed-precondition",
        "Co-parent join requires Premium on this family."
      );
    }
  }

  await db.runTransaction(async (tx) => {
    tx.set(db.collection("parents").doc(uid), {
      email,
      displayName,
      familyId,
      role: "parent",
      createdAt: now,
      lastSignInAt: now,
    });
    tx.update(db.collection("families").doc(familyId), {
      members: admin.firestore.FieldValue.arrayUnion(uid),
      updatedAt: now,
      serverUpdatedAt: now,
    });
  });

  return {
    familyId,
    parentId: uid,
    alreadyMember: false,
    ownerAllowed: isOwner,
  };
});

export const createChildProfile = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
  }
  const parentDoc = await db.collection("parents").doc(context.auth.uid).get();
  if (!parentDoc.exists) {
    throw new functions.https.HttpsError("permission-denied", "Not a parent");
  }
  const familyId = parentDoc.data()?.familyId;
  const name = String(data.name || "Kid").trim().slice(0, 60);
  if (!name) {
    throw new functions.https.HttpsError("invalid-argument", "Name is required");
  }

  // Free-plan child limit (server-side). Owner / premium unlimited.
  const email = String(context.auth.token.email || "").toLowerCase();
  const isOwner = ["xxarzelxx@gmail.com"].includes(email);
  const familySnap = await db.collection("families").doc(familyId).get();
  const plan = String(familySnap.data()?.settings?.plan || "").toLowerCase();
  const premium = isOwner || plan === "plus" || plan === "pro";
  if (!premium) {
    const kidsSnap = await db
      .collection("children")
      .where("familyId", "==", familyId)
      .limit(50)
      .get();
    if (kidsSnap.size >= 1) {
      throw new functions.https.HttpsError(
        "failed-precondition",
        "Free plan includes 1 kid. Upgrade to Premium for more."
      );
    }
  }

  const childRef = db.collection("children").doc();
  await childRef.set({
    name,
    familyId,
    avatar: data.avatar || { emoji: "👧", colorHex: "#EC4899" },
    dateOfBirth: data.dateOfBirth || null,
    activePoints: 0,
    totalPointsEarned: 0,
    createdAt: admin.firestore.FieldValue.serverTimestamp(),
    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
  });
  await db.collection("families").doc(familyId).update({
    members: admin.firestore.FieldValue.arrayUnion(childRef.id),
    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
  });
  return { childId: childRef.id };
});

/** Resolve parent Auth or kids HMAC session to a familyId. */
async function resolveFamilyActor(
  data: any,
  context: functions.https.CallableContext
): Promise<{ familyId: string; parentUid: string | null }> {
  const familyId = String(data?.familyId || "").trim();
  const tokenPayload = verifyKidToken(data?.kidsAccessToken);
  if (context.auth) {
    if (!familyId) {
      throw new functions.https.HttpsError("invalid-argument", "familyId is required");
    }
    const parentDoc = await db.collection("parents").doc(context.auth.uid).get();
    if (!parentDoc.exists || parentDoc.data()?.familyId !== familyId) {
      throw new functions.https.HttpsError("permission-denied", "Not authorized");
    }
    return { familyId, parentUid: context.auth.uid };
  }
  if (!tokenPayload) {
    throw new functions.https.HttpsError(
      "unauthenticated",
      "Sign in as a parent or unlock Kids Station"
    );
  }
  if (familyId && tokenPayload.familyId !== familyId) {
    throw new functions.https.HttpsError("permission-denied", "Session family mismatch");
  }
  return { familyId: tokenPayload.familyId, parentUid: null };
}

/** Bump family timestamps so iOS/other clients refresh immediately. */
async function touchFamily(familyId: string): Promise<void> {
  // sync-v2: ensure web-authored completions propagate to iOS
  await db.collection("families").doc(familyId).set(
    {
      updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      serverUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
    },
    { merge: true }
  );
}

// Some parent editing flows write individual Firestore documents directly.
// Mirror those writes to the family marker so native and web listeners see
// task, reward, and child changes just as quickly as callable-driven actions.
export const mirrorFamilyChange = functions.firestore
  .document("{collectionId}/{documentId}")
  .onWrite(async (change, context) => {
    const watchedCollections = new Set([
      "children",
      "tasks",
      "taskCompletions",
      "rewards",
      "rewardClaims",
      "pointTransactions",
      "achievements",
      "wishlistItems",
    ]);
    if (!watchedCollections.has(context.params.collectionId)) return null;
    const data = change.after.exists ? change.after.data() : change.before.data();
    const familyId = typeof data?.familyId === "string" ? data.familyId : "";
    if (familyId) await touchFamily(familyId);
    return null;
  });

export const submitTaskCompletion = functions.https.onCall(async (data, context) => {
  const actor = await resolveFamilyActor(data, context);
  const familyId = actor.familyId;
  const { taskId, childId } = data;
  if (!taskId || !childId) {
    throw new functions.https.HttpsError("invalid-argument", "taskId and childId are required");
  }
  const taskDoc = await db.collection("tasks").doc(String(taskId)).get();
  if (!taskDoc.exists || taskDoc.data()?.familyId !== familyId) {
    throw new functions.https.HttpsError("not-found", "Task not found");
  }
  const childCheck = await db.collection("children").doc(String(childId)).get();
  if (!childCheck.exists || childCheck.data()?.familyId !== familyId) {
    throw new functions.https.HttpsError("permission-denied", "Child not in family");
  }
  const taskData = taskDoc.data() ?? {};
  const recurrenceType = String(taskData?.recurrence?.type || "oneTime");

  // Resolve the approval gate the same way clients do: explicit behaviour
  // first, then the legacy flag, then the family default (one extra read,
  // only reached when nothing else answers the question).
  const behavior = String(taskData?.approvalBehavior || "");
  const hasExplicitAnswer =
    behavior === "alwaysRequireApproval" ||
    behavior === "autoApprove" ||
    typeof taskData?.requiresApproval === "boolean";
  const familyDefault = hasExplicitAnswer
    ? true
    : (await db.collection("families").doc(familyId).get()).data()?.settings
        ?.requireApprovalByDefault !== false;
  const requiresApproval = resolveRequiresApproval(taskData, familyDefault);

  // Kid-reported day (today / yesterday / other). Fall back to server now,
  // and never accept a future instant — that would skip past the duplicate
  // guard by claiming tomorrow's occurrence.
  const rawCompletedAt = String(data?.completedAt || "").trim();
  const parsedCompletedAt = rawCompletedAt ? new Date(rawCompletedAt) : null;
  const submittedAt =
    parsedCompletedAt && !Number.isNaN(parsedCompletedAt.getTime()) ? parsedCompletedAt : new Date();
  const keyDate = submittedAt.getTime() > Date.now() ? new Date() : submittedAt;

  // Server-authoritative occurrence key — this is what makes phone, iPad and
  // web agree on whether "today's" submission already exists. `null` for
  // one-time missions, which are never occurrence-scoped.
  const timeZone = normalizeTimeZone(data?.timezone);
  const occurrenceKey = computeOccurrenceKey(recurrenceType, keyDate, timeZone);

  const completionRef = db.collection("taskCompletions").doc();
  const autoApprove = !requiresApproval;
  const pointValue = Number(taskData?.pointValue ?? 0);

  // The duplicate check and the write share ONE transaction: two devices
  // submitting the same instant are serialised, so the loser re-reads after
  // the winner's write and sees the blocking completion. `null` == blocked.
  const result = await db.runTransaction(async (tx) => {
    const duplicateQuery = db
      .collection("taskCompletions")
      .where("familyId", "==", familyId)
      .where("taskId", "==", String(taskId))
      .where("childId", "==", String(childId));
    let duplicateDocs;
    if (recurrenceType !== "oneTime") {
      const range = occurrenceDateRange(recurrenceType, keyDate, timeZone);
      const occurrenceQuery = duplicateQuery
        .where("completedAt", ">=", admin.firestore.Timestamp.fromDate(range.start))
        .where("completedAt", "<", admin.firestore.Timestamp.fromDate(range.end));
      const unresolvedQuery = duplicateQuery.where("completedAt", "==", null);
      const occurrenceSnap = await tx.get(occurrenceQuery);
      const unresolvedSnap = await tx.get(unresolvedQuery);
      duplicateDocs = [...occurrenceSnap.docs, ...unresolvedSnap.docs];
    } else {
      duplicateDocs = (await tx.get(duplicateQuery)).docs;
    }

    const blocking = findBlockingCompletion({
      recurrenceType,
      requiresApproval,
      completions: duplicateDocs.map((doc) => doc.data()),
      now: keyDate,
      timeZone,
    });
    if (blocking) return null;

    const base = {
      familyId,
      taskId: String(taskId),
      childId: String(childId),
      completedAt: admin.firestore.Timestamp.fromDate(keyDate),
      recurrenceType,
      occurrenceKey,
    };

    if (autoApprove && pointValue > 0) {
      const txId = db.collection("pointTransactions").doc().id;
      tx.set(completionRef, {
        ...base,
        status: "APPROVED",
        approvedAt: admin.firestore.FieldValue.serverTimestamp(),
        approvedBy: actor.parentUid || "kids-session",
        pointsAwarded: pointValue,
        pointTransactionId: txId,
      });
      tx.set(db.collection("pointTransactions").doc(txId), {
        familyId,
        childId: String(childId),
        amount: pointValue,
        type: "TASK_COMPLETION",
        relatedId: completionRef.id,
        description: `Task completed: ${taskData?.name || ""}`,
        createdAt: admin.firestore.FieldValue.serverTimestamp(),
        createdBy: actor.parentUid || "kids-session",
        isReversed: false,
      });
      tx.update(db.collection("children").doc(String(childId)), {
        activePoints: admin.firestore.FieldValue.increment(pointValue),
        totalPointsEarned: admin.firestore.FieldValue.increment(pointValue),
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
      return { completionId: completionRef.id, status: "APPROVED", pointsAwarded: pointValue };
    }

    const status = requiresApproval ? "AWAITING_APPROVAL" : "COMPLETED";
    tx.set(completionRef, { ...base, status });
    return { completionId: completionRef.id, status, pointsAwarded: null };
  });

  if (result === null) {
    throw new functions.https.HttpsError(
      "already-exists",
      "Already submitted for this mission"
    );
  }

  // Bump family stamp so other devices (iOS) refresh promptly.
  await touchFamily(familyId);
  return result;
});

export const claimReward = functions.https.onCall(async (data, context) => {
  const actor = await resolveFamilyActor(data, context);
  const familyId = actor.familyId;
  const { rewardId, childId } = data;
  if (!rewardId || !childId) {
    throw new functions.https.HttpsError("invalid-argument", "Missing required fields");
  }
  // Security: child and reward must belong to the caller's family.
  const claimRef = db.collection("rewardClaims").doc();
  await db.runTransaction(async (tx) => {
    const childRef = db.collection("children").doc(String(childId));
    const rewardRef = db.collection("rewards").doc(String(rewardId));
    const openClaimsQuery = db.collection("rewardClaims")
      .where("familyId", "==", familyId)
      .where("rewardId", "==", String(rewardId))
      .where("childId", "==", String(childId));
    const childDoc = await tx.get(childRef);
    const rewardDoc = await tx.get(rewardRef);
    const openClaims = await tx.get(openClaimsQuery);
    if (!childDoc.exists || childDoc.data()?.familyId !== familyId) {
      throw new functions.https.HttpsError("permission-denied", "Child not in family");
    }
    if (!rewardDoc.exists || rewardDoc.data()?.familyId !== familyId) {
      throw new functions.https.HttpsError("permission-denied", "Reward not in family");
    }
    const pointCost = Number(rewardDoc.data()?.pointCost ?? 0);
    const activePoints = Number(childDoc.data()?.activePoints ?? 0);
    if (pointCost > 0 && activePoints < pointCost) {
      throw new functions.https.HttpsError("failed-precondition", "Insufficient points");
    }
    const hasOpenClaim = openClaims.docs.some((doc) => {
      const status = String(doc.data()?.status || "");
      return status === "CLAIMED" || status === "APPROVED";
    });
    if (hasOpenClaim) {
      throw new functions.https.HttpsError("already-exists", "Already requested this reward");
    }
    tx.create(claimRef, {
      familyId,
      rewardId: String(rewardId),
      childId: String(childId),
      status: "CLAIMED",
      claimedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
  });
  await touchFamily(familyId);
  return { claimId: claimRef.id };
});

export const rejectRewardClaim = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
  }
  const { claimId, familyId, reason } = data;
  if (!claimId || !familyId) {
    throw new functions.https.HttpsError("invalid-argument", "Missing required fields");
  }
  const parentDoc = await db.collection("parents").doc(context.auth.uid).get();
  if (!parentDoc.exists || parentDoc.data()?.familyId !== familyId) {
    throw new functions.https.HttpsError("permission-denied", "Not authorized");
  }

  const claimRef = db.collection("rewardClaims").doc(String(claimId));
  try {
    await db.runTransaction(async (tx) => {
      const claimSnap = await tx.get(claimRef);
      if (!claimSnap.exists || claimSnap.data()?.familyId !== familyId) {
        throw new functions.https.HttpsError("permission-denied", "Claim not in family");
      }
      if (claimSnap.data()?.status !== "CLAIMED") {
        throw new functions.https.HttpsError("failed-precondition", "Claim is no longer pending");
      }
      tx.update(claimRef, {
        status: "REJECTED",
        notes: reason || "",
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    });
    await touchFamily(familyId);
    return { success: true };
  } catch (error: any) {
    if (error instanceof functions.https.HttpsError) throw error;
    console.error("Error rejecting reward:", error);
    throw new functions.https.HttpsError("internal", "Could not reject reward");
  }
});

// MARK: - Task Approval & Points

/** Parent-only manual balance adjustment, recorded atomically in the ledger. */
export const adjustChildPoints = functions.https.onCall(async (data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
  }
  const { familyId, childId } = data || {};
  const reason = String(data?.reason || "Manual adjustment").trim();
  const amount = Number(data?.amount);
  const target = data?.targetBalance == null ? null : Number(data.targetBalance);
  if (!familyId || !childId || (target == null && (!Number.isSafeInteger(amount) || amount === 0)) ||
      (target != null && (!Number.isSafeInteger(target) || target < 0))) {
    throw new functions.https.HttpsError("invalid-argument", "Invalid point adjustment");
  }
  const parent = await db.collection("parents").doc(context.auth.uid).get();
  if (!parent.exists || parent.data()?.familyId !== familyId) {
    throw new functions.https.HttpsError("permission-denied", "Not authorized for this family");
  }
  const childRef = db.collection("children").doc(String(childId));
  const txRef = db.collection("pointTransactions").doc();
  const result = await db.runTransaction(async (tx) => {
    const child = await tx.get(childRef);
    if (!child.exists || child.data()?.familyId !== familyId) {
      throw new functions.https.HttpsError("not-found", "Child not found");
    }
    const current = Number(child.data()?.activePoints ?? 0);
    const delta = target == null ? amount : target - current;
    if (!Number.isSafeInteger(delta) || delta === 0) return { activePoints: current, changed: false };
    const newBalance = current + delta;
    if (newBalance < 0) throw new functions.https.HttpsError("failed-precondition", "Balance cannot be negative");
    tx.update(childRef, {
      activePoints: newBalance,
      ...(delta > 0 ? { totalPointsEarned: admin.firestore.FieldValue.increment(delta) } : {}),
      updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    tx.set(txRef, {
      familyId, childId: String(childId), amount: delta, type: "MANUAL_ADJUSTMENT",
      relatedId: null, description: reason || "Manual adjustment",
      createdAt: admin.firestore.FieldValue.serverTimestamp(), createdBy: context.auth!.uid,
      isReversed: false,
    });
    return { activePoints: newBalance, changed: true, transactionId: txRef.id };
  });
  if (result.changed) await touchFamily(familyId);
  return result;
});

/**
 * Approve a task completion and award points
 * This is a trusted operation - can only be called by parent
 */
export const approveTaskCompletion = functions.https.onCall(
  async (data, context) => {
    if (!context.auth) {
      throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
    }
    const { completionId, taskId, childId, familyId } = data;
    if (!completionId || !taskId || !childId || !familyId) {
      throw new functions.https.HttpsError("invalid-argument", "Missing required fields");
    }

    const uid = context.auth.uid;
    const parentDoc = await db.collection("parents").doc(uid).get();
    if (!parentDoc.exists || parentDoc.data()?.familyId !== familyId) {
      throw new functions.https.HttpsError("permission-denied", "Not authorized to approve tasks in this family");
    }

    const completionRef = db.collection("taskCompletions").doc(String(completionId));
    const taskRef = db.collection("tasks").doc(String(taskId));
    const childRef = db.collection("children").doc(String(childId));
    let transactionId: string | null = null;
    let awardedPoints = 0;
    try {
      await db.runTransaction(async (tx) => {
        const completionSnap = await tx.get(completionRef);
        const taskSnap = await tx.get(taskRef);
        const childSnap = await tx.get(childRef);
        if (!completionSnap.exists) {
          throw new functions.https.HttpsError("not-found", "Completion not found");
        }
        const completion = completionSnap.data() || {};
        if (completion.familyId !== familyId) {
          throw new functions.https.HttpsError("permission-denied", "Completion not in family");
        }
        if (completion.taskId !== String(taskId) || completion.childId !== String(childId)) {
          throw new functions.https.HttpsError("invalid-argument", "Completion task or child does not match");
        }
        if (completion.status !== "AWAITING_APPROVAL" && completion.status !== "COMPLETED") {
          throw new functions.https.HttpsError("failed-precondition", "Completion is no longer pending");
        }
        if (!taskSnap.exists || taskSnap.data()?.familyId !== familyId) {
          throw new functions.https.HttpsError("permission-denied", "Task not in family");
        }
        if (!childSnap.exists || childSnap.data()?.familyId !== familyId) {
          throw new functions.https.HttpsError("permission-denied", "Child not in family");
        }

        awardedPoints = Number(taskSnap.data()?.pointValue);
        if (!Number.isFinite(awardedPoints) || awardedPoints < 0) {
          throw new functions.https.HttpsError("failed-precondition", "Task has an invalid point value");
        }
        transactionId = awardedPoints > 0 ? db.collection("pointTransactions").doc().id : null;
        if (transactionId) {
          tx.set(db.collection("pointTransactions").doc(transactionId), {
            familyId,
            childId: String(childId),
            amount: awardedPoints,
            type: "TASK_COMPLETION",
            relatedId: String(completionId),
            description: `Task completed: ${data.taskName || taskSnap.data()?.name || ""}`,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
            createdBy: uid,
            isReversed: false,
          });
        }
        tx.update(completionRef, {
          status: "APPROVED",
          approvedAt: admin.firestore.FieldValue.serverTimestamp(),
          approvedBy: uid,
          pointsAwarded: awardedPoints,
          pointTransactionId: transactionId,
          notes: data.message || "",
        });
        if (awardedPoints > 0) {
          tx.update(childRef, {
            activePoints: admin.firestore.FieldValue.increment(awardedPoints),
            totalPointsEarned: admin.firestore.FieldValue.increment(awardedPoints),
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          });
        }
      });
      await touchFamily(familyId);
      return { success: true, transactionId, message: "Task approved and points awarded" };
    } catch (error: any) {
      if (error instanceof functions.https.HttpsError) throw error;
      console.error("Error approving task:", error);
      throw new functions.https.HttpsError("internal", "Could not approve task");
    }
  }
);

/** Reject a task completion. */
export const rejectTaskCompletion = functions.https.onCall(
  async (data, context) => {
    if (!context.auth) {
      throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
    }
    const { completionId, familyId, reason } = data;
    if (!completionId || !familyId) {
      throw new functions.https.HttpsError("invalid-argument", "Missing required fields");
    }
    const parentDoc = await db.collection("parents").doc(context.auth.uid).get();
    if (!parentDoc.exists || parentDoc.data()?.familyId !== familyId) {
      throw new functions.https.HttpsError("permission-denied", "Not authorized");
    }

    const completionRef = db.collection("taskCompletions").doc(String(completionId));
    try {
      await db.runTransaction(async (tx) => {
        const completionSnap = await tx.get(completionRef);
        if (!completionSnap.exists || completionSnap.data()?.familyId !== familyId) {
          throw new functions.https.HttpsError("permission-denied", "Completion not in family");
        }
        const status = completionSnap.data()?.status;
        if (status !== "AWAITING_APPROVAL" && status !== "COMPLETED") {
          throw new functions.https.HttpsError("failed-precondition", "Completion is no longer pending");
        }
        tx.update(completionRef, {
          status: "REJECTED",
          notes: reason || "",
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        });
      });
      await touchFamily(familyId);
      return { success: true, message: "Task rejected" };
    } catch (error: any) {
      if (error instanceof functions.https.HttpsError) throw error;
      console.error("Error rejecting task:", error);
      throw new functions.https.HttpsError("internal", "Could not reject task");
    }
  }
);

// MARK: - Reward Approval & Point Deduction

/** Approve a reward claim and deduct its stored point cost. */
export const approveRewardClaim = functions.https.onCall(
  async (data, context) => {
    if (!context.auth) {
      throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
    }
    const { claimId, rewardId, childId, familyId } = data;
    if (!claimId || !rewardId || !childId || !familyId) {
      throw new functions.https.HttpsError("invalid-argument", "Missing required fields");
    }
    const uid = context.auth.uid;
    const parentDoc = await db.collection("parents").doc(uid).get();
    if (!parentDoc.exists || parentDoc.data()?.familyId !== familyId) {
      throw new functions.https.HttpsError("permission-denied", "Not authorized");
    }

    const claimRef = db.collection("rewardClaims").doc(String(claimId));
    let transactionId: string | null = null;
    try {
      await db.runTransaction(async (tx) => {
        const claimSnap = await tx.get(claimRef);
        if (!claimSnap.exists) {
          throw new functions.https.HttpsError("not-found", "Claim not found");
        }
        const claim = claimSnap.data() || {};
        if (claim.familyId !== familyId) {
          throw new functions.https.HttpsError("permission-denied", "Claim not in family");
        }
        if (claim.rewardId !== String(rewardId) || claim.childId !== String(childId)) {
          throw new functions.https.HttpsError("invalid-argument", "Claim reward or child does not match");
        }
        if (claim.status !== "CLAIMED") {
          throw new functions.https.HttpsError("failed-precondition", "Claim is no longer pending");
        }

        const rewardRef = db.collection("rewards").doc(String(rewardId));
        const childRef = db.collection("children").doc(String(childId));
        const rewardSnap = await tx.get(rewardRef);
        const childSnap = await tx.get(childRef);
        if (!rewardSnap.exists || rewardSnap.data()?.familyId !== familyId) {
          throw new functions.https.HttpsError("permission-denied", "Reward not in family");
        }
        if (!childSnap.exists || childSnap.data()?.familyId !== familyId) {
          throw new functions.https.HttpsError("permission-denied", "Child not in family");
        }
        const deductionCost = Number(rewardSnap.data()?.pointCost);
        if (!Number.isFinite(deductionCost) || deductionCost < 0) {
          throw new functions.https.HttpsError("failed-precondition", "Reward has an invalid point cost");
        }
        const balance = Number(childSnap.data()?.activePoints ?? 0);
        if (balance < deductionCost) {
          throw new functions.https.HttpsError("failed-precondition", "Insufficient points");
        }

        transactionId = deductionCost > 0 ? db.collection("pointTransactions").doc().id : null;
        if (transactionId) {
          tx.set(db.collection("pointTransactions").doc(transactionId), {
            familyId,
            childId: String(childId),
            amount: -deductionCost,
            type: "REWARD_REDEMPTION",
            relatedId: String(claimId),
            description: `Reward claimed: ${data.rewardName || rewardSnap.data()?.name || ""}`,
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
            createdBy: uid,
            isReversed: false,
          });
        }
        tx.update(claimRef, {
          status: "APPROVED",
          approvedAt: admin.firestore.FieldValue.serverTimestamp(),
          approvedBy: uid,
          pointDeductionTransactionId: transactionId,
          notes: data.message || "",
        });
        if (deductionCost > 0) {
          tx.update(childRef, {
            activePoints: admin.firestore.FieldValue.increment(-deductionCost),
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          });
        }
      });
      await touchFamily(familyId);
      return { success: true, transactionId, message: "Reward approved" };
    } catch (error: any) {
      if (error instanceof functions.https.HttpsError) throw error;
      console.error("Error approving reward:", error);
      throw new functions.https.HttpsError("internal", "Could not approve reward");
    }
  }
);

// MARK: - Snapshot sync (cross-device)

/**
 * Merges the full family snapshot sent by the parent app.
 *
 * The iOS app pushes its local state after every mutation so families stay in
 * sync across all devices (parent phones + the shared kids iPad). This runs
 * with admin privileges, which is how the app can reconcile the point ledger
 * even though Firestore rules keep raw client ledger writes blocked.
 */
const pushFamilySnapshotHandler = async (data: any, context: functions.https.CallableContext) => {
  if (!context.auth) {
    throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
  }
  const uid = context.auth.uid;
  const familyId = String(data?.familyId || "");

  if (!familyId) {
    throw new functions.https.HttpsError("invalid-argument", "familyId is required");
  }

  const parentDoc = await db.collection("parents").doc(uid).get();
  if (!parentDoc.exists || parentDoc.data()?.familyId !== familyId) {
    throw new functions.https.HttpsError("permission-denied", "Not authorized for this family");
  }

  const now = admin.firestore.FieldValue.serverTimestamp();
  const deleted: Record<string, string[]> = {
    children: [],
    tasks: [],
    completions: [],
    rewards: [],
    claims: [],
    transactions: [],
    achievements: [],
    wishlistItems: [],
  };

  const collectionMap: Record<string, string> = {
    children: "children",
    tasks: "tasks",
    completions: "taskCompletions",
    rewards: "rewards",
    claims: "rewardClaims",
    transactions: "pointTransactions",
    achievements: "achievements",
    wishlistItems: "wishlistItems",
  };

  // Delete tombstoned docs (family-scoped). Chunk commits under the 500-op limit.
  let batch = db.batch();
  let batchCount = 0;
  const flushBatch = async () => {
    if (batchCount > 0) {
      await batch.commit();
      batch = db.batch();
      batchCount = 0;
    }
  };

  for (const [key, collection] of Object.entries(collectionMap)) {
    const ids = data?.[`removed${key.charAt(0).toUpperCase()}${key.slice(1)}`]
      ?? (key === "children" ? data?.removedChildren : undefined)
      ?? [];
    const idList: string[] = Array.isArray(ids) ? ids.map(String) : [];
    for (let offset = 0; offset < idList.length; offset += 100) {
      const idsChunk = idList.slice(offset, offset + 100).filter(Boolean);
      if (idsChunk.length === 0) continue;
      const refs = idsChunk.map((id) => db.collection(collection).doc(id));
      const snapshots = await db.getAll(...refs);
      for (let index = 0; index < snapshots.length; index += 1) {
        const existing = snapshots[index];
        if (existing.exists && existing.data()?.familyId === familyId) {
          batch.delete(refs[index]);
          batchCount += 1;
          deleted[key].push(idsChunk[index]);
          if (batchCount >= 400) {
            await flushBatch();
          }
        }
      }
    }
  }

  const tombstoneId = (collectionKey: string, docId: string) =>
    `${familyId}:${collectionKey}:${docId}`;

  const TERMINAL_STATUSES = new Set(["APPROVED", "REJECTED", "COMPLETED", "RECEIVED"]);
  const PENDING_STATUSES = new Set(["AWAITING_APPROVAL", "CLAIMED", "PENDING"]);

  const upsert = async (collection: string, items: any[], collectionKey: string) => {
    const validItems = (items || []).filter((item) =>
      item && typeof item.id === "string" &&
      (typeof item.familyId !== "string" || item.familyId === familyId)
    );

    // Read existing docs and tombstones in parallel batches instead of doing
    // two or three serial Firestore round trips for every snapshot item.
    for (let offset = 0; offset < validItems.length; offset += 100) {
      const itemsChunk = validItems.slice(offset, offset + 100);
      const refs = itemsChunk.map((item) => db.collection(collection).doc(item.id));
      const tombstoneRefs = itemsChunk.map((item) =>
        db.collection("familyTombstones").doc(tombstoneId(collectionKey, item.id))
      );
      const [existingSnapshots, tombstoneSnapshots] = await Promise.all([
        db.getAll(...refs),
        db.getAll(...tombstoneRefs),
      ]);

      for (let index = 0; index < itemsChunk.length; index += 1) {
        const item = itemsChunk[index];
        const existing = existingSnapshots[index];
        if (tombstoneSnapshots[index].exists) continue;

        // Never overwrite another family's document by ID (cross-tenant write).
        const existingFamily = existing.exists ? existing.data()?.familyId : undefined;
        if (typeof existingFamily === "string" && existingFamily !== familyId) continue;

        let payload = { ...item, familyId };

        // Approval statuses are terminal: a stale full-snapshot push must never
        // flip APPROVED/REJECTED back to AWAITING_APPROVAL / CLAIMED.
        if (collectionKey === "completions" || collectionKey === "claims") {
          const prev = String(existing.data()?.status || "");
          const next = String(item.status || "");
          if (TERMINAL_STATUSES.has(prev) && PENDING_STATUSES.has(next)) {
            const { status: _drop, ...rest } = item;
            payload = { ...rest, familyId, status: prev };
          }
        }

        // Point balances are server-owned. A full iOS snapshot can be stale
        // after reinstall/offline use, so never let it overwrite the balance
        // maintained by callable transactions. Keep existing values on merge.
        if (collectionKey === "children" && existing.exists) {
          const existingData = existing.data() || {};
          payload = {
            ...payload,
            activePoints: existingData.activePoints ?? 0,
            totalPointsEarned: existingData.totalPointsEarned ?? 0,
          };
        }

        batch.set(refs[index], toFirestoreValue(payload), { merge: true });
        batchCount += 1;
        if (batchCount >= 400) {
          await flushBatch();
        }
      }
    }
  };

  if (data?.family && typeof data.family.id === "string") {
    const familyPayload = toFirestoreValue(data.family);
    // Server-owned fields: never accept plan/billing from clients.
    if (familyPayload.settings && typeof familyPayload.settings === "object") {
      delete familyPayload.settings.plan;
      delete familyPayload.settings.billing;
    }
    delete familyPayload.familyCode;
    batch.set(
      db.collection("families").doc(familyId),
      { ...familyPayload, updatedAt: now, serverUpdatedAt: now },
      { merge: true }
    );
    batchCount += 1;

    // Keep familyCode index in sync for co-parent join (never steal another family's code).
    const code = typeof data.family.familyCode === "string"
      ? String(data.family.familyCode).trim().toUpperCase()
      : "";
    if (code) {
      const codeDoc = await db.collection("familyCodes").doc(code).get();
      if (!codeDoc.exists || codeDoc.data()?.familyId === familyId) {
        batch.set(
          db.collection("familyCodes").doc(code),
          { familyId, updatedAt: now },
          { merge: true }
        );
        batchCount += 1;
      }
    }

    // Keep kidsPins index in sync when the client pushes a PIN (ownership-checked).
    const pushedPin = data.family?.settings?.kidsStationPIN
      ? String(data.family.settings.kidsStationPIN).trim()
      : "";
    if (/^\d{4,6}$/.test(pushedPin)) {
      const existingPinSnap = await db.collection("kidsPins").doc(pushedPin).get();
      if (existingPinSnap.exists && existingPinSnap.data()?.familyId !== familyId) {
        throw new functions.https.HttpsError(
          "already-exists",
          "That PIN is already in use. Choose another."
        );
      }
      const existingFamilySnap = await db.collection("families").doc(familyId).get();
      const previousPin = String(existingFamilySnap.data()?.settings?.kidsStationPIN || "").trim();
      batch.set(
        db.collection("kidsPins").doc(pushedPin),
        { familyId, updatedAt: now },
        { merge: true }
      );
      batchCount += 1;
      if (previousPin && previousPin !== pushedPin) {
        const stale = await db.collection("kidsPins").doc(previousPin).get();
        if (stale.exists && stale.data()?.familyId === familyId) {
          batch.delete(db.collection("kidsPins").doc(previousPin));
          batchCount += 1;
        }
      }
    }
  }

  // Free-plan task limit (count after upsert would be too late — check payload).
  const familyForLimits = await db.collection("families").doc(familyId).get();
  const plan = String(familyForLimits.data()?.settings?.plan || "").toLowerCase();
  const email = String(context.auth.token.email || "").trim().toLowerCase();
  const isOwner = email === "xxarzelxx@gmail.com";
  const isPremium = isOwner || plan === "plus" || plan === "pro";
  if (!isPremium && Array.isArray(data?.tasks) && data.tasks.length > 20) {
    throw new functions.https.HttpsError(
      "failed-precondition",
      "Free plan includes 20 chores. Upgrade to Premium for more."
    );
  }

  await upsert("children", data?.children, "children");
  await upsert("tasks", data?.tasks, "tasks");
  await upsert("taskCompletions", data?.completions, "completions");
  await upsert("rewards", data?.rewards, "rewards");
  await upsert("rewardClaims", data?.claims, "claims");
  await upsert("pointTransactions", data?.transactions, "transactions");
  await upsert("achievements", data?.achievements, "achievements");
  await upsert("wishlistItems", data?.wishlistItems, "wishlistItems");

  await flushBatch();
  return { ok: true, familyId, deleted };
};

export const pushFamilySnapshot = functions.https.onCall(async (data, context) => {
  try {
    return await pushFamilySnapshotHandler(data, context);
  } catch (error) {
    console.error("pushFamilySnapshot failed", {
      uid: context.auth?.uid ?? "unauthenticated",
      familyId: String(data?.familyId || ""),
      code: error instanceof functions.https.HttpsError ? error.code : "internal",
      message: error instanceof Error ? error.message : String(error),
    });
    throw error;
  }
});

/**
 * Deletes every Firestore document belonging to the caller's family. Used by the
 * "Reset all data" flow so a subsequent sign-in on any device does not pull the
 * old data back. Deletes the family doc and parent doc last so authorization can
 * still be checked against them for as long as possible.
 */
export const deleteFamilyData = functions.https.onCall(async (_data, context) => {
  if (!context.auth) {
    throw new functions.https.HttpsError("unauthenticated", "Must be logged in");
  }
  const uid = context.auth.uid;
  const parentDoc = await db.collection("parents").doc(uid).get();
  if (!parentDoc.exists) {
    throw new functions.https.HttpsError("not-found", "Parent not found");
  }
  const role = String(parentDoc.data()?.role || "parent");
  if (role !== "owner") {
    throw new functions.https.HttpsError(
      "permission-denied",
      "Only the family owner can delete all family data"
    );
  }
  const familyId = parentDoc.data()?.familyId;
  if (!familyId || typeof familyId !== "string") {
    throw new functions.https.HttpsError("not-found", "Family not found");
  }

  // Thorough wipe (paginated). Partial deletes previously left orphan kids/
  // tasks that resurrected on the next pull (duplicates after reset).
  await deleteAllDocsForFamily(familyId);
  await db.collection("parents").doc(uid).delete();

  return { ok: true, familyId };
});

/**
 * Recursively converts a JSON callable payload into Firestore-safe values,
 * turning ISO-8601 date strings into real dates so Firestore stores timestamps.
 */
function toFirestoreValue(value: unknown): any {
  if (Array.isArray(value)) {
    return value.map(toFirestoreValue);
  }
  if (value && typeof value === "object") {
    const result: Record<string, any> = {};
    for (const [key, val] of Object.entries(value)) {
      result[key] = toFirestoreValue(val);
    }
    return result;
  }
  if (typeof value === "string" && isIsoDate(value)) {
    const date = new Date(value);
    return isNaN(date.getTime()) ? value : date;
  }
  return value;
}

function isIsoDate(value: string): boolean {
  return /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$/.test(value);
}

// MARK: - Scheduled Tasks

/**
 * Generate recurring task instances (daily)
 * Runs every day to create new task instances for recurring tasks
 */
export const generateRecurringTasks = functions.pubsub
  .schedule("every day 00:00")
  .timeZone("America/New_York")
  .onRun(async () => {
    console.log("Generating recurring task instances...");

    try {
      const today = new Date();
      today.setHours(0, 0, 0, 0);

      // Get all active recurring tasks
      const tasksSnapshot = await db
        .collection("tasks")
        .where("isActive", "==", true)
        .where("recurrence.type", "in", ["daily", "weekdays", "weekly"])
        .get();

      let createdCount = 0;

      for (const taskDoc of tasksSnapshot.docs) {
        const task = taskDoc.data();
        const taskId = taskDoc.id;

        // Determine if task should be created for today
        let shouldCreate = false;

        switch (task.recurrence?.type) {
          case "daily":
            shouldCreate = true;
            break;
          case "weekdays":
            const dayOfWeek = today.getDay();
            shouldCreate = dayOfWeek !== 0 && dayOfWeek !== 6; // Not weekend
            break;
          case "weekly":
            // Weekly on Mondays (calendar week start).
            shouldCreate = today.getDay() === 1;
            break;
        }

        if (shouldCreate && Array.isArray(task.assignedChildIds) && task.assignedChildIds.length > 0) {
          const dateKey = today.toISOString().split("T")[0];
          for (const childId of task.assignedChildIds) {
            const instanceId = `${taskId}_${childId}_${dateKey}`;
            const instanceRef = db.collection("taskInstances").doc(instanceId);
            const existing = await instanceRef.get();
            if (existing.exists) continue;
            await instanceRef.create({
              taskId,
              familyId: task.familyId,
              childId,
              dueDate: today,
              isCompleted: false,
              createdAt: admin.firestore.FieldValue.serverTimestamp(),
            });
            createdCount++;
          }
        }
      }

      console.log(`Created ${createdCount} task instances`);
      return null;
    } catch (error) {
      console.error("Error generating recurring tasks:", error);
      return null;
    }
  });

// MARK: - Utilities

/**
 * Generate a random 6-digit Kids Station PIN (CSPRNG).
 */
function generateKidsPIN(): string {
  return String(crypto.randomInt(100000, 1000000));
}

/** Human-friendly co-parent join code, e.g. KDO-4F7X. */
function generateFamilyCode(): string {
  const alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
  let suffix = "";
  for (let i = 0; i < 5; i++) {
    suffix += alphabet.charAt(crypto.randomInt(0, alphabet.length));
  }
  return `KDO-${suffix}`;
}

/**
 * Validate that a user is a parent in a specific family
 */
async function validateParentInFamily(
  parentId: string,
  familyId: string
): Promise<boolean> {
  const parentDoc = await db.collection("parents").doc(parentId).get();
  return parentDoc.exists && parentDoc.data()?.familyId === familyId;
}

/**
 * Validate that a child belongs to a family
 */
async function validateChildInFamily(
  childId: string,
  familyId: string
): Promise<boolean> {
  const childDoc = await db.collection("children").doc(childId).get();
  return childDoc.exists && childDoc.data()?.familyId === familyId;
}

// KiddoTasks push notifications: Firestore triggers (taskCompletions /
// rewardClaims / pointTransactions( + the server-managed device-token registry.
export * from "./notifications";


// MARK: - Data Migration (iOS → Web)

interface Child {
  id: string;
  name: string;
  familyId: string;
  avatar: { emoji: string; colorHex: string };
  photoData?: string | null;
  photoURL?: string | null;
  dateOfBirth?: string | null;
  activePoints: number;
  totalPointsEarned: number;
  createdAt?: string;
  updatedAt?: string;
}

interface Task {
  id: string;
  familyId: string;
  name: string;
  description: string;
  icon: string;
  category: string;
  pointValue: number;
  requiresApproval?: boolean;
  approvalBehavior: string;
  assignedChildIds: string[];
  recurrence: { type: string; weekdays?: number[] };
  isActive: boolean;
  createdBy: string;
  createdAt?: string;
  updatedAt?: string;
  version?: number;
}

interface Reward {
  id: string;
  familyId: string;
  name: string;
  description: string;
  icon: string;
  pointCost: number;
  eligibleChildIds: string[];
  requiresApproval?: boolean;
  isActive: boolean;
  createdBy: string;
  createdAt?: string;
  updatedAt?: string;
  version?: number;
}

interface FamilySnapshot {
  family: {
    id: string;
    name: string;
    members: string[];
    familyCode: string;
    settings: Record<string, unknown>;
  };
  children: Child[];
  tasks: Task[];
  rewards: Reward[];
}

/**
 * Migrate data from iOS app into web app.
 * Parent can only migrate into their own family.
 * Web app points are PRESERVED; iOS tasks/rewards/icons are MERGED.
 */
export const migrateDataFromIOS = functions.https.onCall(
  async (data, context) => {
    if (!context.auth) {
      throw new functions.https.HttpsError(
        "unauthenticated",
        "Must be logged in"
      );
    }

    const { snapshot } = data as { snapshot: FamilySnapshot };
    if (!snapshot) {
      throw new functions.https.HttpsError(
        "invalid-argument",
        "Missing snapshot data"
      );
    }

    try {
      const uid = context.auth.uid;

      // Verify parent owns this family
      const parentDoc = await db.collection("parents").doc(uid).get();
      if (!parentDoc.exists) {
        throw new functions.https.HttpsError("permission-denied", "Not authorized");
      }

      const familyId = parentDoc.data()?.familyId;
      if (!familyId) {
        throw new functions.https.HttpsError("permission-denied", "No family found");
      }

      // Only allow migration into the parent's own family
      if (snapshot.family.id !== familyId) {
        throw new functions.https.HttpsError(
          "permission-denied",
          "Cannot migrate into another family"
        );
      }

      const now = admin.firestore.FieldValue.serverTimestamp();
      let updatedCount = 0;

      // Helper: normalize date fields to ISO8601 strings
      const normalizeTask = (task: Task) => ({
        ...task,
        createdAt: typeof task.createdAt === "number" 
          ? new Date(task.createdAt).toISOString() 
          : task.createdAt,
        updatedAt: typeof task.updatedAt === "number"
          ? new Date(task.updatedAt).toISOString()
          : task.updatedAt,
      });

      const normalizeReward = (reward: Reward) => ({
        ...reward,
        createdAt: typeof reward.createdAt === "number"
          ? new Date(reward.createdAt).toISOString()
          : reward.createdAt,
        updatedAt: typeof reward.updatedAt === "number"
          ? new Date(reward.updatedAt).toISOString()
          : reward.updatedAt,
      });

      const normalizeChild = (child: Child) => ({
        ...child,
        dateOfBirth: typeof child.dateOfBirth === "number"
          ? new Date(child.dateOfBirth).toISOString()
          : child.dateOfBirth,
        createdAt: typeof child.createdAt === "number"
          ? new Date(child.createdAt).toISOString()
          : child.createdAt,
        updatedAt: typeof child.updatedAt === "number"
          ? new Date(child.updatedAt).toISOString()
          : child.updatedAt,
      });

      // 1. Update tasks from iOS (overwrites webapp tasks)
      for (const task of snapshot.tasks) {
        const normalized = normalizeTask(task);
        await db.collection("tasks").doc(task.id).set({
          ...normalized,
          familyId,
          updatedAt: now,
          // Ensure createdBy is set to current parent for new tasks
          createdBy: task.createdBy || uid,
        });
        updatedCount++;
      }

      // 2. Update rewards from iOS (overwrites webapp rewards)
      for (const reward of snapshot.rewards) {
        const normalized = normalizeReward(reward);
        await db.collection("rewards").doc(reward.id).set({
          ...normalized,
          familyId,
          updatedAt: now,
          createdBy: reward.createdBy || uid,
        });
        updatedCount++;
      }

      // 3. Update child icons/avatars (PRESERVE webapp points)
      const childrenSnapshot = await db
        .collection("children")
        .where("familyId", "==", familyId)
        .get();

      for (const childDoc of childrenSnapshot.docs) {
        const iosChild = snapshot.children.find((c) => c.id === childDoc.id);
        if (iosChild) {
          const existingData = childDoc.data();
          const normalized = normalizeChild(iosChild);
          await db.collection("children").doc(childDoc.id).update({
            avatar: normalized.avatar,
            photoData: normalized.photoData || null,
            photoURL: normalized.photoURL || null,
            dateOfBirth: normalized.dateOfBirth || null,
            // PRESERVE existing points from web app
            activePoints: existingData?.activePoints ?? 0,
            totalPointsEarned: existingData?.totalPointsEarned ?? 0,
            updatedAt: now,
          });
          updatedCount++;
        }
      }

      // 4. Update recurring task weekdays
      for (const task of snapshot.tasks) {
        if (
          task.recurrence.type === "weekdays" &&
          Array.isArray(task.recurrence.weekdays)
        ) {
          await db
            .collection("tasks")
            .doc(task.id)
            .update({
              "recurrence.weekdays": task.recurrence.weekdays,
              updatedAt: now,
            });
        }
      }

      await touchFamily(familyId);

      console.log(
        `[Migration] Success: updated ${updatedCount} docs for family ${familyId}`
      );

      return {
        success: true,
        message: `Migration completed: ${updatedCount} items updated`,
      };
    } catch (error: any) {
      console.error("[Migration] Error:", error);
      throw new functions.https.HttpsError(
        "internal",
        error.message || "Migration failed"
      );
    }
  }
);


/**
 * Admin function to fix date format issues in already-migrated data.
 * Converts numeric timestamps to ISO8601 strings in tasks, rewards, and children.
 * Call this ONCE after a problematic migration to repair the data.
 */
export const fixMigrationDateFormats = functions.https.onCall(
  async (data, context) => {
    // Only allow authenticated users to call this
    if (!context.auth) {
      throw new functions.https.HttpsError(
        "unauthenticated",
        "Must be logged in"
      );
    }

    const { familyId } = data as { familyId: string };
    if (!familyId) {
      throw new functions.https.HttpsError(
        "invalid-argument",
        "Missing familyId"
      );
    }

    try {
      const uid = context.auth.uid;

      // Verify parent owns this family using Admin SDK (has permissions)
      const parentDoc = await admin.firestore().collection("parents").doc(uid).get();
      if (!parentDoc.exists) {
        throw new functions.https.HttpsError("permission-denied", "Parent not found");
      }

      const userFamilyId = parentDoc.data()?.familyId;
      if (userFamilyId !== familyId) {
        throw new functions.https.HttpsError(
          "permission-denied",
          "Can only fix own family data"
        );
      }

      let fixedCount = 0;
      const now = admin.firestore.FieldValue.serverTimestamp();

      // Fix tasks
      const tasksSnapshot = await admin.firestore()
        .collection("tasks")
        .where("familyId", "==", familyId)
        .get();

      for (const taskDoc of tasksSnapshot.docs) {
        const task = taskDoc.data();
        const updates: Record<string, any> = {};
        let needsUpdate = false;

        if (typeof task.createdAt === "number") {
          updates.createdAt = new Date(task.createdAt).toISOString();
          needsUpdate = true;
        }
        if (typeof task.updatedAt === "number") {
          updates.updatedAt = new Date(task.updatedAt).toISOString();
          needsUpdate = true;
        }

        if (needsUpdate) {
          updates.updatedAt = now;
          await taskDoc.ref.update(updates);
          fixedCount++;
        }
      }

      // Fix rewards
      const rewardsSnapshot = await admin.firestore()
        .collection("rewards")
        .where("familyId", "==", familyId)
        .get();

      for (const rewardDoc of rewardsSnapshot.docs) {
        const reward = rewardDoc.data();
        const updates: Record<string, any> = {};
        let needsUpdate = false;

        if (typeof reward.createdAt === "number") {
          updates.createdAt = new Date(reward.createdAt).toISOString();
          needsUpdate = true;
        }
        if (typeof reward.updatedAt === "number") {
          updates.updatedAt = new Date(reward.updatedAt).toISOString();
          needsUpdate = true;
        }

        if (needsUpdate) {
          updates.updatedAt = now;
          await rewardDoc.ref.update(updates);
          fixedCount++;
        }
      }

      // Fix children
      const childrenSnapshot = await admin.firestore()
        .collection("children")
        .where("familyId", "==", familyId)
        .get();

      for (const childDoc of childrenSnapshot.docs) {
        const child = childDoc.data();
        const updates: Record<string, any> = {};
        let needsUpdate = false;

        if (typeof child.dateOfBirth === "number") {
          updates.dateOfBirth = new Date(child.dateOfBirth).toISOString();
          needsUpdate = true;
        }
        if (typeof child.createdAt === "number") {
          updates.createdAt = new Date(child.createdAt).toISOString();
          needsUpdate = true;
        }
        if (typeof child.updatedAt === "number") {
          updates.updatedAt = new Date(child.updatedAt).toISOString();
          needsUpdate = true;
        }

        if (needsUpdate) {
          updates.updatedAt = now;
          await childDoc.ref.update(updates);
          fixedCount++;
        }
      }

      await touchFamily(familyId);

      console.log(
        `[FixMigration] Fixed ${fixedCount} docs with date format issues in family ${familyId}`
      );

      return {
        success: true,
        message: `Fixed date formats in ${fixedCount} documents`,
        fixedCount,
      };
    } catch (error: any) {
      console.error("[FixMigration] Error:", error);
      throw new functions.https.HttpsError(
        "internal",
        error.message || "Cleanup failed"
      );
    }
  }
);
