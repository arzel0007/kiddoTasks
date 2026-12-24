
import SwiftUI

struct ChildSelectionView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Soft-previewed child (press/focus) — drives the page wash before enter.
    @State private var previewChild: Child?
    @State private var showArzIntro = false
    @State private var arzPhrase = ArzPhrases.all[0]
    @State private var showParentGate = false

    private var pageTheme: ChildPlayerTheme {
        ChildPlayerTheme.theme(for: previewChild, colorScheme: colorScheme)
    }

    var body: some View {
        ZStack {
            // Flat base + accent wash (two solids, no gradient).
            KiddoTasksDesignTokens.PageBackgrounds.kidsPlayground
            if let previewChild {
                Color(hex: previewChild.avatar.colorHex)
                    .opacity(colorScheme == .dark ? 0.22 : 0.18)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }

            VStack(spacing: 16) {
                header

                if appState.familyChildren.isEmpty {
                    emptyState
                } else {
                    playerGrid
                }

                Spacer(minLength: 8)

                if appState.currentFamily?.settings.enableMiniGames ?? true {
                    SecondaryButton(title: "Play games together") {
                        appState.openGamesHub()
                    }
                    .padding(.horizontal, 8)
                }
            }
            .padding(.top, 12)
            .padding(.horizontal, KiddoTasksDesignTokens.Spacing.medium)
        }
        // Bubble lives on the page ZStack so later children (player grid)
        // never paint over it.
        .overlay(alignment: .topTrailing) {
            if showArzIntro {
                ArzPhraseBubble(phrase: arzPhrase) {
                    withAnimation { showArzIntro = false }
                }
                .frame(maxWidth: 280, alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
                // Under the top-trailing Arz head (page pad 12 + avatar + gap).
                .padding(.top, 12 + ArzAvatarMetrics.displaySize + 8)
                .padding(.trailing, KiddoTasksDesignTokens.Spacing.medium)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                .zIndex(20)
            }
        }
        .animation(
            reduceMotion ? .easeInOut(duration: 0.15) : KiddoTasksDesignTokens.Animation.standard,
            value: previewChild?.id
        )
        .sheet(isPresented: $showParentGate) {
            ParentGatePINView()
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            HStack {
                Button {
                    appState.clearChildProfile()
                    if appState.requestParentAccess() {
                        // Real parent session — Parent Center already shown.
                    } else {
                        showParentGate = true
                    }
                } label: {
                    Text("Parent")
                        .font(KiddoTasksDesignTokens.Typography.captionLarge)
                        .fontWeight(.semibold)
                        .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            Capsule().fill(KiddoTasksDesignTokens.Colors.surfaceCard.opacity(0.85))
                        )
                }
                .buttonStyle(KiddoPressStyle())
                .accessibilityLabel("Back to Parent Center")

                Spacer()

                ArzHeadView(
                    size: ArzAvatarMetrics.displaySize,
                    interactive: false,
                    onTapped: {
                        arzPhrase = ArzPhrases.kidHello(
                            name: previewChild?.name
                                ?? appState.familyChildren.first?.name
                                ?? "friend"
                        )
                        withAnimation { showArzIntro = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                            withAnimation { showArzIntro = false }
                        }
                    }
                )
            }

            Text("Who's playing?")
                .font(KiddoTasksDesignTokens.Typography.displaySmall)
                .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
                .frame(maxWidth: .infinity)

            Text(previewSubtitle)
                .font(KiddoTasksDesignTokens.Typography.captionLarge)
                .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                .opacity(previewChild == nil ? 0.7 : 1)
                .frame(maxWidth: .infinity)
        }
    }

    private var previewSubtitle: String {
        if let previewChild {
            return "Tap to start as \(previewChild.name)"
        }
        return "Pick your face to start"
    }

    private var emptyState: some View {
        EmptyStateView(
            emoji: "🧒",
            title: "No kids yet",
            message: "Ask a parent to add a child in the Parent Center."
        )
        .frame(maxWidth: .infinity)
    }

    private var playerGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
            ForEach(Array(appState.familyChildren.enumerated()), id: \.element.id) { index, child in
                PlayerCard(
                    child: child,
                    isPreviewed: previewChild?.id == child.id,
                    colorScheme: colorScheme
                ) {
                    // Brief wash, then enter — feels like stepping into their space.
                    previewChild = child
                    Haptic.medium()
                    let delay: UInt64 = reduceMotion ? 0 : 220_000_000
                    Task { @MainActor in
                        if delay > 0 {
                            try? await Task.sleep(nanoseconds: delay)
                        }
                        appState.selectChildProfile(child)
                    }
                }
                .buttonStyle(ExtraBouncyPressStyle())
                .popIn(delay: reduceMotion ? 0 : Double(index) * 0.06)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            if previewChild?.id != child.id {
                                withAnimation {
                                    previewChild = child
                                }
                            }
                        }
                )
            }
        }
    }
}

