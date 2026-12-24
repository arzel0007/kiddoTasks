import SwiftUI
#if canImport(FirebaseAuth)
import FirebaseAuth
#endif

struct WelcomeView: View {
    @Environment(AppState.self) private var appState
    @State private var showSignUp = false
    @State private var showSignIn = false
    @State private var showJoinWithCode = false
    @State private var showKidsPIN = false
    @State private var showAbout = false

    @Environment(\.dynamicTypeSize) private var typeSize
    private typealias Colors = KiddoTasksDesignTokens.Colors

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 768 && typeSize <= .xLarge
            let layout = wide ? AnyLayout(HStackLayout(alignment: .center, spacing: 28))
                              : AnyLayout(VStackLayout(spacing: 20))
            ScrollView {
                VStack(spacing: 20) {
                    HStack {
                        KiddoTasksLogoMark(size: 40)
                        Text("KiddoTasks").font(.headline)
                        Spacer()
                        Button("Sign in") { showSignIn = true }
                            .font(.headline).frame(minHeight: 44)
                    }
                    layout {
                        entry
                        WelcomeMissionDemo()
                    }
                    DisclosureGroup("How it works") {
                        VStack(alignment: .leading, spacing: 16) {
                            Label("Add your kids and choose a family PIN. Kids don’t need email accounts.", systemImage: "person.2.fill")
                            Label("Assign chores, set star values and choose which missions need approval.", systemImage: "checklist")
                            Label("Kids earn stars and ask for rewards you choose together.", systemImage: "gift.fill")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical)
                    }
                    .padding()
                    .background(Colors.surfaceCard, in: RoundedRectangle(cornerRadius: 18))
                    DisclosureGroup("Compare family plans") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Free · ₱0 forever").font(.headline)
                            Text("\(KiddoPlan.freeMaxChildren) child, up to \(KiddoPlan.freeMaxTasks) chores and 7 days of history. Includes Kids Station, stars and rewards.")
                            Divider()
                            Text("Premium · \(KiddoPlan.premiumPriceDisplay)").font(.headline)
                            Text("Unlimited kids and chores, co-parent access, full history, allowance modes and weekly bonuses.")
                        }
                        .font(.subheadline)
                        .padding(.vertical)
                    }
                    .padding()
                    .background(Colors.surfaceCard, in: RoundedRectangle(cornerRadius: 18))
                    Text(appState.isCloudEnabled
                         ? "Your family’s missions and stars sync across devices."
                         : "Your family data stays on this device.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("About KiddoTasks") { showAbout = true }
                        .frame(minHeight: 44)
                }
                .frame(maxWidth: wide ? 980 : 540)
                .padding(KiddoTasksDesignTokens.Spacing.medium)
                .frame(maxWidth: .infinity)
            }
        }
        .kiddoPageBackground(KiddoTasksDesignTokens.PageBackgrounds.welcome)
        .sheet(isPresented: $showAbout) {
            AboutKiddoTasksSheet()
                .kiddoBottomSheetForm()
        }
        .sheet(isPresented: $showSignUp) {
            SignUpView()
                .kiddoBottomSheetForm()
        }
        .sheet(isPresented: $showSignIn) {
            SignInView()
                .kiddoBottomSheetForm()
        }
        .sheet(isPresented: $showJoinWithCode) {
            JoinWithCodeView()
                .kiddoBottomSheetForm()
        }
        .sheet(isPresented: $showKidsPIN) {
            KidsPINUnlockView()
                .kiddoBottomSheet()
        }
        .onChange(of: showSignUp) { _, isShowing in
            if isShowing { appState.clearAuthMessages() }
        }
        .onChange(of: showSignIn) { _, isShowing in
            if isShowing { appState.clearAuthMessages() }
        }
        .onChange(of: showJoinWithCode) { _, isShowing in
            if isShowing { appState.clearAuthMessages() }
        }
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Small missions.\nBig little achievements.")
                .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                .accessibilityAddTraits(.isHeader)
            Text("Kids collect stars, parents cheer them on, and everyone chooses rewards together.")
                .foregroundStyle(.secondary)
            entrance("Parent Center", hint: appState.store.hasExistingAccount ? "Welcome back · Sign in" : "Sign in to manage missions", icon: "person.2.fill", primary: true) {
                showSignIn = true
            }
            entrance("Kids Station", hint: "Open with your family PIN", icon: "star.fill", primary: false) {
                showKidsPIN = true
            }
            ViewThatFits(in: .horizontal) {
                HStack { accountLinks }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading) { accountLinks }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var accountLinks: some View {
        Button("Create a free family") { showSignUp = true }.frame(minHeight: 48)
        Spacer(minLength: 10)
        Button("Join with code") { showJoinWithCode = true }.frame(minHeight: 48)
    }

    private func entrance(_ title: String, hint: String, icon: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title2).accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(title).font(.headline)
                    Text(hint).font(.subheadline)
                }
                Spacer()
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .foregroundStyle(primary ? Color.white : Color.primary)
            .multilineTextAlignment(.leading)
            .padding()
            .background(primary ? Colors.primaryDeep : Colors.surfaceCard, in: RoundedRectangle(cornerRadius: 18))
            .kiddotasksShadow(.small)
        }
        .buttonStyle(KiddoPressStyle())
    }

}

