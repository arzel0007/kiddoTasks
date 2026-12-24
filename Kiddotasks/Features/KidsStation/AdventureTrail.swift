import SwiftUI

private typealias TrailColors = KiddoTasksDesignTokens.Colors

// Per-device cosmetics. Only the existing completion records count toward progress.
struct AdventureTrail: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let child: Child
    let albumMode: Bool
    @AppStorage private var album: String
    @AppStorage private var theme: String
    @State private var editing = false
    @State private var showAlbum = false
    @State private var reveal = false
    private let stickers = ["Sun", "Leaf", "Summit", "Moon", "Kite", "Boat"]
    private let symbols = ["sun.max.fill", "leaf.fill", "mountain.2.fill", "moon.stars.fill", "diamond.fill", "sailboat.fill"]

    init(child: Child, albumMode: Bool = false) {
        self.child = child
        self.albumMode = albumMode
        let key = "kiddo.adventure.\(child.familyId).\(child.id)"
        _album = AppStorage(wrappedValue: "", key + ".album")
        _theme = AppStorage(wrappedValue: "Original", key + ".theme")
    }

    private var accent: Color {
        switch theme {
        case "Ocean": TrailColors.primary
        case "Sunset": TrailColors.reward
        case "Forest": TrailColors.success
        default: child.playerAccentColor
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let day = Calendar.current.startOfDay(for: context.date)
            let key = String(Int(day.timeIntervalSince1970))
            let records = appState.store.completions.filter {
                $0.status == .approved && Calendar.current.isDate($0.completedAt, inSameDayAs: day)
            }
            let count = records.filter { $0.childId == child.id }.count
            let opened = album.split(separator: "|").first.map(String.init) == key
            VStack(alignment: .leading, spacing: 12) {
                if albumMode {
                    collection(key, opened: opened, count: count, participants: Set(records.map(\.childId)))
                } else {
                    header
                    route(count)
                    Button {
                        showAlbum = true
                    } label: {
                        Label("\(count) approved today · \(opened ? "My stickers" : count > 0 ? "Open chest" : "1 to unlock chest")", systemImage: "gift.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .padding(.horizontal, 8)
                            .background(TrailColors.background, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(CardPressStyle())
                    let shop = appState.store.rewards.filter { $0.isActive && $0.isEligibleFor(child.id) }
                    if !shop.isEmpty {
                        StarGoalCard(child: child, shop: shop, compact: true)
                    }
                }
            }
            .foregroundStyle(TrailColors.text)
            .padding()
            .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 24))
            .background(TrailColors.background, in: RoundedRectangle(cornerRadius: 24))
        }
        .sheet(isPresented: $showAlbum) {
            NavigationStack {
                ScrollView { AdventureTrail(child: child, albumMode: true).padding() }
                    .navigationTitle("My stickers")
                    .toolbar { Button("Done") { showAlbum = false } }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading) {
            HStack {
                Button { editing.toggle() } label: {
                    ChildAvatarView(avatar: child.avatar, size: 56, photoData: child.photoData, photoURL: child.photoURL)
                        .overlay(Circle().stroke(accent, lineWidth: 3))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "pencil.circle.fill").font(.title2).background(TrailColors.background, in: Circle())
                        }
                }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel("Customize my avatar")
                .accessibilityValue(theme)
                Text("Today’s trail").font(.title3.bold())
                Spacer()
                Label("\(child.activePoints)", systemImage: "star.fill")
                    .font(.headline)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .snappy, value: child.activePoints)
                    .accessibilityLabel("\(child.activePoints) stars")
            }
            if editing {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))]) {
                    ForEach(["Original", "Ocean", "Sunset", "Forest"], id: \.self) { option in
                        Button {
                            theme = option
                        } label: {
                            Text(theme == option ? "✓ \(option)" : option)
                                .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 48)
                                .background(TrailColors.background, in: Capsule())
                        }
                        .buttonStyle(CardPressStyle())
                        .accessibilityAddTraits(theme == option ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func route(_ count: Int) -> some View {
        ZStack {
            Image(systemName: "mountain.2.fill").resizable().scaledToFit().foregroundStyle(accent.opacity(0.36))
            GeometryReader { geo in
                Path { path in
                    path.move(to: CGPoint(x: 22, y: 48))
                    path.addLine(to: CGPoint(x: geo.size.width - 22, y: 24))
                }
                .stroke(style: StrokeStyle(lineWidth: 3, dash: [4, 6]))
            }
            HStack {
                ForEach(1...3, id: \.self) { index in
                    if index > 1 { Spacer() }
                    Text(count >= index ? "✓" : "\(index)").font(.headline)
                        .frame(width: 44, height: 44)
                        .background(count >= index ? TrailColors.rewardLight : TrailColors.background, in: Circle())
                        .offset(y: CGFloat(2 - index) * 12)
                }
            }
        }
        .frame(height: 72)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func collection(_ key: String, opened: Bool, count: Int, participants: Set<String>) -> some View {
        let owned = album.split(separator: "|").dropFirst().map(String.init)
        let kids = appState.store.children
        let team = kids.filter { participants.contains($0.id) }.count
        Text("Daily treasure").font(.title2.bold())
        if opened, let prize = owned.first {
            Text("You found the \(prize) sticker! Come back tomorrow.")
                .accessibilityAddTraits(.updatesFrequently)
        } else if count > 0 {
            Button {
                let missing = stickers.filter { !owned.contains($0) }
                guard let prize = (missing.isEmpty ? stickers : missing).randomElement() else { return }
                album = ([key, prize] + owned.filter { $0 != prize }).joined(separator: "|")
                reveal.toggle()
                Arz.play(.excited)
            } label: {
                Label("Open chest", systemImage: "gift.fill")
                    .font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(TrailColors.primaryDeep, in: Capsule())
            }
            .buttonStyle(CardPressStyle())
        } else {
            Text("Finish one mission today and get it approved to unlock a sticker.")
        }
        Text("My sticker book · \(owned.count)/6").font(.headline)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76))]) {
            ForEach(stickers.indices, id: \.self) { i in
                let found = owned.contains(stickers[i])
                VStack {
                    Image(systemName: found ? symbols[i] : "lock.fill")
                        .font(.title).accessibilityHidden(true)
                        .symbolEffect(.bounce, value: !reduceMotion && reveal && stickers[i] == owned.first)
                    Text(found ? stickers[i] : "Locked").font(.caption.bold())
                }
                .frame(maxWidth: .infinity, minHeight: 84)
                .background(found ? TrailColors.rewardLight : TrailColors.surface, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        Text("Family climb · \(team)/\(kids.count)").font(.headline)
        ProgressView(value: Double(team), total: Double(max(1, kids.count))).accessibilityLabel("Family climb")
        Text(team == kids.count ? "Everyone made it to the summit!" : "Each explorer needs one approved mission today. You can do it together!")
    }
}

struct GoalButton: View {
    let reward: Reward
    @AppStorage private var choice: String

    init(child: Child, reward: Reward) {
        self.reward = reward
        _choice = AppStorage(wrappedValue: "", "kiddo.starGoal.\(child.familyId).\(child.id)")
    }

    var body: some View {
        let pinned = choice == reward.id
        Button {
            choice = pinned ? "" : reward.id
            Arz.play(.happy)
        } label: {
            Label(pinned ? "My goal" : "Set goal", systemImage: pinned ? "checkmark.circle.fill" : "flag")
                .font(.subheadline.bold()).foregroundStyle(TrailColors.text)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(pinned ? TrailColors.rewardLight : TrailColors.primaryLight, in: Capsule())
        }
        .accessibilityLabel("\(pinned ? "Clear goal" : "Set goal"): \(reward.name)")
        .accessibilityAddTraits(pinned ? .isSelected : [])
        .buttonStyle(CardPressStyle())
    }
}