/// Large kid-facing player tile with accent wash + strong identity.
private struct PlayerCard: View {
    let child: Child
    let isPreviewed: Bool
    let colorScheme: ColorScheme
    let action: () -> Void

    private var accent: Color { Color(hex: child.avatar.colorHex) }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 12) {
                ChildAvatarView(avatar: child.avatar, size: 84, photoData: child.photoData, photoURL: child.photoURL)
                    .scaleEffect(isPreviewed ? 1.05 : 1)

                Text(child.name)
                    .font(KiddoTasksDesignTokens.Typography.titleMedium)
                    .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                PointsBadge(points: child.activePoints, compact: true)
            }
            .padding(.vertical, 22)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(isPreviewed ? accent.opacity(colorScheme == .dark ? 0.28 : 0.20) : KiddoTasksDesignTokens.Colors.surfaceCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(
                        isPreviewed ? accent.opacity(0.65) : accent.opacity(0.28),
                        lineWidth: isPreviewed ? 3 : 2
                    )
            )
            .kiddotasksShadow(isPreviewed ? .large : .medium)
            .scaleEffect(isPreviewed ? 1.02 : 1)
            .animation(
                .spring(response: 0.32, dampingFraction: 0.72),
                value: isPreviewed
            )
        }
        .accessibilityLabel("\(child.name), \(child.activePoints) stars")
        .accessibilityHint("Starts Kids Station for \(child.name)")
    }
}

