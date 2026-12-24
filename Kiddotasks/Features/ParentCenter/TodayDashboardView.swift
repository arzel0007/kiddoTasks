import SwiftUI
import Charts

/// The Today tab: branded header, metric tiles, a weekly stars chart, per-child
/// progress, and the pending approval queues.
struct TodayDashboardView: View {
    var onOpenFamily: () -> Void = {}
    @Environment(AppState.self) private var appState
    @State private var rejectReason = ""
    @State private var rejectingCompletion: TaskCompletion?
    @State private var approveMessage = ""
    @State private var approvingCompletion: TaskCompletion?
    @State private var approveClaimMessage = ""
    @State private var approvingClaim: RewardClaim?
    @State private var showExportButton = false
    
    #if DEBUG
    @State private var debugShowExport = false
    #endif

    /// Aggregates recomputed only when the store revision changes — avoids
    /// scanning transactions twice on every unrelated body pass.
    @State private var totals = LocalFamilyDataStore.TodayTotals(
        starsEarned: 0,
        missionsApproved: 0,
        pendingApprovals: 0,
        pendingRewardRequests: 0,
        tasksDueToday: 0
    )
    @State private var weeklySeries: [LocalFamilyDataStore.DailyPoints] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Pinned header — matches Tasks/Rewards/Family/History.
                header

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: KiddoTasksDesignTokens.Spacing.medium) {
                            reviewOverview(proxy)
                            birthdayBanner
                            pendingApprovalsCard.id("missions")
                            rewardRequestsCard.id("rewards")
                            statTiles
                            childProgress
                            WeeklyStarsCard(series: weeklySeries)
                        }
                        .padding(.horizontal, KiddoTasksDesignTokens.Spacing.medium)
                        .padding(.bottom, KiddoTasksDesignTokens.Spacing.xLarge)
                    }
                    .scrollContentBackground(.hidden)
                    .refreshable { await appState.refreshFamilyFromCloud(showStatus: true) }
                }
            }
            .kiddoPageBackground(KiddoTasksDesignTokens.PageBackgrounds.parentPage)
            .toolbar(.hidden, for: .navigationBar)
            .overlay {
                if appState.isLoading {
                    VStack(spacing: 16) {
                        Text("Loading family data…")
                            .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                        ForEach(0..<4, id: \.self) { _ in
                            SkeletonListRow()
                        }
                    }
                    .padding()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Loading family data")
                    .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .onAppear {
                recomputeAggregates()
                // Pull cloud state so web-submitted missions appear immediately.
                Task { await appState.refreshFamilyFromCloud() }
            }
            .onChange(of: appState.store.dataRevision) { _, _ in
                recomputeAggregates()
            }
            .sheet(item: $rejectingCompletion) { completion in
                ApprovalSheet(
                    title: "Decline mission",
                    subtitle: appState.child(id: completion.childId)?.name ?? "Child",
                    messageLabel: "Reason (optional)",
                    message: $rejectReason,
                    confirmTitle: "Decline",
                    confirmRole: .destructive
                ) {
                    let reason = rejectReason
                    rejectReason = ""
                    rejectingCompletion = nil
                    Task {
                        do {
                            try await appState.rejectMission(completion, reason: reason)
                            appState.toastInfo("Mission declined")
                        } catch {
                            appState.toastError(error.localizedDescription)
                        }
                    }
                } onCancel: {
                    rejectReason = ""
                    rejectingCompletion = nil
                }
                .kiddoBottomSheetFitted()
            }
            .sheet(item: $approvingCompletion) { completion in
                ApprovalSheet(
                    title: "Approve mission",
                    subtitle: [
                        appState.child(id: completion.childId)?.name ?? "Child",
                        PendingCompletionRow.friendlyWhen(completion.completedAt),
                    ].joined(separator: " · "),
                    messageLabel: "Message for child (optional)",
                    message: $approveMessage,
                    confirmTitle: "Approve",
                    confirmRole: .default
                ) {
                    let message = approveMessage.isEmpty ? nil : approveMessage
                    approveMessage = ""
                    approvingCompletion = nil
                    Task {
                        do {
                            try await appState.approveMission(completion, message: message)
                            appState.toastSuccess("Mission approved")
                        } catch {
                            appState.toastError(error.localizedDescription)
                        }
                    }
                } onCancel: {
                    approveMessage = ""
                    approvingCompletion = nil
                }
                .kiddoBottomSheetFitted()
            }
            .sheet(item: $approvingClaim) { claim in
                ApprovalSheet(
                    title: "Approve reward",
                    subtitle: appState.child(id: claim.childId)?.name ?? "Child",
                    messageLabel: "Message for child (optional)",
                    message: $approveClaimMessage,
                    confirmTitle: "Approve",
                    confirmRole: .default
                ) {
                    let message = approveClaimMessage.isEmpty ? nil : approveClaimMessage
                    approveClaimMessage = ""
                    approvingClaim = nil
                    Task {
                        do {
                            try await appState.approveRewardRequest(claim, message: message)
                            appState.toastSuccess("Reward approved")
                        } catch {
                            appState.toastError(error.localizedDescription)
                        }
                    }
                } onCancel: {
                    approveClaimMessage = ""
                    approvingClaim = nil
                }
                .kiddoBottomSheetFitted()
            }
        }
    }

    private func recomputeAggregates() {
        totals = appState.store.todayTotals()
        weeklySeries = appState.store.weeklyPointsSeries()
    }

    // MARK: Birthday banner

    private var birthdayBanner: some View {
        let birthdays = BirthdayReminder.upcomingBirthdays(children: appState.familyChildren)
        let weekBonuses = appState.familyChildren.compactMap { child -> WeekBonus.Status? in
            let s = WeekBonus.status(
                child: child,
                completions: appState.store.completions,
                tasks: appState.store.tasks,
                settings: appState.store.family?.settings ?? .default
            )
            return s.isComplete ? s : nil
        }
        return Group {
            if !birthdays.isEmpty || !weekBonuses.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(weekBonuses, id: \.childId) { bonus in
                        HStack(spacing: 12) {
                            Text("🏆")
                                .font(.system(size: 22))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(bonus.title) — \(bonus.childName)")
                                    .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                                    .fontWeight(.semibold)
                                Text("Completed missions every day this week")
                                    .font(KiddoTasksDesignTokens.Typography.captionLarge)
                                    .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(KiddoTasksDesignTokens.Colors.successLight)
                        }
                    }
                    ForEach(birthdays) { b in
                        HStack(spacing: 12) {
                            Text("🎂")
                                .font(.system(size: 22))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.isToday ? "Happy birthday, \(b.name)!" : BirthdayReminder.message(for: b))
                                    .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                                    .fontWeight(.semibold)
                                Text(b.isToday ? "Make their day special" : "Coming up soon")
                                    .font(KiddoTasksDesignTokens.Typography.captionLarge)
                                    .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(KiddoTasksDesignTokens.Colors.rewardLight)
                        }
                    }
                }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        ArzPageHeader(
            title: "Today",
            subtitle: Date.now.formatted(date: .abbreviated, time: .omitted)
        ) {
            HStack(spacing: 6) {
                FamilyInboxBell()
                Button {
                    appState.clearChildProfile()
                    appState.interfaceOverride = .kids
                } label: {
                    Image(systemName: "ipad.landscape")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(KiddoTasksDesignTokens.Colors.primary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(KiddoTasksDesignTokens.Colors.primary.opacity(0.10)))
                }
                .buttonStyle(KiddoPressStyle())
                .accessibilityLabel("Open Kids Station")
            }
        }
    }

    private func reviewOverview(_ proxy: ScrollViewProxy) -> some View {
        let count = totals.pendingApprovals + totals.pendingRewardRequests
        return VStack(alignment: .leading, spacing: KiddoTasksDesignTokens.Spacing.small) {
            Text("Family today").font(.subheadline.bold())
            Text(count == 0 ? "All caught up" : count == 1 ? "1 request to review" : "\(count) requests to review")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack { reviewLinks(proxy) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading) { reviewLinks(proxy) }
            }
        }
        .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
        .padding(KiddoTasksDesignTokens.Spacing.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottomTrailing) {
            Image(systemName: "mountain.2.fill")
                .resizable().scaledToFit().frame(width: 136)
                .foregroundStyle(KiddoTasksDesignTokens.Colors.primary.opacity(0.13))
                .accessibilityHidden(true)
        }
        .background(KiddoTasksDesignTokens.Colors.primaryLight, in: RoundedRectangle(cornerRadius: 18))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder
    private func reviewLinks(_ proxy: ScrollViewProxy) -> some View {
        Button { proxy.scrollTo("missions", anchor: .top) } label: {
            Label("Missions · \(totals.pendingApprovals)", systemImage: "checkmark.circle")
                .font(.subheadline.bold()).padding(.horizontal, 12).frame(minHeight: 44)
                .background(KiddoTasksDesignTokens.Colors.surface, in: Capsule())
        }
        Button { proxy.scrollTo("rewards", anchor: .top) } label: {
            Label("Rewards · \(totals.pendingRewardRequests)", systemImage: "gift")
                .font(.subheadline.bold()).padding(.horizontal, 12).frame(minHeight: 44)
                .background(KiddoTasksDesignTokens.Colors.rewardLight, in: Capsule())
        }
    }

    // MARK: Stat tiles

    private var statTiles: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
            StatTile(
                value: totals.starsEarned,
                label: "Stars earned today",
                icon: "star.fill",
                color: KiddoTasksDesignTokens.Colors.primaryMuted
            )
            StatTile(
                value: totals.missionsApproved,
                label: "Missions done today",
                icon: "checkmark.circle.fill",
                color: KiddoTasksDesignTokens.Colors.success,
                tinted: true
            )
        }
    }

    // MARK: Children progress

    private var childProgress: some View {
        SectionCard(title: "Kids today", icon: "figure.run", tint: KiddoTasksDesignTokens.Colors.primary) {
            if appState.familyChildren.isEmpty {
                EmptyStateView(
                    emoji: "👋",
                    title: "Add your kids",
                    message: "Create child profiles in the Family tab so missions can be assigned.",
                    actionTitle: "Add kids"
                ) {
                    onOpenFamily()
                }
                .frame(minHeight: 180)
            } else {
                VStack(spacing: KiddoTasksDesignTokens.Spacing.small) {
                    ForEach(appState.familyChildren) { child in
                        ChildProgressRow(child: child, store: appState.store)
                    }
                }
            }
        }
    }

    // MARK: Pending approvals

    private var pendingApprovalsCard: some View {
        SectionCard(
            title: totals.pendingApprovals > 0
                ? "Waiting for approval (\(totals.pendingApprovals))"
                : "Waiting for approval",
            icon: "checkmark.seal.fill",
            tint: KiddoTasksDesignTokens.Colors.primary
        ) {
            let pending = appState.store.pendingCompletions()
            if pending.isEmpty {
                EmptyListHint(
                    emoji: "✨",
                    title: "No missions waiting. Nice!"
                )
            } else {
                VStack(spacing: KiddoTasksDesignTokens.Spacing.small) {
                    ForEach(pending) { completion in
                        PendingCompletionRow(
                            completion: completion,
                            childName: appState.child(id: completion.childId)?.name ?? "Child",
                            task: appState.task(id: completion.taskId),
                            onApprove: { approvingCompletion = completion },
                            onDecline: { rejectingCompletion = completion }
                        )
                    }
                }
            }
        }
    }

    // MARK: Reward requests

    private var rewardRequestsCard: some View {
        SectionCard(
            title: totals.pendingRewardRequests > 0
                ? "Reward requests (\(totals.pendingRewardRequests))"
                : "Reward requests",
            icon: "gift.fill",
            tint: KiddoTasksDesignTokens.Colors.accent
        ) {
            let claims = appState.store.pendingClaims()
            if claims.isEmpty {
                EmptyListHint(
                    emoji: "🎁",
                    title: "No reward requests right now."
                )
            } else {
                VStack(spacing: KiddoTasksDesignTokens.Spacing.small) {
                    ForEach(claims) { claim in
                        PendingClaimRow(
                            claim: claim,
                            childName: appState.child(id: claim.childId)?.name ?? "Child",
                            rewardName: appState.reward(id: claim.rewardId)?.name ?? "Reward",
                            onApprove: { approvingClaim = claim },
                            onDecline: {
                                Task {
                                    do {
                                        try await appState.rejectRewardRequest(claim, reason: "Not now")
                                        appState.toastInfo("Reward declined")
                                    } catch {
                                        appState.toastError(error.localizedDescription)
                                    }
                                }
                            }
                        )
                    }
                }
            }
        }
    }
}

