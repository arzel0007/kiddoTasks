import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Device-only activity history, partitioned by family and signed-in parent.
/// Never written to a FamilySnapshot or included in the points ledger.
@MainActor @Observable
final class FamilyInbox {
    struct Entry: Identifiable, Codable {
        let event: FamilyChangeEvent
        var read = false
        var id: String { event.key }
    }

    private struct Archive: Codable {
        var entries: [Entry] = []
        var checkedAt: Date?
    }

    private var archive = Archive()
    private var storageKey: String?
    private var batch: [FamilyChangeEvent] = []
    private var flushTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var bannerEvents: [FamilyChangeEvent] = []
    private var writes = Set<UUID>()
    private var suppressed: [String: Date] = [:]
    private var waitingForWrites: [FamilyChangeEvent] = []
    private var isBackground: Bool {
        #if canImport(UIKit)
        UIApplication.shared.applicationState == .background
        #else
        false
        #endif
    }
    private(set) var banner: String?
    var entries: [Entry] { archive.entries }
    var unread: Int { entries.filter { !$0.read }.count }

    func activate(familyID: String, parentID: String) {
        let key = "familyInbox.v1.\(familyID).\(parentID)"
        guard key != storageKey else { return }
        reset()
        guard parentID != "kids-session" else { return }
        storageKey = key
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode(Archive.self, from: data) {
            archive = saved
        }
    }

    func reset() {
        flushTask?.cancel()
        flushTask = nil
        dismissBanner()
        batch = []
        waitingForWrites = []
        writes.removeAll()
        suppressed.removeAll()
        archive = Archive()
        storageKey = nil
    }

    private func save() {
        guard let storageKey, let data = try? JSONEncoder().encode(archive) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    // A listener can return our own write before the callable returns its ID.
    // Hold the batch until outstanding writes can identify their exact events.
    func beginWrite() -> UUID {
        let id = UUID()
        writes.insert(id)
        return id
    }

    func finishWrite(_ id: UUID, ignoring keys: [String]) {
        guard writes.remove(id) != nil else { return }
        guard storageKey != nil else { return }
        for key in keys { suppressed[key] = Date() }
        if writes.isEmpty {
            let deferred = waitingForWrites
            waitingForWrites = []
            record(deferred)
            if !deferred.isEmpty { save() }
        }
    }

    var lastCheck: Date? { archive.checkedAt }

    func receive(_ events: [FamilyChangeEvent], enabled: Bool, initial: Bool) {
        guard storageKey != nil else { return }
        archive.checkedAt = Date()
        if !enabled {
            batch = []
            waitingForWrites = []
            dismissBanner()
            save()
            return
        }
        let known = Set(entries.map(\.id) + waitingForWrites.map(\.key))
        let fresh = events.filter { !known.contains($0.key) }
        if initial {
            // Seed only outstanding requests, without replaying historical alerts.
            append(fresh.filter { $0.kind == .taskSubmitted || $0.kind == .rewardClaimed })
        } else if writes.isEmpty {
            record(fresh)
        } else {
            waitingForWrites.append(contentsOf: fresh)
        }
        save()
    }

    private func record(_ events: [FamilyChangeEvent]) {
        // Most local submissions are already in the store before the cloud
        // echoes them. Expire unused suppression keys rather than retaining them.
        suppressed = suppressed.filter { Date().timeIntervalSince($0.value) < 3600 }
        let fresh = events.filter { suppressed.removeValue(forKey: $0.key) == nil }
        guard !fresh.isEmpty else { return }
        // Save before waiting to group alerts, even if iOS suspends us immediately.
        append(fresh)
        batch.append(contentsOf: fresh)
        if isBackground { flush() } else { schedule() }
    }

    private func append(_ events: [FamilyChangeEvent]) {
        guard !events.isEmpty else { return }
        let sorted = events.sorted { ($0.occurredAt ?? .distantPast) > ($1.occurredAt ?? .distantPast) }
        archive.entries = Array((sorted.map { Entry(event: $0) } + entries).prefix(200))
    }

    private func schedule() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            self.flush()
        }
    }

    func flush() {
        guard !batch.isEmpty else { return }
        let fresh = batch
        batch = []
        if isBackground {
            LocalFamilyNotifier.notify(fresh, enabled: true, grouped: true)
            return
        }
        bannerEvents.append(contentsOf: fresh)
        banner = Self.summary(bannerEvents)
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.dismissBanner() }
        }
    }

    nonisolated static func summary(_ events: [FamilyChangeEvent]) -> String {
        if events.count == 1, let event = events.first { return event.body }
        let counts = Dictionary(grouping: events, by: \.childName)
        let names = counts.keys.sorted().map { "\($0) (\(counts[$0]?.count ?? 0))" }
        return "\(events.count) new activities · " + names.joined(separator: ", ")
    }

    func dismissBanner() {
        hideTask?.cancel()
        bannerEvents = []
        banner = nil
    }

    func markRead(_ id: String? = nil) {
        batch.removeAll { id == nil || $0.key == id }
        for index in archive.entries.indices where id == nil || archive.entries[index].id == id {
            archive.entries[index].read = true
        }
        dismissBanner()
        save()
    }
}