struct KidsStationView: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeStore.self) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab: Int
    @State private var tabContentID = 0

    init() {
        // Default to chores/missions — games are optional entertainment.
        _selectedTab = State(initialValue: 0)
    }

    private var child: Child? {
        guard let selected = appState.currentChildProfile else { return nil }
        return appState.child(id: selected.id)
    }

    private var miniGamesEnabled: Bool {
        appState.currentFamily?.settings.enableMiniGames ?? true
    }

    /// Visible tabs in floating-bar order (matches content switch below).
    private var tabItems: [KiddoTabItem] {
        var items: [KiddoTabItem] = []
        if child != nil {
            items.append(KiddoTabItem("Missions", systemImage: "star.fill"))
            items.append(KiddoTabItem("Shop", systemImage: "gift.fill"))
            items.append(KiddoTabItem("Wishes", systemImage: "heart.text.square"))
            items.append(KiddoTabItem("Badges", systemImage: "medal.fill"))
        }
        if miniGamesEnabled {
            items.append(KiddoTabItem("Games", systemImage: "gamecontroller.fill"))
        }
        return items
    }

    private var gamesTabIndex: Int {
        child != nil ? 4 : 0
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if child == nil {
                    GamesHubView()
                } else {
                    switch selectedTab {
                    case 0:
                        MissionsView()
                    case 1:
                        RewardShopView()
                    case 2:
                        KidsWishlistView()
                    case 3:
                        AchievementsView()
                    default:
                        if miniGamesEnabled {
                            GamesHubView()
                        } else {
                            AchievementsView()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !tabItems.isEmpty {
                KiddoFloatingTabBar(
                    selection: $selectedTab,
                    items: tabItems,
                    tint: child?.playerAccentColor ?? KiddoTasksDesignTokens.Colors.primary,
                    labelStyle: theme.tabBarStyle
                )
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            }

            CloudSyncStatusBanner(status: appState.cloudSyncStatus) {
                Task { await appState.retryCloudSync() }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .tint(child?.playerAccentColor ?? KiddoTasksDesignTokens.Colors.primary)
        .onAppear {
            // Chores first. Games only when explicitly requested or no child profile.
            if child == nil {
                selectedTab = gamesTabIndex
            } else if appState.gamesTabRequested {
                selectedTab = gamesTabIndex
            } else {
                selectedTab = 0
            }
            // One-shot only — do NOT clear gamesModeActive here or RootView
            // bounces back to the kid picker on the same frame.
            appState.gamesTabRequested = false
        }
        .onChange(of: child?.id) { _, _ in
            if child != nil && selectedTab >= 3 {
                selectedTab = 0
            }
        }
        .onChange(of: selectedTab) { _, _ in
            if !reduceMotion { Haptic.light() }
            tabContentID += 1
        }
    }
}

struct MissionsView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedTask: KiddoTask?
    @State private var celebration: KiddoTask?
    @State private var showWeekBonus = false

    var child: Child? {
        guard let selected = appState.currentChildProfile else { return nil }
        return appState.child(id: selected.id)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let child {
                    let missions = appState.store.tasksForChild(child.id)
                    ScrollViewReader { proxy in
                        List {
                            AdventureTrail(child: child)
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                            if missions.isEmpty {
                                EmptyStateView(emoji: "🎯", title: "All clear", message: "No missions for today. Great job!")
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                            let choices = missions.filter {
                                appState.store.blockingCompletion(taskId: $0.id, childId: child.id) == nil
                            }
                            if !choices.isEmpty {
                                MissionDraw(choices: choices) { proxy.scrollTo($0, anchor: .center) }
                                    .id(child.id)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                            ForEach(Array(missions.enumerated()), id: \.element.id) { index, task in
                                // Status for THIS occurrence only — never history — plus
                                // the server's verdict on whether a new submit is allowed.
                                let completion = appState.store.latestOccurrenceCompletion(taskId: task.id, childId: child.id)
                                let blocked = appState.store.blockingCompletion(taskId: task.id, childId: child.id)
                                let approvedCount = appState.store.occurrenceCompletionHistory(taskId: task.id, childId: child.id).filter { $0.status == .approved }.count
                                Button {
                                    selectedTask = task
                                } label: {
                                    MissionCard(task: task, completion: completion, approvedCount: approvedCount, isAvailableAgain: approvedCount > 0 && blocked == nil)
                                        .padding(.vertical, 1)
                                }
                                .buttonStyle(CardPressStyle())
                                .id(task.id)
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    if blocked == nil {
                                        Button {
                                            quickSubmit(task: task, child: child)
                                        } label: {
                                            Label("Done", systemImage: "checkmark.circle.fill")
                                        }
                                        .tint(KiddoTasksDesignTokens.Colors.success)
                                    }
                                }
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .refreshable { await appState.refreshFamilyFromCloud(showStatus: true) }
                    }
                }
            }
            .kiddoChildPageBackground(child, base: KiddoTasksDesignTokens.PageBackgrounds.kidsMissionSky)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    ArzPageHeader(
                        title: child.map { "Hi, \($0.name)!" } ?? "Missions",
                        greeting: {
                            ArzPhrases.kidHello(name: child?.name ?? "friend")
                        }
                    ) {
                        HStack(spacing: 10) {
                            Button("Switch") {
                                if appState.currentParent?.id == "kids-session" {
                                    appState.lockKidsSession()
                                } else {
                                    appState.clearChildProfile()
                                }
                            }
                            .font(KiddoTasksDesignTokens.Typography.captionLarge)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.primary)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 48)
                            .background(Capsule().fill(KiddoTasksDesignTokens.Colors.surfaceCard.opacity(0.85)))
                            .buttonStyle(KiddoPressStyle())


                        }
                    }
                    if let child, BirthdayReminder.upcomingBirthdays(children: [child]).first?.isToday == true {
                        Text("🎂 Happy birthday, \(child.name)!")
                            .font(KiddoTasksDesignTokens.Typography.titleSmall)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(KiddoTasksDesignTokens.Colors.rewardLight)
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $selectedTask) { task in
                if let child {
                    TaskDetailView(task: task, child: child) { completed in
                        selectedTask = nil
                        if completed { celebration = task }
                    }
                    // Fit the sheet to content — not a full-page takeover.
                    .presentationDetents([.height(520), .medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground {
                        KiddoTasksDesignTokens.Colors.surface.ignoresSafeArea()
                    }
                }
            }
            .fullScreenCover(item: $celebration) { task in
                CelebrationView(task: task) { celebration = nil }
            }
            .sheet(isPresented: $showWeekBonus) {
                WeekBonusCelebrationView(
                    childName: child?.name ?? "You",
                    title: appState.currentFamily?.settings.weekBonusTitle ?? "Full week!"
                ) {
                    showWeekBonus = false
                }
                .kiddoBottomSheetForm()
            }
            .onAppear {
                Arz.handle(.kidsStationOpened)
                guard let child else { return }
                let status = WeekBonus.status(
                    child: child,
                    completions: appState.store.completions,
                    tasks: appState.store.tasks,
                    settings: appState.currentFamily?.settings ?? .default
                )
                if WeekBonus.shouldCelebrate(status: status, alreadyCelebratedThisWeek: false) {
                    showWeekBonus = true
                }
            }
        }
    }

    private func quickSubmit(task: KiddoTask, child: Child) {
        Task { @MainActor in
            do {
                try await appState.submitMission(taskId: task.id, childId: child.id)
                let startOfDay = Calendar.current.startOfDay(for: Date())
                let todays = appState.store.completions.filter {
                    $0.childId == child.id && $0.completedAt >= startOfDay
                }.count
                Arz.handle(todays >= 3 ? .multipleTasksCompleted : .taskCompleted)
                let needsApproval = task.requiresParentApproval(using: appState.currentFamily?.settings ?? .default)
                if needsApproval {
                    appState.toastSuccess("Sent to a parent — \(task.name)")
                } else {
                    appState.toastSuccess("+\(task.pointValue) ★ \(task.name)!")
                }
            } catch {
                Arz.handle(.error)
                appState.toastError(error.localizedDescription)
            }
        }
    }
}

/// When the child says they finished the chore.
enum MissionWhen: String, CaseIterable, Identifiable {
    case today
    case yesterday
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .other: return "Another day"
        }
    }

    func date(other: Date) -> Date {
        let cal = Calendar.current
        switch self {
        case .today: return Date()
        case .yesterday: return cal.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        case .other: return cal.startOfDay(for: other)
        }
    }
}

struct TaskDetailView: View {
    @Environment(AppState.self) private var appState
    let task: KiddoTask
    let child: Child
    let onFinish: (Bool) -> Void

    @State private var when: MissionWhen = .today
    @State private var otherDate = Calendar.current.date(byAdding: .day, value: -2, to: Date()) ?? Date()
    @State private var isSubmitting = false

    /// Status for the current occurrence (a rejection is included so the kid
    /// still sees why the mission is open again).
    var existing: TaskCompletion? {
        appState.store.latestOccurrenceCompletion(taskId: task.id, childId: child.id)
    }

    /// The server's verdict — `nil` means a new submission is allowed.
    var blocker: TaskCompletion? {
        appState.store.blockingCompletion(taskId: task.id, childId: child.id)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        Image(systemName: task.icon)
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 64, height: 64)
                            .background {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(task.category.palette.accent)
                            }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.name)
                                .font(KiddoTasksDesignTokens.Typography.headingSmall)
                            Text("Earn \(task.pointValue) ⭐")
                                .font(KiddoTasksDesignTokens.Typography.captionLarge)
                                .foregroundStyle(Color(hex: "#365F8C"))
                        }
                        Spacer(minLength: 0)
                    }

                    if !task.description.isEmpty {
                        Text(task.description)
                            .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                    }

                    if let existing {
                        Text(latestStatus(for: existing))
                            .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                        if let message = existing.notes, !message.isEmpty {
                            Text("Parent said: \(message)")
                                .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                                .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(KiddoTasksDesignTokens.Colors.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }

                    let submissions = appState.store.occurrenceCompletionHistory(taskId: task.id, childId: child.id).sorted { $0.completedAt > $1.completedAt }
                    if !submissions.isEmpty {
                        DisclosureGroup("This repeat · \(submissions.count) submission\(submissions.count == 1 ? "" : "s")") {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(submissions) { submission in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(submission.completedAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(KiddoTasksDesignTokens.Typography.captionLarge)
                                        Text(submission.status == .awaitingApproval || submission.status == .completed ? "Waiting for a parent" : submission.status == .approved ? "Approved" : "Try again" )
                                            .font(KiddoTasksDesignTokens.Typography.captionSmall)
                                            .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                                        if let note = submission.notes, !note.isEmpty { Text("Parent said: \(note)").font(KiddoTasksDesignTokens.Typography.captionSmall) }
                                    }
                                }
                            }.padding(.top, 8)
                        }
                        .font(KiddoTasksDesignTokens.Typography.captionLarge)
                    }

                    if let blocker {
                        Text(blockerMessage(for: blocker))
                            .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(KiddoTasksDesignTokens.Colors.successLight)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    // When did you do it? — only when the server would accept it.
                    if blocker == nil {
                        Text("When did you do it?")
                            .font(KiddoTasksDesignTokens.Typography.titleSmall)
                        HStack(spacing: 8) {
                            ForEach(MissionWhen.allCases) { option in
                                Button {
                                    when = option
                                } label: {
                                    Text(option.label)
                                        .font(KiddoTasksDesignTokens.Typography.captionLarge)
                                        .fontWeight(.semibold)
                                        .foregroundStyle(
                                            when == option ? .white : KiddoTasksDesignTokens.Colors.text
                                        )
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 10)
                                        .frame(minHeight: 48)
                                        .background(
                                            Capsule().fill(
                                                when == option
                                                    ? KiddoTasksDesignTokens.Colors.primary
                                                    : KiddoTasksDesignTokens.Colors.surface
                                            )
                                        )
                                }
                                .buttonStyle(KiddoPressStyle())
                                .accessibilityValue(when == option ? "Selected" : "")
                            }
                        }

                        if when == .other {
                            DatePicker(
                                "Day",
                                selection: $otherDate,
                                in: ...Date(),
                                displayedComponents: .date
                            )
                            .datePickerStyle(.compact)
                            .labelsHidden()
                        }

                        PrimaryButton(
                            title: submitButtonTitle,
                            color: KiddoTasksDesignTokens.Colors.primaryDeep,
                            systemImage: isSubmitting ? "hourglass" : "checkmark.circle.fill"
                        ) {
                            submitCompletion()
                        }
                        .buttonStyle(ExtraBouncyPressStyle())
                        .disabled(isSubmitting)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .kiddoChildPageBackground(child, base: KiddoTasksDesignTokens.PageBackgrounds.kidsMissionSky)
            .navigationTitle("Mission")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { onFinish(false) }
                }
            }
        }
    }

    private func submitCompletion() {
        guard !isSubmitting else { return }
        isSubmitting = true
        let completedAt = when.date(other: otherDate)
        Task { @MainActor in
            do {
                try await appState.submitMission(
                    taskId: task.id,
                    childId: child.id,
                    completedAt: completedAt
                )
                let startOfDay = Calendar.current.startOfDay(for: Date())
                let todays = appState.store.completions.filter {
                    $0.childId == child.id && $0.completedAt >= startOfDay
                }.count
                Arz.handle(todays >= 3 ? .multipleTasksCompleted : .taskCompleted)
                onFinish(true)
            } catch {
                isSubmitting = false
                Arz.handle(.error)
                appState.toastError(error.localizedDescription)
            }
        }
    }

    private func latestStatus(for completion: TaskCompletion) -> String {
        switch completion.status {
        case .awaitingApproval:
            return "Waiting for a parent to review"
        case .rejected:
            return "Your parent asked you to try again"
        case .approved where blocker == nil:
            return "Parent approved · ready to do again"
        case .approved, .completed:
            return "Complete for this mission"
        }
    }

    private var submitButtonTitle: String {
        if isSubmitting { return "Sending…" }
        return existing?.status == .rejected ? "Try again" : "I did it! 🎉"
    }

    private func blockerMessage(for completion: TaskCompletion) -> String {
        if completion.status == .awaitingApproval {
            return task.recurrence.type == .oneTime
                ? "A parent will review this mission."
                : "Sent to a parent. You can do this repeat mission again after they decide."
        }
        return task.recurrence.type == .oneTime
            ? "Mission complete. Nice work!"
            : "Mission complete for this repeat. Nice work!"
    }
}

