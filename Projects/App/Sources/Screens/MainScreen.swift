import SwiftUI
import SwiftData
import Contacts
import FirebaseAnalytics

// MARK: - Main Screen

struct MainScreen: View {
    enum Mode { case convertAll, convertOne, restoreAll, clearAll }
    enum OperationState { case ready, running, stopped, completed }

    private enum ContactPicker: String, Identifiable {
        case preview, fullConversion, limitedConversion
        var id: Self { self }
    }

    @State private var mode: Mode = .convertAll
    @State private var operationState: OperationState = .ready
    @State private var progressedCount: Int = 0
    @State private var totalCount: Int = 0
    @State private var contactPicker: ContactPicker?
    @State private var isPreparingConvertOne = false
    @State private var selectedContactIdentifier: String?
    @State private var previewContact: CNContact?

    @EnvironmentObject private var adManager: SwiftUIAdManager
    @Environment(\.openURL) private var openURL
    @AppStorage(LSDefaults.Keys.ConvertAllCount) private var convertAllCount: Int = 0

    @Environment(\.modelContext) private var modelContext
    @Query private var backups: [ContactBackup]
    @State private var contactService: ContactService?
    @State private var errorMessage: String?
    @State private var showError = false
    @State private var offerContactSettings = false
    @State private var showRestoreConfirm = false
    @State private var showClearConfirm = false
    @State private var showConvertConfirm = false

    var isRunning: Bool { operationState == .running }

    var progress: Double {
        guard totalCount > 0 else { return 0.0 }
        let p = progressedCount
        return Double(max(0, p)) / Double(totalCount)
    }

    private var displayedCount: Int {
        // Convert One fills the ring for the current save, but the number represents
        // all distinct contacts with a persisted conversion backup.
        mode == .convertOne ? Set(backups.map(\.id)).count : progressedCount
    }

    var statusText: String {
        switch operationState {
        case .ready: return ""
        case .stopped: return NSLocalizedString("STATUS_STOPPED", comment: "")
        case .running, .completed:
            switch mode {
            case .convertAll, .convertOne:
                return NSLocalizedString(operationState == .running ? "STATUS_CONVERTING" : "STATUS_CONVERTED", comment: "")
            case .restoreAll:
                return NSLocalizedString(operationState == .running ? "STATUS_RESTORING" : "STATUS_RESTORED", comment: "")
            case .clearAll:
                return NSLocalizedString(operationState == .running ? "STATUS_CLEARING" : "STATUS_CLEARED", comment: "")
            }
        }
    }