/// Weekly stars chart (Swift Charts), stacked per child with a legend.
struct WeeklyStarsCard: View {
    let series: [LocalFamilyDataStore.DailyPoints]

    private static let palette: [Color] = [
        Color(hex: "#3978A8"), Color(hex: "#6F9FBD"), Color(hex: "#3F8B70"),
        Color(hex: "#D59A3A"), Color(hex: "#8B99A8"), Color(hex: "#285B82")
    ]

    private var names: [String] {
        var seen: [String] = []
        for point in series where !seen.contains(point.childName) {
            seen.append(point.childName)
        }
        return seen
    }

    private func color(for name: String) -> Color {
        guard let index = names.firstIndex(of: name) else {
            return KiddoTasksDesignTokens.Colors.primary
        }
        return Self.palette[index % Self.palette.count]
    }

    var body: some View {
        SectionCard(title: "Stars this week", icon: "chart.bar.fill", tint: KiddoTasksDesignTokens.Colors.primary) {
            Chart(series) { point in
                BarMark(
                    x: .value("Day", point.date, unit: .day),
                    y: .value("Stars", point.stars)
                )
                .foregroundStyle(by: .value("Child", point.childName))
                .cornerRadius(3)
            }
            .chartForegroundStyleScale(domain: names, range: names.map(color(for:)))
            .chartLegend(.hidden)
            .accessibilityLabel("Stars earned per day this week")
            .accessibilityHint("Bars show points earned by each child on each day")
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated))
                }
            }
            .chartYAxis {
                AxisMarks { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .frame(height: 150)

            if names.count > 1 {
                HStack(spacing: 12) {
                    ForEach(names, id: \.self) { name in
                        HStack(spacing: 4) {
                            Circle().fill(color(for: name)).frame(width: 8, height: 8)
                            Text(name)
                                .font(KiddoTasksDesignTokens.Typography.captionSmall)
                        }
                        .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                    }
                }
            }
        }
    }
}