struct SignUpView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var familyName = ""
    @State private var parentName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var showPinAlert = false
    @State private var pendingVerificationEmail: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: KiddoTasksDesignTokens.Spacing.medium) {
                    HStack(spacing: 12) {
                        KiddoTasksLogoMark(size: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("New family")
                                .font(KiddoTasksDesignTokens.Typography.titleSmall)
                            Text("Set up chores and rewards in about two minutes.")
                                .font(KiddoTasksDesignTokens.Typography.captionLarge)
                                .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 4)

                    KiddoFormSection(title: "Family", icon: "house.fill") {
                        KiddoTextField(label: "Family name", placeholder: "Our family", text: $familyName)
                        KiddoTextField(label: "Your name", placeholder: "Parent", text: $parentName)
                    }

                    KiddoFormSection(title: "Account", icon: "person.crop.circle") {
                        KiddoTextField(
                            label: "Email",
                            placeholder: "you@example.com",
                            text: $email,
                            keyboard: .emailAddress,
                            autocapitalization: .never
                        )
                        KiddoTextField(
                            label: "Password",
                            placeholder: "6+ characters",
                            text: $password,
                            isSecure: true
                        )
                    }

                    if let error = appState.authenticationError {
                        Text(error)
                            .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.error)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }

                    PrimaryButton(title: appState.isLoading ? "Creating…" : "Create family") {
                        guard password.count >= 6 else {
                            appState.authenticationError = "Password must be at least 6 characters"
                            return
                        }
                        appState.signUp(
                            familyName: familyName.isEmpty ? "Our family" : familyName,
                            parentName: parentName.isEmpty ? "Parent" : parentName,
                            email: email,
                            password: password
                        ) {
                            // Cloud signup: show “check your email” next.
                            if appState.isCloudEnabled {
                                pendingVerificationEmail = email
                            } else if appState.familyBootstrapPIN != nil {
                                showPinAlert = true
                            } else {
                                dismiss()
                            }
                        }
                    }
                    .disabled(email.isEmpty || password.isEmpty || appState.isLoading)
                    .opacity(appState.isLoading ? 0.7 : 1)
                }
                .padding(KiddoTasksDesignTokens.Spacing.medium)
            }
            .kiddoPageBackground(KiddoTasksDesignTokens.PageBackgrounds.parentPage)
            .navigationTitle("New family")
            .onAppear { appState.clearAuthMessages() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        appState.clearAuthMessages()
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showPinAlert) {
                VStack(alignment: .leading, spacing: KiddoTasksDesignTokens.Spacing.medium) {
                    KiddoSheetHeader(title: "Your Kids Station PIN")
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Shared family PIN: \(appState.familyBootstrapPIN ?? "")")
                            .font(KiddoTasksDesignTokens.Typography.headingMedium)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.text)
                        Text("Kids use it once to start a session on the shared iPad.")
                            .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                    }
                    .padding(.horizontal, KiddoTasksDesignTokens.Spacing.large)

                    PrimaryButton(title: "Got it") {
                        dismiss()
                    }
                    .padding(.horizontal, KiddoTasksDesignTokens.Spacing.large)

                    Spacer(minLength: 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(KiddoTasksDesignTokens.Colors.surface)
                .kiddoBottomSheetCompact()
            }
            .sheet(item: $pendingVerificationEmail) { addr in
                EmailVerificationView(email: addr) {
                    pendingVerificationEmail = nil
                    dismiss()
                }
                .kiddoBottomSheetForm()
            }
        }
    }
}

/// Post-signup: confirm email before Parent Center (mirrors ChoreStar-style flow).
struct EmailVerificationView: View {
    let email: String
    let onDone: () -> Void
    @State private var note: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Spacer()
                Text("✉️").font(.system(size: 48))
                Text("Check your email")
                    .font(KiddoTasksDesignTokens.Typography.displaySmall)
                Text("We sent a confirmation link to")
                    .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                Text(email)
                    .font(KiddoTasksDesignTokens.Typography.titleSmall)
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 14).fill(KiddoTasksDesignTokens.Colors.surface))
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Open your inbox")
                    Text("2. Find the message from Kiddotasks")
                    Text("3. Tap the confirmation link")
                    Text("4. Come back and sign in")
                }
                .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let note {
                    Text(note)
                        .font(KiddoTasksDesignTokens.Typography.captionLarge)
                        .foregroundStyle(KiddoTasksDesignTokens.Colors.success)
                }
                Spacer()
                SecondaryButton(title: "Resend confirmation email") {
                    Task {
                        // User is signed in from signup; resend via Auth.
                        #if canImport(FirebaseAuth)
                        if let user = Auth.auth().currentUser {
                            try? await user.sendEmailVerification()
                            note = "Confirmation email sent."
                        }
                        #endif
                    }
                }
                PrimaryButton(title: "I confirmed — sign in") {
                    #if canImport(FirebaseAuth)
                    Task {
                        try? await Auth.auth().currentUser?.reload()
                    }
                    #endif
                    onDone()
                }
            }
            .padding(24)
            .kiddoPageBackground(KiddoTasksDesignTokens.PageBackgrounds.parentPage)
            .navigationTitle("Verify email")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