    var body: some View {
        ZStack {
            Color.appBackground
                .ignoresSafeArea()

            RadialGradient(
                colors: [Color.appAmberDeep.opacity(0.12), Color.clear],
                center: .center,
                startRadius: 60,
                endRadius: 200
            )
            .frame(width: 400, height: 400)
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, .spMD)
                    .padding(.top, .spSM)
                    .padding(.bottom, 10)

                Spacer()

                VStack(spacing: .spLG) {
                    progressDisplay

                    convertAllButton
                        .padding(.horizontal, .spMD)
                }

                Spacer()

                actionsCard
                    .padding(.horizontal, .spMD)

                Spacer()

                bottomBar
                    .padding(.horizontal, .spMD)
                    .padding(.bottom, .spXS)

                BannerAdView(unitName: .homeBanner)
            }
        }
        .navigationBarHidden(true)
        .navigationDestination(item: $previewContact) { contact in
            PreviewScreen(
                contact: contact,
                originalImage: backups
                    .first { $0.id == contact.identifier }
                    .flatMap { $0.imageData }
                    .flatMap(UIImage.init(data:)),
                generatedImageData: backups
                    .first { $0.id == contact.identifier }
                    .flatMap { $0.generatedImage }
            )
        }
        .onAppear {
            contactService = ContactService(modelContext: modelContext)
            guard mode != .convertOne else { return }
            progressedCount = backups.count
            // Don't ask for access or enumerate contacts before the user starts a Contacts action.
            guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
                totalCount = backups.count
                return
            }
            Task {
                let count = try? await ContactStore.shared.fetchCount()
                guard mode != .convertOne else { return }
                totalCount = max(count ?? 0, backups.count)
            }
        }
        .alert("ERROR", isPresented: $showError) {
            if offerContactSettings {
                Button("CONTACTS_OPEN_IOS_SETTINGS", action: openContactSettings)
            }
            Button("OK", role: .cancel) { offerContactSettings = false }
        } message: {
            Text(errorMessage ?? "")
        }
        .confirmationDialog(
            NSLocalizedString("WARN_RESTORE_CONTACTS_MSG", comment: ""),
            isPresented: $showRestoreConfirm,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("WARN_RESTORE_CONTACTS_RESTORE", comment: ""), role: .destructive) {
                Task { await runRestore() }
            }
        }
        .confirmationDialog(
            NSLocalizedString("WARN_CLEAR_PHOTOS_TITLE", comment: ""),
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("WARN_CLEAR_PHOTOS_CLEAR", comment: ""), role: .destructive) {
                Task { await runClearPhotos() }
            }
        } message: {
            Text(NSLocalizedString("WARN_CLEAR_PHOTOS_MSG", comment: ""))
        }
        .confirmationDialog(
            convertConfirmTitle,
            isPresented: $showConvertConfirm,
            titleVisibility: .visible
        ) {
            Button(convertConfirmButtonTitle) {
                confirmConvertAll()
            }
            Button(NSLocalizedString("WARN_CONVERT_ALL_LATER", comment: ""), role: .cancel) {}
        }
        .sheet(item: $contactPicker, onDismiss: convertPickedContact) { picker in
            switch picker {
            case .preview:
                ContactPickerView { contact in
                    contactPicker = nil
                    if let contact {
                        Analytics.logLeesamEvent(.previewCall)
                        previewContact = contact
                    }
                }
            case .fullConversion:
                ContactPickerView { contact in
                    selectedContactIdentifier = contact?.identifier
                    contactPicker = nil
                }
            case .limitedConversion:
                LimitedContactPickerView { identifier in
                    selectedContactIdentifier = identifier
                    contactPicker = nil
                }
            }
        }
    }

    // MARK: - Subviews

    private var progressDisplay: some View {
        ZStack {
            RingProgressView(progress: progress)
                .frame(width: 240, height: 240)
                .shadow(color: Color.appAmberDeep.opacity(0.25), radius: 20)

            VStack(spacing: .sp2xs) {
                Text("\(displayedCount)")
                    .font(.system(size: 80, weight: .thin))
                    .monospacedDigit()
                    .foregroundStyle(Color.appTextPrimary)
                if !statusText.isEmpty {
                    Text(statusText)
                        .appEyebrow()
                        .foregroundStyle(Color.appTextTertiary)
                }
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: .spSM) {
            if let icon = Bundle.main.appIcon {
                Image(uiImage: icon)
                    .resizable()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: .radiusSM, style: .continuous))
            }
            Text("MAIN_APP_TITLE")
                .font(.title3.bold())
            Spacer()
            Button {
                contactPicker = .preview
            } label: {
                Text("MAIN_PREVIEW")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.regularMaterial)
                    .clipShape(Capsule())
            }
            .foregroundStyle(Color.appTextPrimary)
            .disabled(isPreparingConvertOne || (isRunning && mode == .convertOne))
        }
    }

    private var convertAllButton: some View {
        let canStop = isRunning && mode != .convertOne
        return Button {
            if canStop {
                operationState = .stopped
            } else {
                showConvertConfirm = true
            }
        } label: {
            HStack(spacing: .spXS) {
                Image(systemName: canStop ? "stop.fill" : "arrow.2.squarepath")
                    .font(.body.weight(.semibold))
                Text(canStop ? NSLocalizedString("STOP", comment: "") : NSLocalizedString("MAIN_CONVERT", comment: ""))
                    .appBody()
                    .fontWeight(.semibold)
            }
        }
        .buttonStyle(
            AppCapsuleButtonStyle(
                tone: canStop ? .destructive : .primary,
                foreground: canStop ? .appNightText : .appInk
            )
        )
        .disabled(isPreparingConvertOne || (isRunning && mode == .convertOne))
        .animation(.appEase, value: isRunning)
    }

    private var actionsCard: some View {
        VStack(spacing: 0) {
            Button(action: presentConvertOnePicker) {
                AppActionRow(title: "MAIN_CONVERT_ONE", icon: "arrow.2.squarepath")
            }
            .disabled(isRunning || isPreparingConvertOne)

            Divider()
                .padding(.leading, 62)
                .foregroundStyle(Color.appSeparator)

            NavigationLink(destination: SettingsScreen()) {
                AppActionRow(
                    title: "SETTINGS_TITLE",
                    icon: "gearshape.fill",
                    iconBackgroundColor: .appTextSecondary,
                    iconForeground: .appBackground
                )
            }
        }
        .appCard()
    }

    private var bottomBar: some View {
        HStack(spacing: .spSM) {
            let restoreDisabled = isPreparingConvertOne || (isRunning && mode != .restoreAll)
            let clearDisabled = isPreparingConvertOne || (isRunning && mode != .clearAll)

            Button {
                if isRunning && mode == .restoreAll {
                    operationState = .stopped
                } else {
                    Task { await startRestore() }
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.title3)
                    Text("MAIN_RESTORE")
                        .appCaption()
                        .fontWeight(.semibold)
                }
                .foregroundStyle(restoreDisabled ? Color.appDisabled : Color.appSuccess)
                .frame(maxWidth: .infinity, minHeight: 60)
                .background(
                    RoundedRectangle(cornerRadius: .radiusMD, style: .continuous)
                        .fill(Color.appSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: .radiusMD, style: .continuous)
                                .stroke(Color.appBorder, lineWidth: 1)
                        )
                )
            }
            .disabled(restoreDisabled)

            Button {
                if isRunning && mode == .clearAll {
                    operationState = .stopped
                } else {
                    Task { await startClearPhotos() }
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "trash")
                        .font(.title3)
                    Text("MAIN_CLEAR_PHOTOS")
                        .appCaption()
                        .fontWeight(.semibold)
                }
                .foregroundStyle(clearDisabled ? Color.appDisabled : Color.appTextSecondary)
                .frame(maxWidth: .infinity, minHeight: 60)
                .background(
                    RoundedRectangle(cornerRadius: .radiusMD, style: .continuous)
                        .fill(Color.appSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: .radiusMD, style: .continuous)
                                .stroke(Color.appBorder, lineWidth: 1)
                        )
                )
            }
            .disabled(clearDisabled)
        }
    }

    // MARK: - Convert All Confirmation Copy

    /// The very first Convert All (lifetime) runs free, so it uses the plain copy.
    /// Every subsequent run is ad-gated, so the dialog says so up front.
    /// `convertAllCount` is `@AppStorage`, and the dialog is shown before
    /// `confirmConvertAll` increments it, so `== 0` here means "first run".
    private var convertConfirmTitle: String {
        convertAllCount == 0
            ? NSLocalizedString("WARN_CONVERT_ALL_MSG", comment: "")
            : NSLocalizedString("WARN_CONVERT_ALL_AD_MSG", comment: "")
    }

    private var convertConfirmButtonTitle: String {
        convertAllCount == 0
            ? NSLocalizedString("WARN_CONVERT_ALL_CONVERT", comment: "")
            : NSLocalizedString("WARN_CONVERT_ALL_AD_CONVERT", comment: "")
    }

    // MARK: - Ad Helper

    /// Starts a confirmed "Convert All".
    ///
    /// The first Convert All ever (lifetime, persisted) is free — no ATT prompt, no ad —
    /// and just starts the conversion.
    ///
    /// Every subsequent run requests App Tracking, then fires the full interstitial
    /// *fire-and-forget* — it plays **over** the conversion, which starts immediately
    /// and is the only awaited work. The ad's dismissal gates nothing: skip it and the
    /// progress ring is already advancing behind it; if the conversion finishes first,
    /// the ad simply dismisses onto the completed state. A soft ad failure (no-fill /
    /// frequency cap / offline / not-ready) is a silent no-op — the conversion still runs.
    ///
    /// The counter is consumed on confirm, not on completion: a cancelled or failed
    /// run still uses up the free slot.
    private func confirmConvertAll() {
        let isFirstConvertAll = convertAllCount == 0
        LSDefaults.increaseConvertAllCount()

        guard !isFirstConvertAll else {
            Task { await startConvertAll() }
            return
        }

        Task {
            await adManager.requestAppTrackingIfNeed()
            adManager.showInterstitial(unit: .full)
            await startConvertAll()
        }
    }

    // MARK: - Operations

    private func presentConvertOnePicker() {
        guard !isPreparingConvertOne, !isRunning else { return }
        isPreparingConvertOne = true
        Task {
            defer { isPreparingConvertOne = false }
            do {
                try await ContactStore.shared.requestAccessForSelectedContact()
                switch CNContactStore.authorizationStatus(for: .contacts) {
                case .limited:
                    contactPicker = .limitedConversion
                case .authorized:
                    contactPicker = .fullConversion
                case .restricted:
                    throw ContactError.accessRestricted
                default:
                    throw ContactError.permissionDenied
                }
            } catch {
                presentConvertOneError(error)
            }
        }
    }

    private func convertPickedContact() {
        guard let identifier = selectedContactIdentifier else { return }
        selectedContactIdentifier = nil
        Analytics.logLeesamEvent(.convertOne)
        runConvertOne(identifier)
    }

    private func openContactSettings() {
        offerContactSettings = false
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    private func presentConvertOneError(_ error: Error) {
        offerContactSettings = (error as? ContactError) == .permissionDenied
        errorMessage = error.localizedDescription
        showError = true
    }

    private func runConvertOne(_ identifier: String) {
        let service = contactService ?? ContactService(modelContext: modelContext)
        mode = .convertOne
        operationState = .running
        progressedCount = 0
        totalCount = 1

        Task {
            do {
                try await service.convertOne(identifier)
                progressedCount = 1
                operationState = .completed
            } catch {
                operationState = .ready
                presentConvertOneError(error)
            }
        }
    }

    private func startConvertAll() async {
        guard let service = contactService else { return }
        Analytics.logLeesamEvent(.startConvertAll)
        mode = .convertAll
        operationState = .running
        progressedCount = 0
        totalCount = 0
        do {
            try await service.convertAll(
                onProgress: { done, total in
                    progressedCount = done
                    totalCount = total
                },
                isCancelled: { self.operationState == .stopped }
            )
            Analytics.logLeesamEvent(.finishConvertAll)
            operationState = .completed
            progressedCount = backups.count
        } catch {
            operationState = .ready
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func startRestore() async {
        guard backups.count > 0 else {
            errorMessage = NSLocalizedString("ERR_NO_BAK_CONTACTS", comment: "")
            showError = true
            return
        }
        showRestoreConfirm = true
    }

    private func runRestore() async {
        guard let service = contactService else { return }
        Analytics.logLeesamEvent(.startRestore)
        mode = .restoreAll
        operationState = .running
        let initialCount = backups.count
        progressedCount = initialCount
        do {
            try await service.restoreAll(
                onProgress: { done, _ in
                    progressedCount = initialCount - done
                },
                isCancelled: { self.operationState == .stopped }
            )
            Analytics.logLeesamEvent(.finishRestore)
            operationState = .completed
            progressedCount = 0
        } catch {
            operationState = .ready
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func startClearPhotos() async {
        showClearConfirm = true
    }

    private func runClearPhotos() async {
        guard let service = contactService else { return }
        Analytics.logLeesamEvent(.startClear)
        mode = .clearAll
        operationState = .running
        progressedCount = 0
        totalCount = 0
        do {
            try await service.clearAllPhotos(
                onProgress: { done, total in
                    progressedCount = done
                    totalCount = total
                },
                isCancelled: { self.operationState == .stopped }
            )
            Analytics.logLeesamEvent(.finishClear)
            operationState = .completed
        } catch {
            operationState = .ready
            errorMessage = error.localizedDescription
            showError = true
        }
    }
}

// MARK: - Ring Progress View

private struct RingProgressView: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.appSurface2, lineWidth: 20)

            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    LinearGradient(
                        colors: [Color.appAmber, Color.appAmberDeep],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 20, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.appRing, value: progress)

            Circle()
                .fill(Color.appBackground)
                .padding(11)
        }
    }
}

// MARK: - Bundle + App Icon

private extension Bundle {
    var appIcon: UIImage? {
        guard
            let icons = infoDictionary?["CFBundleIcons"] as? [String: Any],
            let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
            let files = primary["CFBundleIconFiles"] as? [String],
            let name = files.last
        else { return nil }
        return UIImage(named: name)
    }
}
