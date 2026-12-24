# Shared Firebase API

The iOS and web apps share the same Firebase callable functions in project
`kiddotasks-app` (region `us-central1`). Call them through each platform's
Firebase Functions SDK so Firebase Auth credentials are attached automatically.
The functions are reachable by both clients; parent operations require an
authenticated parent whose `parents/{uid}.familyId` matches the request.

## Parent approval operations

| Callable | Request fields | Effect |
| --- | --- | --- |
| `approveTaskCompletion` | `familyId`, `completionId`, `taskId`, `childId`; optional `message` | Transactionally approves one completion, awards its task points once, and writes a point transaction. |
| `rejectTaskCompletion` | `familyId`, `completionId`; optional `reason` | Transactionally rejects one pending completion. |
| `approveRewardClaim` | `familyId`, `claimId`, `rewardId`, `childId`; optional `message` | Transactionally approves one claim, deducts its stored cost once, and writes a point transaction. |
| `rejectRewardClaim` | `familyId`, `claimId`; optional `reason` | Transactionally rejects one pending claim. |
| `adjustChildPoints` | `familyId`, `childId`, and either `amount` or `targetBalance`; optional `reason` | Applies and records one manual balance adjustment. |

Every successful lifecycle callable bumps `families/{familyId}.serverUpdatedAt`.
The web parent workspace listens to that document and reloads the family; iOS
listens to it and performs a cloud refresh. `pushFamilySnapshot` is the bulk
family sync callable and preserves existing Firestore point balances and
terminal completion/claim statuses when an older client snapshot arrives.

Do not write approval statuses, child balances, or point transactions directly
from a client. Route those changes through the callables above.