extension String: @retroactive Identifiable {
    public var id: String { self }
}

struct SignInView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: KiddoTasksDesignTokens.Spacing.medium) {
                    HStack(spacing: 12) {
                        KiddoTasksLogoMark(size: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Welcome back")
                                .font(KiddoTasksDesignTokens.Typography.titleSmall)
                            Text(appState.isCloudEnabled
                                 ? "Sign in to open your family from the cloud."
                                 : "Sign in with the account saved on this device.")
                                .font(KiddoTasksDesignTokens.Typography.captionLarge)
                                .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    KiddoFormSection(title: "Account", icon: "person.crop.circle") {
                        KiddoTextField(
                            label: "Email",
                            placeholder: "you@example.com",
                            text: $email,
                            keyboard: .emailAddress,
                            autocapitalization: .never
                        )
                        KiddoTextField(label: "Password", placeholder: "Your password", text: $password, isSecure: true)
                        Button("Forgot password?") {
                            appState.sendPasswordReset(email: email)
                        }
                        .font(KiddoTasksDesignTokens.Typography.captionLarge)
                        .fontWeight(.semibold)
                        .foregroundStyle(KiddoTasksDesignTokens.Colors.primary)
                        .disabled(email.isEmpty)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if let error = appState.authenticationError {
                        Text(error)
                            .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.error)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let successMessage = appState.successMessage {
                        Text(successMessage)
                            .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.success)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    PrimaryButton(title: appState.isLoading ? "Signing in…" : "Sign in") {
                        Haptic.medium()
                        appState.signIn(email: email, password: password) {
                            dismiss()
                        }
                    }
                    .disabled(email.isEmpty || password.isEmpty || appState.isLoading)
                    .opacity(appState.isLoading ? 0.7 : 1)

                    Text(appState.isCloudEnabled
                         ? "Your account and family live in the cloud, so this family can be opened on any of your devices."
                         : "Right now this family is saved on this device. Connect Firebase to sync it everywhere.")
                        .font(KiddoTasksDesignTokens.Typography.captionLarge)
                        .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(KiddoTasksDesignTokens.Spacing.medium)
            }
            .kiddoPageBackground(KiddoTasksDesignTokens.PageBackgrounds.parentPage)
            .navigationTitle("Sign in")
            .onAppear { appState.clearAuthMessages() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        appState.clearAuthMessages()
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Join an existing family using a shared family code.
struct JoinWithCodeView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var familyCode = ""
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: KiddoTasksDesignTokens.Spacing.medium) {
                    HStack(spacing: 12) {
                        KiddoTasksLogoMark(size: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Join a family")
                                .font(KiddoTasksDesignTokens.Typography.titleSmall)
                            Text("Enter the family code shared by the other parent.")
                                .font(KiddoTasksDesignTokens.Typography.captionLarge)
                                .foregroundStyle(KiddoTasksDesignTokens.Colors.textSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    KiddoFormSection(title: "Family code", icon: "qrcode") {
                        KiddoTextField(
                            label: "Code",
                            placeholder: "KDO-XXXX",
                            text: $familyCode,
                            autocapitalization: .characters
                        )
                        Text("Shown in the other parent's Family tab.")
                            .font(KiddoTasksDesignTokens.Typography.captionSmall)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.textTertiary)
                    }

                    KiddoFormSection(title: "Your account", icon: "person.crop.circle") {
                        KiddoTextField(
                            label: "Email",
                            placeholder: "you@example.com",
                            text: $email,
                            keyboard: .emailAddress,
                            autocapitalization: .never
                        )
                        KiddoTextField(label: "Password", placeholder: "Create a password", text: $password, isSecure: true)
                    }

                    if let error = appState.authenticationError {
                        Text(error)
                            .font(KiddoTasksDesignTokens.Typography.bodyMedium)
                            .foregroundStyle(KiddoTasksDesignTokens.Colors.error)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    PrimaryButton(title: appState.isLoading ? "Joining…" : "Join family") {
                        appState.joinWithCode(
                            code: familyCode,
                            email: email,
                            password: password
                        ) {
                            dismiss()
                        }
                    }
                    .disabled(familyCode.isEmpty || email.isEmpty || password.isEmpty || appState.isLoading)
                    .opacity(appState.isLoading ? 0.7 : 1)
                }
                .padding(KiddoTasksDesignTokens.Spacing.medium)
            }
            .kiddoPageBackground(KiddoTasksDesignTokens.PageBackgrounds.parentPage)
            .navigationTitle("Join family")
            .onAppear { appState.clearAuthMessages() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        appState.clearAuthMessages()
                        dismiss()
                    }
                }
            }
        }
    }
}