/// Per-child summary row: avatar, balance, today's progress bar.
struct ChildProgressRow: View {
    let child: Child
    let store: LocalFamilyDataStore

    private var missionsToday: Int { store.missionsApproved(byChild: child.id) }
    private var dueToday: Int {
        store.tasks.filter { $0.isActive && $0.isAssignedTo(child.id) && $0.isDue() }.count
    }
    private var progress: Double {
        dueToday == 0 ? 1 : Double(min(missionsToday, dueToday)) / Double(dueToday)
    }

    var body: some View {
        HStack(spacing: 12) {
            ChildAvatarView(avatar: child.avatar, size: 44, photoData: child.photoData)
            VStack(alignment: .leading, spacing: 4) {
                Text(child.name)
                    .font(KiddoTasksDesignTokens.Typography.titleSmall)
                    .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
                Text("\(child.activePoints) ⭐ balance · \(missionsToday)/\(dueToday) missions today")
                    .font(KiddoTasksDesignTokens.Typography.captionLarge)
                    .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                ProgressView(value: progress)
                    .tint(Color(hex: child.avatar.colorHex))
            }
            Spacer()
            PointsBadge(points: store.starsEarned(byChild: child.id), compact: true)
        }
        .padding(.vertical, 4)
    }
}

/// One pending mission waiting for a parent decision.
struct PendingCompletionRow: View {
    let completion: TaskCompletion
    let childName: String
    let task: KiddoTask?
    var onApprove: () -> Void
    var onDecline: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: task?.icon ?? "checkmark.circle.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(task?.category.palette.accent ?? KiddoTasksDesignTokens.Colors.primary)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text("\(childName) · \(task?.name ?? "Mission")")
                    .font(KiddoTasksDesignTokens.Typography.titleSmall)
                    .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
                Text(Self.friendlyWhen(completion.completedAt))
                    .font(KiddoTasksDesignTokens.Typography.captionSmall)
                    .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
            }
            Spacer()
            VStack(spacing: 6) {
                approveButton
                declineButton
            }
        }
        .padding(.vertical, 4)
    }

    /// "Today at 3:20 PM" / "Yesterday at 5:05 PM" / "Sep 12 at 2:10 PM".
    static func friendlyWhen(_ date: Date) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "Today at \(time)" }
        if cal.isDateInYesterday(date) { return "Yesterday at \(time)" }
        return date.formatted(date: .abbreviated, time: .omitted) + " at \(time)"
    }

    private var approveButton: some View {
        Button(action: onApprove) {
            Label("Approve", systemImage: "checkmark")
                .font(KiddoTasksDesignTokens.Typography.captionLarge.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(minWidth: 76, minHeight: 44)
                .background(Capsule().fill(KiddoTasksDesignTokens.Colors.success))
        }
        .buttonStyle(KiddoPressStyle())
    }

    private var declineButton: some View {
        Button(action: onDecline) {
            Label("Decline", systemImage: "xmark")
                .font(KiddoTasksDesignTokens.Typography.captionLarge.weight(.semibold))
                .foregroundStyle(KiddoTasksDesignTokens.Colors.error)
                .padding(.horizontal, 12)
                .frame(minWidth: 76, minHeight: 44)
                .background(
                    Capsule().fill(KiddoTasksDesignTokens.Colors.error.opacity(0.08))
                )
        }
        .buttonStyle(KiddoPressStyle())
    }
}

