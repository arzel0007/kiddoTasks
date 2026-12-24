"use client";

import { useMemo, useState } from "react";
import Link from "next/link";
import { useFamilyStore } from "@/lib/family-store";
import { ChildAvatar } from "@/lib/ui";
import { PageSkeleton } from "@/components/skeleton";
import { IconCheck, IconGift, IconList, IconUsers, IconX } from "@/components/icons";
import { birthdayMessage, upcomingBirthdays } from "@/lib/birthdays";
import { toast } from "@/components/toast";
import { errorMessage } from "@/lib/errors";
import { FamilyLoadError } from "@/components/family-load-error";
import { Modal } from "@/components/ui/modal";

/** "Today at 3:20 PM" / "Yesterday at 5:05 PM" / "Sep 12, 2025 at 2:10 PM". */
function formatFriendlyWhen(value?: string | null): string {
  if (!value) return "Just now";
  const d = new Date(value);
  if (Number.isNaN(d.getTime())) return "Just now";
  const time = d.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
  const day = new Date();
  day.setHours(0, 0, 0, 0);
  const that = new Date(d);
  that.setHours(0, 0, 0, 0);
  const diffDays = Math.round((day.getTime() - that.getTime()) / 86400000);
  if (diffDays === 0) return `Today at ${time}`;
  if (diffDays === 1) return `Yesterday at ${time}`;
  return `${d.toLocaleDateString(undefined, { month: "short", day: "numeric", year: "numeric" })} at ${time}`;
}

