import SwiftUI

struct FamilyInboxBell: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let count = appState.cloudSync.inbox.unread
        Button {
            appState.showFamilyInbox = true
        } label: {
            Image(systemName: count > 0 ? "bell.fill" : "bell")
                .font(.headline)
                .foregroundStyle(KiddoTasksDesignTokens.Colors.primary)
                .frame(width: 44, height: 44)
                .background(KiddoTasksDesignTokens.Colors.primary.opacity(0.10), in: Circle())
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text(count > 99 ? "99+" : String(count))
                            .font(.caption2.bold()).monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).frame(minHeight: 18)
                            .background(KiddoTasksDesignTokens.Colors.primaryDeep, in: Capsule())
                    }
                }
        }
        .buttonStyle(KiddoPressStyle())
        .accessibilityLabel("Family inbox")
        .accessibilityValue("\(count) unread")
    }
}

struct FamilyActivityBanner: View {
    @Environment(AppState.self) private var appState
    let message: String

    var body: some View {
        HStack(spacing: 4) {
            Button {
                appState.showFamilyInbox = true
            } label: {
                Label(message, systemImage: "bell.badge.fill")
                    .font(.subheadline.bold())
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .padding(.leading, 14)
            }
            .accessibilityHint("Opens your family inbox")
            Button {
                appState.cloudSync.inbox.dismissBanner()
            } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dismiss activity banner")
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
        .foregroundStyle(.white)
        .background(KiddoTasksDesignTokens.Colors.primaryDeep, in: RoundedRectangle(cornerRadius: 18))
        .kiddotasksShadow(.medium)
        .padding(.horizontal)
    }
}

struct FamilyInboxView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let openTab: (Int) -> Void

    var body: some View {
        let inbox = appState.cloudSync.inbox
        let pendingTasks = Set(appState.store.pendingCompletions().map(\.id))
        let pendingClaims = Set(appState.store.pendingClaims().map(\.id))
        NavigationStack {
            List {
                if appState.currentFamily?.settings.enableNotifications == false {
                    Text("Family notifications are off. Turn them on in Family to receive new activity.")
                }
                if inbox.entries.isEmpty {
                    ContentUnavailableView("No activity yet", systemImage: "bell",
                        description: Text("New family activity will appear here when this device syncs."))
                } else {
                    Section {
                        ForEach(inbox.entries) { entry in
                            let event = entry.event
                            let review = (event.kind == .taskSubmitted && pendingTasks.contains(event.recordID ?? ""))
                                || (event.kind == .rewardClaimed && pendingClaims.contains(event.recordID ?? ""))
                            Button {
                                inbox.markRead(entry.id)
                                dismiss()
                                openTab(review ? 0 : 4)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: entry.read ? "envelope.open" : "envelope.fill")
                                        .foregroundStyle(KiddoTasksDesignTokens.Colors.primary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(event.childName + " · " + event.title)
                                            .font(.subheadline.weight(entry.read ? .regular : .bold))
                                        Text(event.kind == .taskSubmitted ? event.detail : event.body).font(.body)
                                        if review {
                                            Label("Review on Today", systemImage: "arrow.right.circle")
                                                .font(.caption.bold())
                                        }
                                        if let date = event.occurredAt {
                                            Text(date.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                }
                                .frame(minHeight: 48)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(entry.read ? "Read" : "Unread")
                            .accessibilityHint(review ? "Opens Today" : "Opens History")
                            .swipeActions {
                                if !entry.read {
                                    Button("Mark read") { inbox.markRead(entry.id) }
                                        .tint(KiddoTasksDesignTokens.Colors.primary)
                                }
                            }
                        }
                    } header: {
                        Text("\(inbox.unread) unread")
                    } footer: {
                        Text("Up to 200 recent updates on this device. Pull down to sync.")
                    }
                }
            }
            .refreshable { await appState.refreshFamilyFromCloud(showStatus: true) }
            .navigationTitle("Family inbox")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Mark all read") { inbox.markRead() }.disabled(inbox.unread == 0)
                }
            }
        }
        .onAppear { inbox.dismissBanner() }
        .onDisappear { inbox.dismissBanner() }
    }
}