/// One pending reward request waiting for a parent decision.
struct PendingClaimRow: View {
    let claim: RewardClaim
    let childName: String
    let rewardName: String
    var onApprove: () -> Void
    var onDecline: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "gift.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(KiddoTasksDesignTokens.Colors.accent)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text("\(childName) wants \(rewardName)")
                    .font(KiddoTasksDesignTokens.Typography.titleSmall)
                    .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
                Text(claim.claimedAt.formatted(date: .omitted, time: .shortened))
                    .font(KiddoTasksDesignTokens.Typography.captionSmall)
                    .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
            }
            Spacer()
            VStack(spacing: 6) {
                Button(action: onApprove) {
                    Text("Approve")
                        .font(KiddoTasksDesignTokens.Typography.captionLarge)
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(KiddoTasksDesignTokens.Colors.success))
                }
                .buttonStyle(KiddoPressStyle())
                Button(action: onDecline) {
                    Text("Decline")
                        .font(KiddoTasksDesignTokens.Typography.captionLarge)
                        .fontWeight(.bold)
                        .foregroundStyle(KiddoTasksDesignTokens.Colors.error)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().strokeBorder(KiddoTasksDesignTokens.Colors.error.opacity(0.5), lineWidth: 1.5)
                        )
                }
                .buttonStyle(KiddoPressStyle())
            }
        }
        .padding(.vertical, 4)
    }
}