export default function TodayPage() {
  const {
    family,
    children,
    tasks,
    completions,
    claims,
    rewards,
    loading,
    error,
    approveTaskCompletion,
    rejectTaskCompletion,
    approveRewardClaim,
    rejectRewardClaim,
  } = useFamilyStore();
  const [pendingActions, setPendingActions] = useState<Record<string, "approve" | "decline">>({});

  function setPendingAction(id: string, action: "approve" | "decline" | null) {
    setPendingActions((current) => {
      const next = { ...current };
      if (action) next[id] = action;
      else delete next[id];
      return next;
    });
  }
  const [resolvedCompletions, setResolvedCompletions] = useState<Array<{
    item: (typeof completions)[number];
    result: string;
  }>>([]);
  const [resolvedClaims, setResolvedClaims] = useState<Array<{
    item: (typeof claims)[number];
    result: string;
  }>>([]);
  const [rejectingCompletion, setRejectingCompletion] = useState<{ id: string; taskId: string; childId: string } | null>(null);
  const [declineReason, setDeclineReason] = useState("");

  const pendingApprovals = useMemo(
    () => completions.filter((c) => c.status === "AWAITING_APPROVAL").sort((a, b) => Date.parse(a.completedAt ?? "") - Date.parse(b.completedAt ?? "")),
    [completions]
  );
  const pendingClaims = useMemo(
    () => claims.filter((c) => c.status === "CLAIMED").sort((a, b) => Date.parse(a.claimedAt ?? "") - Date.parse(b.claimedAt ?? "")),
    [claims]
  );
  const activeTasks = tasks.filter((t) => t.isActive);
  const birthdays = useMemo(() => upcomingBirthdays(children), [children]);

  function showResolvedCompletion(item: (typeof completions)[number], result: string) {
    setResolvedCompletions((current) => [
      ...current.filter((entry) => entry.item.id !== item.id),
      { item, result },
    ]);
    window.setTimeout(() => {
      setResolvedCompletions((current) => current.filter((entry) => entry.item.id !== item.id));
    }, 1000);
  }

  function showResolvedClaim(item: (typeof claims)[number], result: string) {
    setResolvedClaims((current) => [
      ...current.filter((entry) => entry.item.id !== item.id),
      { item, result },
    ]);
    window.setTimeout(() => {
      setResolvedClaims((current) => current.filter((entry) => entry.item.id !== item.id));
    }, 1000);
  }

  const approvalRows = [
    ...pendingApprovals,
    ...resolvedCompletions
      .filter(({ item }) => !pendingApprovals.some((pending) => pending.id === item.id))
      .map(({ item }) => item),
  ];
  const claimRows = [
    ...pendingClaims,
    ...resolvedClaims
      .filter(({ item }) => !pendingClaims.some((pending) => pending.id === item.id))
      .map(({ item }) => item),
  ];

  async function onApproveCompletion(c: (typeof completions)[number]) {
    setPendingAction(c.id, "approve");
    try {
      const task = tasks.find((t) => t.id === c.taskId);
      await approveTaskCompletion({
        completionId: c.id,
        taskId: c.taskId,
        childId: c.childId,
        taskName: task?.name,
      });
      showResolvedCompletion(c, "Approved ✓");
      toast.success("Mission approved ★");
    } catch (e) {
      toast.error(errorMessage(e, "Couldn’t approve mission"));
    } finally {
      setPendingAction(c.id, null);
    }
  }

  async function onRejectCompletion(c: { id: string }, reason: string) {
    setPendingAction(c.id, "decline");
    try {
      await rejectTaskCompletion({ completionId: c.id, reason: reason.trim() });
      const completion = completions.find((item) => item.id === c.id);
      if (completion) showResolvedCompletion(completion, "Declined ✓");
      toast.success("Mission declined");
      setRejectingCompletion(null);
      setDeclineReason("");
    } catch (e) {
      toast.error(errorMessage(e, "Couldn’t decline mission"));
    } finally {
      setPendingAction(c.id, null);
    }
  }

  async function onApproveClaim(c: (typeof claims)[number]) {
    setPendingAction(c.id, "approve");
    try {
      const reward = rewards.find((r) => r.id === c.rewardId);
      await approveRewardClaim({
        claimId: c.id,
        rewardId: c.rewardId,
        childId: c.childId,
        pointCost: reward?.pointCost ?? 0,
        rewardName: reward?.name,
      });
      const claim = claims.find((item) => item.id === c.id);
      if (claim) showResolvedClaim(claim, "Approved ✓");
      toast.success("Reward approved 🎁");
    } catch (e) {
      toast.error(errorMessage(e, "Couldn’t approve reward"));
    } finally {
      setPendingAction(c.id, null);
    }
  }

  async function onRejectClaim(c: { id: string }) {
    setPendingAction(c.id, "decline");
    try {
      await rejectRewardClaim({ claimId: c.id });
      const claim = claims.find((item) => item.id === c.id);
      if (claim) showResolvedClaim(claim, "Declined ✓");
      toast.success("Reward declined");
    } catch (e) {
      toast.error(errorMessage(e, "Couldn’t decline reward"));
    } finally {
      setPendingAction(c.id, null);
    }
  }

  if (loading && !family) {
    return <PageSkeleton rows={3} />;
  }

  if (error && !family) {
    return <FamilyLoadError message={error} />;
  }

  if (!family) {
    return (
      <div className="card text-center">
        <p className="text-4xl">👋</p>
        <p className="mt-2 font-semibold">Setting up your family…</p>
      </div>
    );
  }

  const reviews = pendingApprovals.length + pendingClaims.length;
  return (
    <div className="space-y-4">
      <section className="trail-panel" aria-label="Family overview">
        <p className="text-xs font-bold uppercase tracking-widest">Family today</p>
        <h1 className="mt-1 text-2xl font-bold tracking-tight" aria-live="polite">
          {reviews ? `${reviews} ${reviews === 1 ? "request" : "requests"} to review` : "All caught up"}
        </h1>
        <nav className="mt-3 flex flex-wrap gap-2" aria-label="Jump to reviews">
          <a className="trail-link" href="#missions"><IconCheck size={18} /> Missions · {pendingApprovals.length}</a>
          <a className="trail-link" href="#requests"><IconGift size={18} /> Rewards · {pendingClaims.length}</a>
        </nav>
      </section>
      {/* Birthday reminders (next 7 days) */}
      {birthdays.length > 0 && (
        <div className="space-y-2">
          {birthdays.map((b) => (
            <div
              key={b.id}
              className="flex items-center gap-3 rounded-card border border-border p-3"
              style={{ background: "var(--color-reward-light)" }}
            >
              <span className="text-xl">🎂</span>
              <div>
                <p className="text-sm font-semibold">
                  {b.isToday
                    ? `Happy birthday, ${b.name}!`
                    : birthdayMessage(b)}
                </p>
                <p className="text-xs text-ink-secondary">
                  {b.isToday ? "Make their day special" : "Coming up soon"}
                </p>
              </div>
            </div>
          ))}
        </div>
      )}

      <Modal
        open={Boolean(rejectingCompletion)}
        title="Decline this mission?"
        description={`${children.find((child) => child.id === rejectingCompletion?.childId)?.name ?? "Your child"}${tasks.find((task) => task.id === rejectingCompletion?.taskId)?.name ? ` · ${tasks.find((task) => task.id === rejectingCompletion?.taskId)?.name}` : ""} can try this mission again. Add a note if you’d like to explain what to change.`}
        onClose={() => setRejectingCompletion(null)}
      >
        <label htmlFor="decline-reason" className="mb-1 block font-semibold text-ink">
          Note for your child (optional)
        </label>
        <textarea
          id="decline-reason"
          className="field-input min-h-24 w-full"
          value={declineReason}
          onChange={(event) => setDeclineReason(event.target.value)}
          placeholder="What should they try next time?"
        />
        <div className="mt-4 flex justify-end gap-2">
          <button type="button" className="btn-secondary" onClick={() => setRejectingCompletion(null)}>
            Cancel
          </button>
          <button
            type="button"
            className="btn-primary"
            disabled={!rejectingCompletion || Boolean(rejectingCompletion && pendingActions[rejectingCompletion.id])}
            onClick={() => rejectingCompletion && void onRejectCompletion(rejectingCompletion, declineReason)}
          >
            {Boolean(rejectingCompletion && pendingActions[rejectingCompletion.id]) ? "Declining…" : "Decline mission"}
          </button>
        </div>
      </Modal>
      <section id="missions" tabIndex={-1} className="card scroll-mt-32">
        <div className="mb-3 flex items-center justify-between gap-2">
          <div className="flex items-center gap-2">
            <IconCheck size={18} className="text-primary" />
            <h2 className="font-bold">Waiting for approval</h2>
          </div>
          <span className="rounded-pill bg-primary-light px-2.5 py-1 text-xs font-bold text-ink" aria-label={`${pendingApprovals.length} missions waiting for approval`}>
            {pendingApprovals.length}
          </span>
        </div>
        {approvalRows.length === 0 ? (
          <p className="text-sm text-ink-secondary">No missions waiting. Nice! 🎉</p>
        ) : (
          <ul className="motion-stagger space-y-2">
            {approvalRows.map((c) => {
              const result = resolvedCompletions.find((entry) => entry.item.id === c.id)?.result;
              const child = children.find((k) => k.id === c.childId);
              const task = tasks.find((t) => t.id === c.taskId);
              return (
                <li
                  key={c.id}
                  className={`approval-row flex items-center gap-3 rounded-xl bg-surface p-3 ${result ? "approval-row--success" : ""}`}
                  aria-busy={Boolean(pendingActions[c.id])}
                >
                  {child && (
                    <ChildAvatar emoji={child.avatar.emoji} colorHex={child.avatar.colorHex}
                      photoURL={child.photoURL} photoData={child.photoData} size={36} name={child.name} />
                  )}
                  <div className="approval-row__details min-w-0 flex-1">
                    <p className="text-sm font-semibold">
                      {child?.name ?? "Child"}
                      {task ? ` · ${task.name}` : ""}
                    </p>
                    <p className="text-xs text-ink-secondary">
                      {formatFriendlyWhen(c.completedAt)}{task && ` · ${task.pointValue} stars`}
                    </p>
                  </div>
                  {result ? <span className="motion-success" role="status">{result}</span> : <div className="approval-row__actions flex shrink-0 gap-1.5">
                    <button
                      type="button"
                      className="btn-secondary btn-compact"
                      disabled={Boolean(pendingActions[c.id])}
                      onClick={() => { setRejectingCompletion(c); setDeclineReason(""); }}
                    >
                      <IconX size={14} />
                      {pendingActions[c.id] === "decline" ? "Declining…" : "Decline"}
                    </button>
                    <button
                      type="button"
                      className="btn-primary btn-compact"
                      disabled={Boolean(pendingActions[c.id])}
                      onClick={() => void onApproveCompletion(c)}
                    >
                      <IconCheck size={14} />
                      {pendingActions[c.id] === "approve" ? "Approving…" : "Approve"}
                    </button>
                  </div>}
                </li>
              );
            })}
          </ul>
        )}
      </section>

      <section id="requests" tabIndex={-1} className="card scroll-mt-32">
        <div className="mb-3 flex items-center gap-2">
          <IconGift size={18} className="text-primary" />
          <h2 className="flex-1 font-bold">Reward requests</h2>
          <span className="rounded-pill bg-reward-light px-2.5 py-1 text-xs font-bold">{pendingClaims.length}</span>
        </div>
        {claimRows.length === 0 ? (
          <p className="text-sm text-ink-secondary">No reward requests right now.</p>
        ) : (
          <ul className="motion-stagger space-y-2">
            {claimRows.map((c) => {
              const result = resolvedClaims.find((entry) => entry.item.id === c.id)?.result;
              const child = children.find((k) => k.id === c.childId);
              const reward = rewards.find((r) => r.id === c.rewardId);
              return (
                <li
                  key={c.id}
                  className={`approval-row flex items-center gap-3 rounded-xl bg-surface p-3 ${result ? "approval-row--success" : ""}`}
                  aria-busy={Boolean(pendingActions[c.id])}
                >
                  {child && (
                    <ChildAvatar emoji={child.avatar.emoji} colorHex={child.avatar.colorHex}
                      photoURL={child.photoURL} photoData={child.photoData} size={36} name={child.name} />
                  )}
                  <div className="approval-row__details min-w-0 flex-1">
                    <p className="text-sm font-semibold">
                      {child?.name ?? "Child"}
                      {reward ? ` wants “${reward.name}”` : " wants a reward"}
                    </p>
                    <p className="text-xs text-ink-secondary">
                      {formatFriendlyWhen(c.claimedAt)}{reward && ` · Costs ${reward.pointCost} stars`}
                    </p>
                  </div>
                  {result ? <span className="motion-success" role="status">{result}</span> : <div className="approval-row__actions flex shrink-0 gap-1.5">
                    <button
                      type="button"
                      className="btn-secondary btn-compact"
                      disabled={Boolean(pendingActions[c.id])}
                      onClick={() => void onRejectClaim(c)}
                    >
                      <IconX size={14} />
                      {pendingActions[c.id] === "decline" ? "Declining…" : "Decline"}
                    </button>
                    <button
                      type="button"
                      className="btn-primary btn-compact"
                      disabled={Boolean(pendingActions[c.id])}
                      onClick={() => void onApproveClaim(c)}
                    >
                      <IconCheck size={14} />
                      {pendingActions[c.id] === "approve" ? "Approving…" : "Approve"}
                    </button>
                  </div>}
                </li>
              );
            })}
          </ul>
        )}
      </section>

      {/* Metric cards — white / semantic tint only (Calm Adventure) */}
      <div className="grid grid-cols-2 gap-3">
        <MetricCard
          label="Active chores"
          value={activeTasks.length}
          icon={<IconList size={18} />}
        />
        <MetricCard
          label="Kids"
          value={children.length}
          icon={<IconUsers size={18} />}
          variant="success"
        />
      </div>

      <section className="card">
        <div className="mb-3 flex items-center gap-2">
          <IconUsers size={18} className="text-primary" />
          <h2 className="font-bold">Kids today</h2>
        </div>
        {children.length === 0 ? (
          <div className="rounded-xl bg-surface p-4 text-center">
            <p className="text-sm text-ink-secondary">Add a child to see today’s mission progress.</p>
            <Link href="/parent/family" className="btn-secondary mt-3 inline-flex w-auto px-4">
              Add a child
            </Link>
          </div>
        ) : (
          <ul className="space-y-3">
            {children.map((c) => {
              const due = activeTasks.filter(
                (t) => t.assignedChildIds.length === 0 || t.assignedChildIds.includes(c.id)
              ).length;
              return (
                <li key={c.id} className="flex items-center gap-3">
                  <ChildAvatar
                    emoji={c.avatar.emoji}
                    colorHex={c.avatar.colorHex}
                    photoURL={c.photoURL}
                    photoData={c.photoData}
                    size={44}
                    name={c.name}
                  />
                  <div className="min-w-0 flex-1">
                    <p className="truncate font-semibold">{c.name}</p>
                    <p className="text-sm text-ink-secondary">{due} active missions</p>
                  </div>
                  <span
                    className="rounded-pill px-2.5 py-1 text-xs font-bold text-ink"
                    style={{ background: "var(--color-reward-light)" }}
                    aria-label={`${c.activePoints} stars`}
                  >
                    ★ {c.activePoints}
                  </span>
                </li>
              );
            })}
          </ul>
        )}
      </section>
    </div>
  );
}

function MetricCard({
  label,
  value,
  icon,
  variant,
}: {
  label: string;
  value: number;
  icon: React.ReactNode;
  variant?: "reward" | "success";
}) {
  const cls =
    variant === "reward"
      ? "metric-card metric-card--reward"
      : variant === "success"
        ? "metric-card metric-card--success"
        : "metric-card";
  const iconWrap =
    variant === "reward"
      ? "metric-card__icon"
      : variant === "success"
        ? "metric-card__icon"
        : "metric-card__icon";
  return (
    <div className={cls}>
      <div className={iconWrap}>{icon}</div>
      <p className="metric-card__value mt-2">{value}</p>
      <p className="metric-card__label mt-1">{label}</p>
    </div>
  );
}