struct CelebrationView: View {
    let task: KiddoTask
    let onDone: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    @Environment(AppState.self) private var appState
    private var needsApproval: Bool {
        task.requiresParentApproval(using: appState.currentFamily?.settings ?? .default)
    }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            ZStack {
                if !reduceMotion {
                    ForEach(0..<8, id: \.self) { index in
                        Text(["🎉", "⭐", "✨", "🎊"][index % 4])
                            .font(.system(size: 22))
                            .offset(
                                x: cos(Double(index) / 8 * .pi * 2) * 112,
                                y: sin(Double(index) / 8 * .pi * 2) * 112
                            )
                            .opacity(0.9)
                    }
                }
                Text("🎉")
                    .font(.system(size: 104))
                    .scaleEffect(appeared ? 1 : (reduceMotion ? 1 : 0.7))
                    .animation(
                        reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.45, dampingFraction: 0.55),
                        value: appeared
                    )
            }
            Text("Awesome!")
                .font(KiddoTasksDesignTokens.Typography.displayLarge)
            Text("You finished \(task.name)")
                .font(KiddoTasksDesignTokens.Typography.headingSmall)
                .multilineTextAlignment(.center)
            Text(needsApproval ? "Waiting for a parent" : "+\(task.pointValue) ⭐")
                .font(needsApproval ? .headline : KiddoTasksDesignTokens.Typography.pointsDisplay)
                .foregroundStyle(Color(hex: "#365F8C"))
            Spacer()
            PrimaryButton(title: "Next mission", color: KiddoTasksDesignTokens.Colors.success) { onDone() }
        }
        .padding(24)
        .kiddoPageBackground(KiddoTasksDesignTokens.PageBackgrounds.kidsRewardPop)
        .onAppear {
            appeared = true
            Arz.handle(.multipleTasksCompleted)
        }
    }
}