/// Bottom-sheet form for approve / decline decisions (missions and rewards).
struct ApprovalSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    var subtitle: String?
    let messageLabel: String
    @Binding var message: String
    let confirmTitle: String
    var confirmRole: ConfirmationRole = .default
    let onConfirm: () -> Void
    var onCancel: () -> Void = {}

    enum ConfirmationRole {
        case `default`
        case destructive
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            KiddoSheetHeader(
                title: title,
                subtitle: subtitle,
                onDismiss: {
                    onCancel()
                    dismiss()
                }
            )

            VStack(alignment: .leading, spacing: KiddoTasksDesignTokens.Spacing.medium) {
                KiddoTextField(label: messageLabel, text: $message)

                PrimaryButton(
                    title: confirmTitle,
                    color: confirmRole == .destructive
                        ? KiddoTasksDesignTokens.Colors.error
                        : KiddoTasksDesignTokens.Colors.primary
                ) {
                    onConfirm()
                    dismiss()
                }

                SecondaryButton(title: "Cancel") {
                    onCancel()
                    dismiss()
                }
            }
            .padding(.horizontal, KiddoTasksDesignTokens.Spacing.large)
            .padding(.top, KiddoTasksDesignTokens.Spacing.small)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .padding(.bottom, KiddoTasksDesignTokens.Spacing.large)
        .background(KiddoTasksDesignTokens.Colors.surface)
    }
}

#if DEBUG
extension TodayDashboardView {
    private func debugExport() {
        ExportHelper().copyToClipboard(store: appState.store)
    }
}
#endif

