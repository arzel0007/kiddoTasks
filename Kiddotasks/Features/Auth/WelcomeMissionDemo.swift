import SwiftUI

/// A self-contained example. It never opens a session or touches the family store.
struct WelcomeMissionDemo: View {
    private typealias Colors = KiddoTasksDesignTokens.Colors
    private enum Stage {
        case pick, finish, approve, spend, unlocked

        var face: ArzExpression {
            switch self {
            case .pick: .happy
            case .finish: .determined
            case .approve: .thinking
            case .spend: .laughing
            case .unlocked: .wink
            }
        }

        var title: String {
            switch self {
            case .pick: "Pick a mission"
            case .finish: "Your mission"
            case .approve: "Parent Center"
            case .spend: "Reward shop"
            case .unlocked: "Movie night!"
            }
        }

        var hint: String {
            switch self {
            case .pick: "I’m Arz. Let’s earn a movie night!"
            case .finish: "Pretend you’ve finished your chore."
            case .approve: "Now play the parent. Check the mission and approve it."
            case .spend: "You earned 10 stars. Movie night costs 10 stars."
            case .unlocked: "You spent 10 demo stars. Pick a film together!"
            }
        }
    }

    @State private var stage = Stage.pick
    @State private var mission = ""
    @State private var greeted = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AccessibilityFocusState private var readingTitle: Bool

    var body: some View {
        VStack(spacing: 0) {
            landscape
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Try a mission").font(.subheadline.bold())
                    Spacer()
                    Label(stage == .spend ? "10 stars" : "0 stars", systemImage: "star.fill")
                        .font(.subheadline.bold()).foregroundStyle(Colors.text)
                        .padding(8).background(Colors.rewardLight, in: Capsule())
                        .contentTransition(.numericText())
                }
                Text(stage.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($readingTitle)
                Text(stage.hint).font(.body)
                if stage == .pick {
                    ForEach(["Make my bed", "Water the plants", "Put toys away"], id: \.self) { name in
                        Button {
                            mission = name
                            stage = .finish
                        } label: {
                            HStack {
                                Text(name).font(.headline)
                                Spacer()
                                Image(systemName: "chevron.right").accessibilityHidden(true)
                            }
                            .padding(.horizontal)
                            .frame(minHeight: 52)
                            .background(Colors.surface, in: RoundedRectangle(cornerRadius: 14))
                            .foregroundStyle(Colors.text)
                        }
                        .buttonStyle(KiddoPressStyle())
                    }
                } else {
                    actions
                }
                HStack {
                    Text("Demo only · No account needed").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    if stage != .pick && stage != .unlocked {
                        Button("Restart") { stage = .pick }.frame(minHeight: 44)
                    }
                }
            }
            .padding()
        }
        .background(Colors.surfaceCard)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .kiddotasksShadow(.medium)
        .animation(reduced ? nil : .easeOut(duration: 0.25), value: stage)
        .onChange(of: stage) { _, _ in readingTitle = true }
    }

    @ViewBuilder private var actions: some View {
        let reward = stage == .spend || stage == .unlocked
        Label(reward ? (stage == .spend ? "Movie night · ★ 10" : "Movie night · Unlocked!") : "\(mission) · ★ 10",
              systemImage: reward ? "gift.fill" : "checklist")
            .font(.headline).foregroundStyle(Colors.text)
            .padding().frame(maxWidth: .infinity, alignment: .leading)
            .background(Colors.rewardLight, in: RoundedRectangle(cornerRadius: 14))
        switch stage {
        case .finish:
            PrimaryButton(title: "I did it!", color: Colors.primaryDeep) { stage = .approve }
        case .approve:
            PrimaryButton(title: "Approve · +10 stars", color: Colors.primaryDeep) { stage = .spend }
        case .spend:
            PrimaryButton(title: "Unlock movie night", color: Colors.primaryDeep) { stage = .unlocked }
        case .unlocked:
            PrimaryButton(title: "Play again", color: Colors.primaryDeep) { stage = .pick }
        case .pick: EmptyView()
        }
    }

    private var landscape: some View {
        ZStack(alignment: .bottom) {
            Colors.primaryLight
            Canvas { context, size in
                let w = size.width
                let h = size.height
                context.fill(Path(ellipseIn: CGRect(x: w * 0.76, y: 14, width: 48, height: 48)), with: .color(Colors.reward))
                var mountains = Path()
                mountains.move(to: CGPoint(x: 0, y: h * 0.6))
                mountains.addLine(to: CGPoint(x: w * 0.25, y: 18))
                mountains.addLine(to: CGPoint(x: w * 0.5, y: h * 0.7))
                mountains.addLine(to: CGPoint(x: w * 0.69, y: 42))
                mountains.addLine(to: CGPoint(x: w, y: h * 0.72))
                mountains.addLine(to: CGPoint(x: w, y: h))
                mountains.addLine(to: CGPoint(x: 0, y: h))
                context.fill(mountains, with: .color(Colors.primaryMuted))
                context.fill(Path(ellipseIn: CGRect(x: -w * 0.25, y: h * 0.65, width: w, height: h)), with: .color(Colors.primary))
                context.fill(Path(ellipseIn: CGRect(x: w * 0.3, y: h * 0.7, width: w, height: h)), with: .color(Colors.success))
            }
            HStack {
                Image(systemName: "tree.fill")
                Spacer()
                Image(systemName: "tree.fill")
            }
            .font(.largeTitle).foregroundStyle(Colors.primaryDeep).padding()
            Image(stage.face.assetName).resizable().scaledToFit().frame(height: 125)
                .offset(y: greeted || reduced ? 0 : 12)
                .animation(reduced ? nil : .spring(duration: 0.5), value: greeted)
                .onAppear { greeted = true }
                .id(stage).transition(reduced ? .identity : .scale(scale: 0.88).combined(with: .opacity))
        }
        .frame(height: 142)
        .accessibilityHidden(true)
    }
}