struct RewardShopView: View {
    @Environment(AppState.self) private var appState
    @State private var message: String?
    @State private var wiggleTrigger = false

    var child: Child? {
        guard let selected = appState.currentChildProfile else { return nil }
        return appState.child(id: selected.id)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let child {
                    let shop = appState.store.rewards.filter { $0.isActive && $0.isEligibleFor(child.id) }
                    if shop.isEmpty {
                        ScrollView {
                            EmptyStateView(
                                emoji: "🎁",
                                title: "Shop is empty",
                                message: "Parents can add rewards in the Parent Center."
                            )
                            .frame(maxWidth: .infinity, minHeight: 360)
                        }
                        .refreshable { await appState.refreshFamilyFromCloud(showStatus: true) }
                    } else {
                        ScrollView {
                            StarGoalCard(child: child, shop: shop)
                                .id(child.id)
                                .padding([.horizontal, .top])
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                                ForEach(Array(shop.enumerated()), id: \.element.id) { index, reward in
                                    VStack(spacing: 6) {
                                        Button {
                                            claim(reward, child: child)
                                        } label: {
                                            ZStack {
                                                RewardShopCard(reward: reward, points: child.activePoints)
                                                if reward.canAfford(with: child.activePoints) {
                                                    SparkleOverlay(color: KiddoTasksDesignTokens.KidsColors.sunshine)
                                                }
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(!reward.canAfford(with: child.activePoints))
                                        .wiggle(trigger: wiggleTrigger && reward.canAfford(with: child.activePoints))
                                        .popIn(delay: Double(index) * 0.06)
                                        .onAppear {
                                            if reward.canAfford(with: child.activePoints) {
                                                wiggleTrigger = true
                                            }
                                        }
                                        GoalButton(child: child, reward: reward)
                                    }
                                }
                            }
                            .padding()
                        }
                        .refreshable { await appState.refreshFamilyFromCloud(showStatus: true) }
                    }
                }
            }
            .kiddoChildPageBackground(child, base: KiddoTasksDesignTokens.PageBackgrounds.kidsRewardPop)
            .safeAreaInset(edge: .top, spacing: 0) {
                ArzPageHeader(title: "Reward shop")
            }
            .toolbar(.hidden, for: .navigationBar)
            .alert("Shop", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("OK", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
        }
    }

    private func claim(_ reward: Reward, child: Child) {
        Task { @MainActor in
            do {
                let claim = try await appState.requestReward(rewardId: reward.id, childId: child.id)
                if claim.status == .approved {
                    appState.toastSuccess("You got \(reward.name)!")
                } else {
                    appState.toastSuccess("Asked a parent for \(reward.name)")
                }
            } catch {
                appState.toastError(error.localizedDescription)
            }
        }
    }
}

struct AchievementsView: View {
    @Environment(AppState.self) private var appState

    private var child: Child? {
        guard let selected = appState.currentChildProfile else { return nil }
        return appState.child(id: selected.id)
    }

    var body: some View {
        NavigationStack {
            let earned = appState.store.achievements.filter { $0.childId == appState.currentChildProfile?.id }
            Group {
                if earned.isEmpty {
                    ScrollView {
                        if let child { AdventureTrail(child: child, albumMode: true).padding() }
                        EmptyStateView(
                            emoji: "🏅",
                            title: "No mission badges yet",
                            message: "Finish missions to earn badges."
                        )
                        .frame(maxWidth: .infinity, minHeight: 360)
                    }
                    .refreshable { await appState.refreshFamilyFromCloud(showStatus: true) }
                } else {
                    ScrollView {
                        if let child { AdventureTrail(child: child, albumMode: true).padding() }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                            ForEach(Array(earned.enumerated()), id: \.element.id) { index, achievement in
                                VStack(spacing: 10) {
                                    Text(achievement.type.emoji)
                                        .font(.system(size: 44))
                                        .frame(width: 76, height: 76)
                                        .background(Circle().fill(KiddoTasksDesignTokens.KidsColors.sunshine))
                                    Text(achievement.type.displayName)
                                        .font(KiddoTasksDesignTokens.Typography.titleSmall)
                                        .multilineTextAlignment(.center)
                                        .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
                                    Text(achievement.type.description)
                                        .font(KiddoTasksDesignTokens.Typography.captionSmall)
                                        .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                                        .multilineTextAlignment(.center)
                                }
                                .padding(16)
                                .frame(maxWidth: .infinity)
                                .background(KiddoTasksDesignTokens.Colors.surfaceCard)
                                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                                .kiddotasksShadow(.medium)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                                        .strokeBorder(
                                            (child?.playerAccentColor ?? KiddoTasksDesignTokens.KidsColors.sunshine)
                                                .opacity(0.20),
                                            lineWidth: 1.5
                                        )
                                }
                                .popIn(delay: Double(index) * 0.08)
                            }
                        }
                        .refreshable { await appState.refreshFamilyFromCloud(showStatus: true) }
                        .padding()
                    }
                }
            }
            .kiddoChildPageBackground(child, base: KiddoTasksDesignTokens.PageBackgrounds.kidsPlayground)
            .safeAreaInset(edge: .top, spacing: 0) {
                ArzPageHeader(title: "Badges")
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}


private struct MissionDraw: View {
    let choices: [KiddoTask]
    let show: (String) -> Void
    @State private var pick: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = 0

    var body: some View {
        let task = choices.first { $0.id == pick }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "die.face.5.fill")
                    .rotationEffect(.degrees(Double(spin) * 360))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.45), value: spin)
                    .font(.largeTitle)
                    .foregroundStyle(KiddoTasksDesignTokens.Colors.primaryDeep)
                    .accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(task.map { "Arz picked · ★ \($0.pointValue)" } ?? "Mission mix")
                        .font(.subheadline.bold())
                    Text(task?.name ?? "What should I do first?")
                        .font(.title3.bold())
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.updatesFrequently)
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions(task) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading) { actions(task) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
        .background(KiddoTasksDesignTokens.Colors.rewardLight, in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder
    private func actions(_ task: KiddoTask?) -> some View {
        if let task {
            Button { show(task.id) } label: {
                Text("Let’s go!").font(.headline).padding(.horizontal, 12).frame(minHeight: 48)
                    .background(KiddoTasksDesignTokens.Colors.surface, in: Capsule())
            }
            .buttonStyle(CardPressStyle())
        }
        if task == nil || choices.count > 1 {
            Button {
                spin += 1
                Arz.play(.surprised)
                pick = choices.filter { $0.id != pick }.randomElement()?.id
                Haptic.light()
            } label: {
                Text(task == nil ? "Pick for me" : "Pick another")
                    .font(.headline).padding(.horizontal, 12).frame(minHeight: 48)
                    .foregroundStyle(.white)
                    .background(KiddoTasksDesignTokens.Colors.primaryDeep, in: Capsule())
            }
            .buttonStyle(CardPressStyle())
        }
    }
}

struct StarGoalCard: View {
    let compact: Bool
    let child: Child
    let shop: [Reward]
    @AppStorage private var choice: String

    init(child: Child, shop: [Reward], compact: Bool = false) {
        self.compact = compact
        self.child = child
        self.shop = shop
        _choice = AppStorage(wrappedValue: "", "kiddo.starGoal.\(child.familyId).\(child.id)")
    }

    var body: some View {
        let chosen = shop.first { $0.id == choice }
        let goal = chosen ?? shop.filter { $0.pointCost > child.activePoints }.min { $0.pointCost < $1.pointCost }
        VStack(alignment: .leading, spacing: KiddoTasksDesignTokens.Spacing.small) {
            if !compact {
                Label("\(child.activePoints) stars", systemImage: "star.fill").font(.title2.bold())
                Text("Tap Set goal to choose a reward.").font(.subheadline)
            }
            if let goal {
                let left = goal.pointCost - child.activePoints
                ProgressView(value: left <= 0 ? 1.0 : Double(max(0, child.activePoints)) / Double(max(1, goal.pointCost)))
                    .tint(KiddoTasksDesignTokens.Colors.primary)
                    .accessibilityLabel("Stars toward \(goal.name)")
                Text(left <= 0 ? "Goal reached! You can ask for \(goal.name)." :
                    "\(left) more \(left == 1 ? "star" : "stars") for \(goal.name)")
                    .font(.headline)
            } else {
                Text("You have enough stars for any one reward!")
            }
        }
        .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KiddoTasksDesignTokens.Colors.rewardLight, in: RoundedRectangle(cornerRadius: 18))
        .onChange(of: child.activePoints) { previous, current in
            if let chosen, previous < chosen.pointCost && current >= chosen.pointCost {
                Arz.play(.excited)
                Haptic.light()
            }
        }
    }
}
