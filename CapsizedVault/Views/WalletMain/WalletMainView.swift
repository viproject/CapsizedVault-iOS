//
//  WalletMainView.swift
//  CapsizedVault
//

import SwiftUI
import Realm
import RealmSwift
import CapsizedMoneroKit
import HsToolKit

private enum WalletSheetPending { case addWallet, restoreWallet }
private enum SettingsSheetPending { case security, nodes, backup, edit, remove }

struct WalletMainView: View {

    @StateObject private var walletManager = WalletManager.shared
    @StateObject private var priceManager = CoinPriceManager.shared
    @StateObject private var authManager = AuthManager.shared

    // Bottom sheet visibility
    @State private var showingAccountSheet = false
    @State private var showingWalletSheet = false
    @State private var showingSettingsSheet = false

    // Pending actions to fire after a sheet closes (avoids same-frame double-present)
    @State private var walletSheetPending: WalletSheetPending? = nil
    @State private var settingsSheetPending: SettingsSheetPending? = nil

    @Environment(\.scenePhase) private var scenePhase

    // Balance privacy toggle — persisted across launches; reset on foreground when amountHidden is on
    @AppStorage("balanceVisible") private var balanceVisible = false

    // Mirrors NodeSettingsView's "Choose node automatically" toggle — when off, the wallet is
    // pinned to one node and cannot fail over, so connection errors need a route to node settings.
    @AppStorage("nodeAutoSelect") private var nodeAutoSelect = true

    // Native sheet / full-screen cover flow state
    @State private var showingAddWallet = false
    @State private var showingRestoreWallet = false
    @State private var showingBackupWallet = false
    @State private var showingBackupAlert = false
    @State private var showingEditWallet = false
    @State private var showingRemoveWallet = false
    // Set by RemoveWalletView on confirm; the removal itself runs in the sheet's onDismiss so
    // the wallet swap happens on-screen rather than hidden behind the dismissing sheet.
    @State private var pendingWalletRemoval = false
    @State private var walletRemovedNotice: WalletRemovedNotice?
    // True from the moment Remove is confirmed until the slide-down/slide-in transition below
    // has finished — swaps the root transition from the usual cross-fade to a directional slide.
    @State private var isRemovingWallet = false
    @State private var showingAppSettings = false
    @State private var showingNodeSettings = false
    @State private var showingZcashServerSettings = false
    @State private var showingReceiveXMR = false
    @State private var showingReceiveZEC = false
    @State private var showingSendXMR = false
    @State private var showingSendZEC = false
    @State private var selectedTransactionHash: String?
    @State private var selectedZcashTransaction: WalletTransaction?
    @State private var showingZcashBalancePools = false
    @State private var labelInput = ""
    @State private var showingWatchOnlySendAlert = false
    @State private var showingShieldConfirm = false
    @State private var shieldResultMessage: String?

    // Mac sidebar state (kept for reference)
    @State private var showingTitleAlert = false
    @State private var titleInput = ""

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    // MARK: - Body

    // Normal wallet switch/add: cross-fade. Wallet removal: the removed wallet's screen slides
    // down and off while the new active wallet (or Onboarding) slides in from the top.
    private var rootTransition: AnyTransition {
        isRemovingWallet
            ? .asymmetric(insertion: .move(edge: .top), removal: .move(edge: .bottom))
            : .opacity.combined(with: .scale(scale: 0.98))
    }

    var body: some View {
        Group {
            if let wallet = walletManager.activeWallet {
                mainContent(wallet)
                    .id(wallet.walletId)
                    .transition(rootTransition)
            } else {
                OnboardingView(
                    onCreateWallet: { showingAddWallet = true },
                    onImportWallet: { showingRestoreWallet = true }
                )
                .transition(rootTransition)
            }
        }
        .overlay(alignment: .top) {
            if let notice = walletRemovedNotice {
                WalletRemovedBanner(notice: notice) {
                    withAnimation(.easeInOut(duration: 0.25)) { walletRemovedNotice = nil }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: notice.id) {
                    // Don't use `try?` here: if SwiftUI cancels the task (e.g. the overlay is
                    // re-rendered during the wallet-swap animation), the sleep would end early
                    // and hide the banner too soon. A cancelled task just returns; a restarted
                    // one waits the full duration again.
                    do {
                        try await Task.sleep(for: .seconds(3))
                    } catch {
                        return
                    }
                    guard walletRemovedNotice?.id == notice.id else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { walletRemovedNotice = nil }
                }
            }
        }
        // --- Bottom sheets (native) ---
        .sheet(isPresented: $showingAccountSheet) {
            switch walletManager.activeWallet?.kind {
            case .monero(let wallet):
                AccountSwitchSheet(
                    wallet: wallet,
                    xmrPrice: priceManager.price(for: .monero, in: .usd),
                    balanceVisible: balanceVisible
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
                .presentationContentInteraction(.scrolls)
            case .zcash(let wallet):
                ZcashAccountSwitchSheet(
                    wallet: wallet,
                    price: priceManager.price(for: .zcash, in: .usd),
                    balanceVisible: balanceVisible
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
                .presentationContentInteraction(.scrolls)
            case .none:
                EmptyView()
            }
        }
        .sheet(isPresented: $showingWalletSheet, onDismiss: {
            guard let action = walletSheetPending else { return }
            walletSheetPending = nil
            switch action {
            case .addWallet: showingAddWallet = true
            case .restoreWallet: showingRestoreWallet = true
            }
        }) {
            WalletSwitchSheet(
                walletManager: walletManager,
                price: { priceManager.price(for: $0.coinId, in: .usd) },
                balanceVisible: balanceVisible,
                onAddWallet: { walletSheetPending = .addWallet },
                onRestoreWallet: { walletSheetPending = .restoreWallet }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(28)
            .presentationContentInteraction(.scrolls)
        }
        .sheet(isPresented: $showingSettingsSheet, onDismiss: {
            guard let action = settingsSheetPending else { return }
            settingsSheetPending = nil
            switch action {
            case .security: showingAppSettings = true
            case .nodes:
                if walletManager.activeWallet?.zcashWallet != nil {
                    showingZcashServerSettings = true
                } else {
                    showingNodeSettings = true
                }
            case .backup: showingBackupWallet = true
            case .edit:
                labelInput = walletManager.activeWallet?.title ?? ""
                showingEditWallet = true
            case .remove: showingRemoveWallet = true
            }
        }) {
            let settingsSheet = SettingsSheet(
                isWatchOnly: walletManager.activeWallet?.isWatchOnly ?? false,
                onSecurity: { settingsSheetPending = .security },
                onNodes: { settingsSheetPending = .nodes },
                onBackup: { settingsSheetPending = .backup },
                onEditWallet: { settingsSheetPending = .edit },
                onRemoveWallet: { settingsSheetPending = .remove }
            )
            if UIDevice.current.userInterfaceIdiom == .pad {
                if #available(iOS 18.0, *) {
                    settingsSheet
                        .presentationSizing(.page)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                        .presentationCornerRadius(28)
                } else {
                    settingsSheet
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                        .presentationCornerRadius(28)
                }
            } else {
                settingsSheet
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(28)
            }
        }
        // --- Existing sheets & full-screen covers ---
        .fullScreenCover(isPresented: $showingAddWallet) {
            AddWalletMainView(isPresented: $showingAddWallet, currentWalletType: .moneroNew)
        }
        .fullScreenCover(isPresented: $showingRestoreWallet) {
            AddWalletMainView(isPresented: $showingRestoreWallet, currentWalletType: .moneroRestore)
        }
        .fullScreenCover(isPresented: $showingBackupWallet) {
            if let activeWallet = walletManager.activeWallet {
                switch activeWallet.kind {
                case .monero(let moneroWallet):
                    BackupWalletMainView(isPresented: $showingBackupWallet, activeWallet: moneroWallet, onBackedUp: {
                        walletManager.clearPendingSeedBackup(for: activeWallet)
                    })
                case .zcash(let zecWallet):
                    BackupWalletZcashView(isPresented: $showingBackupWallet, activeWallet: zecWallet, onBackedUp: {
                        walletManager.clearPendingSeedBackup(for: activeWallet)
                    })
                }
            }
        }
        .alert("Backup Required", isPresented: $showingBackupAlert) {
            Button("Open Backup") {
                showingBackupWallet = true
            }
            Button("I Already Have a Backup", role: .destructive) {
                if let wallet = walletManager.activeWallet {
                    walletManager.clearPendingSeedBackup(for: wallet)
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Save your seed phrase so you can always recover your wallet if your device is lost or reset.")
        }
        .fullScreenCover(isPresented: $showingEditWallet) {
            EditWalletView(walletTitle: $labelInput) {
                walletManager.updateActiveWalletTitle(labelInput)
                showingEditWallet = false
            }
        }
        .sheet(isPresented: $showingRemoveWallet, onDismiss: {
            guard pendingWalletRemoval else { return }
            pendingWalletRemoval = false
            let removedTitle = walletManager.activeWallet?.title ?? ""
            // The sheet (and the confirmation alert before it) are still finishing their own
            // dismiss animation on the same layer tree right as `onDismiss` fires. Starting our
            // own transform-based slide immediately stacks it on top of that still-settling
            // animation, which is what the Core Animation "composite animation already
            // running"/decomposition console warning is about and what made the removal visibly
            // stutter/freeze on device. A short beat lets that settle first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(.easeInOut(duration: 0.35)) {
                    walletManager.removeActiveWallet()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    isRemovingWallet = false
                    withAnimation(.easeInOut(duration: 0.25)) {
                        walletRemovedNotice = WalletRemovedNotice(
                            removedTitle: removedTitle,
                            nowShowingTitle: walletManager.activeWallet?.title
                        )
                    }
                }
            }
        }) {
            RemoveWalletView(
                walletTitle: walletManager.activeWallet?.title ?? "",
                isWatchOnly: walletManager.activeWallet?.isWatchOnly ?? false,
                onRemove: {
                    isRemovingWallet = true
                    pendingWalletRemoval = true
                    showingRemoveWallet = false
                },
                onCancel: { showingRemoveWallet = false }
            )
            .presentationDetents([.height(360)])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(28)
        }
        .sheet(isPresented: $showingAppSettings) {
            AppSettingsView()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(20)
        }
        .fullScreenCover(isPresented: $showingNodeSettings) {
            NodeSettingsView()
        }
        .fullScreenCover(isPresented: $showingZcashServerSettings) {
            ZcashServerSettingsView()
        }
        .sheet(isPresented: $showingReceiveXMR) {
            ReceiveXMRView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(20)
        }
        .sheet(isPresented: $showingReceiveZEC) {
            ReceiveZECView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(20)
        }
        .sheet(isPresented: $showingSendXMR, onDismiss: {
            ReviewManager.shared.requestPendingReviewIfNeeded()
        }) {
            SendXMRView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(20)
        }
        .sheet(isPresented: $showingSendZEC, onDismiss: {
            ReviewManager.shared.requestPendingReviewIfNeeded()
        }) {
            SendZECView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(20)
        }
        .sheet(isPresented: Binding(
            get: { selectedTransactionHash != nil },
            set: { if !$0 { selectedTransactionHash = nil } }
        )) {
            if let hash = selectedTransactionHash,
               let wallet = walletManager.activeWallet?.moneroWallet,
               let tx = wallet.moneroTransactions.first(where: { $0.hash == hash }) {
                TransactionDetailsView(
                    transaction: tx,
                    wallet: wallet
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(20)
            }
        }
        .sheet(item: $selectedZcashTransaction) { tx in
            if let wallet = walletManager.activeWallet?.zcashWallet {
                ZcashTransactionDetailsView(
                    transaction: tx,
                    wallet: wallet
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(20)
            }
        }
        .sheet(isPresented: $showingZcashBalancePools) {
            if let wallet = walletManager.activeWallet?.zcashWallet {
                ZcashBalancePoolsView(
                    wallet: wallet,
                    price: priceManager.price(for: .zcash, in: .usd),
                    balanceVisible: balanceVisible
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(20)
            }
        }
        .onChange(of: scenePhase) { phase in
            if (phase == .background || phase == .inactive) && authManager.isAmountHiddenEnabled {
                balanceVisible = false
            }
        }
        .task {
            // Force-hide amounts on cold launch when amount-hidden setting is on
            if authManager.isAmountHiddenEnabled {
                balanceVisible = false
            }
        }
    }

    // MARK: - Main content

    private func mainContent(_ wallet: BaseWallet) -> some View {
        let price = priceManager.price(for: wallet.coin.coinId, in: .usd)
        let account = wallet.accounts.first(where: { $0.index == Int(wallet.activeAccountIndex) })
            ?? WalletAccountBalance(
                index: Int(wallet.activeAccountIndex),
                label: "",
                total: .zero(wallet.coin),
                spendable: .zero(wallet.coin),
                pending: .zero(wallet.coin),
                transparent: nil
            )
        let hasPending = !account.pending.isZero

        return ZStack {
            Color.dsBackground.ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    // 1. Header row
                    headerRow(wallet)
                        .padding(.bottom, 18)

                    // 2. Account pill (only for wallets that can have more than one account)
                    if wallet.capabilities.supportsMultipleAccounts {
                        accountPill(wallet)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.bottom, wallet.pendingSeedBackup ? 16 : 24)
                    }

                    // 3. Backup banner (optional)
                    if wallet.pendingSeedBackup {
                        backupBanner()
                            .padding(.bottom, 24)
                    }

                    // 4. Balance card (no account pill above it on a ZEC view-only wallet, so
                    // it needs its own top padding instead)
                    balanceCard(wallet, account: account, price: price, hasPending: hasPending)
                        .padding(.top, wallet.capabilities.supportsMultipleAccounts ? 0 : 30)
                        .padding(.bottom, 8)

                    // 4a. View-only balance disclaimer
                    if wallet.isWatchOnly {
                        Text("Balance may include spent funds (view-only)")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsTextTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 8)
                    }

                    // 5. Exchange rate caption
                    if price > 0 {
                        Text("1 \(wallet.coin.ticker) = \(String(format: "$%.2f", price))")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsTextTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 16)
                    } else {
                        Spacer().frame(height: 16)
                    }

                    // 6. Quick actions
                    quickActionsRow(wallet)
                        .padding(.bottom, wallet.pendingSeedBackup ? 12 : 16)

                    // 7. Sync status card
                    syncCard(wallet)
                        .padding(.bottom, 34)

                    // 8. Transactions header (divider + label)
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(Color.dsBorder)
                            .frame(height: 1)
                        HStack {
                            Text("Transactions")
                                .font(.dsHeadingMD)
                                .foregroundStyle(Color.dsTextPrimary)
                            Spacer()
                        }
                        .padding(.top, 20)
                    }
                    .padding(.bottom, 12)

                    // 9. Transaction list or empty state
                    transactionSection(wallet, price: price)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
            .hideTopScrollEdgeEffect()
        }
    }

    // MARK: - Header row

    @ViewBuilder
    private func headerRow(_ wallet: BaseWallet) -> some View {
        HStack {
            // Wallet switcher button
            Button {
                showingWalletSheet = true
            } label: {
                HStack(spacing: 10) {
                    // Coin logo tile
                    Image(wallet.coin.logoAssetName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 12))

                    // Labels
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Wallet")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsTextTertiary)
                        HStack(spacing: 6) {
                            Text(wallet.title)
                                .font(.dsBodyMD)
                                .foregroundStyle(Color.dsTextPrimary)
                            if wallet.isWatchOnly {
                                Text("View-only")
                                    .font(.dsCaption)
                                    .foregroundStyle(Color.dsAccentStrong)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.dsJadeSoft)
                                    .clipShape(Capsule())
                            }
                        }
                    }

                    Image(systemName: "chevron.right")
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsTextTertiary)
                }
            }
            .buttonStyle(.plain)

            Spacer()

            // Settings gear button
            Button {
                showingSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.dsTextPrimary)
                    .frame(width: 36, height: 36)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.dsBorder, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Account pill

    @ViewBuilder
    private func accountPill(_ wallet: BaseWallet) -> some View {
        let label = wallet.accountLabel(for: wallet.activeAccountIndex)
        let initial = String(label.prefix(1)).uppercased()

        Button {
            showingAccountSheet = true
        } label: {
            HStack(spacing: 8) {
                // Mini avatar
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.dsJadeSoft)
                    Text(initial)
                        .font(.dsBodySM)
                        .foregroundStyle(Color.dsAccentStrong)
                }
                .frame(width: 20, height: 20)

                Text(label)
                    .font(.dsLabelMD)
                    .foregroundStyle(Color.dsAccentStrong)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dsAccentStrong)
            }
            .padding(.vertical, 5)
            .padding(.leading, 5)
            .padding(.trailing, 13)
            .overlay(
                Capsule()
                    .stroke(Color.dsJadeSoft, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Backup banner

    @ViewBuilder
    private func backupBanner() -> some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 18))
                .foregroundStyle(Color.dsDanger)

            VStack(alignment: .leading, spacing: 2) {
                Text("Backup required")
                    .font(.dsBodyMD)
                    .foregroundStyle(Color.dsTextPrimary)
                Text("Save your recovery phrase to secure this wallet")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsTextSecondary)
            }

            Spacer()

            Button {
                showingBackupAlert = true
            } label: {
                Text("Back up now")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsDanger)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 12)
                    .overlay(
                        Capsule()
                            .stroke(Color.dsDanger, lineWidth: 1.5)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.dsDangerSoft)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - Balance card

    @ViewBuilder
    private func balanceCard(_ wallet: BaseWallet, account: WalletAccountBalance, price: Double, hasPending: Bool) -> some View {
        let displayAmount = hasPending ? account.spendable : account.total
        let displayValue = displayAmount.formatted(style: .balance)
        let displayUSD = displayAmount.fiat(price: price)
        let totalValue = account.total.formatted(style: .balance)
        let lockedValue = account.pending.formatted(style: .balance)
        let ticker = wallet.coin.ticker

        ZStack(alignment: .topLeading) {
            // Gradient background
            LinearGradient(
                colors: [Color.green600, Color.green700],
                startPoint: UnitPoint(x: 0.15, y: 0),
                endPoint: UnitPoint(x: 0.85, y: 1)
            )

            // Decorative circles
            GeometryReader { geo in
                // Large soft filled circle (top-right, overflows by 30px)
                Circle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 130, height: 130)
                    .position(x: geo.size.width - 35, y: 35)

                // Dashed circle (60px inset from right/top)
                Circle()
                    .stroke(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    .frame(width: 70, height: 70)
                    .position(x: geo.size.width - 95, y: 95)
            }

            // Card content
            VStack(alignment: .leading, spacing: 0) {
                // Label row + eye toggle
                HStack {
                    Text(hasPending ? "Available now" : "Total balance")
                        .font(.dsLabelMD)
                        .foregroundStyle(Color.white.opacity(0.75))

                    Spacer()

                    Button {
                        balanceVisible.toggle()
                    } label: {
                        Image(systemName: balanceVisible ? "eye" : "eye.slash")
                            .font(.dsBodySM)
                            .foregroundStyle(Color.white)
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.14))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }

                // Main balance figure
                Group {
                    if wallet.zcashWallet != nil {
                        Button { showingZcashBalancePools = true } label: {
                            balanceFigure(displayValue: displayValue, ticker: ticker)
                        }
                        .buttonStyle(.plain)
                    } else {
                        balanceFigure(displayValue: displayValue, ticker: ticker)
                    }
                }
                .padding(.top, 8)

                // USD equivalent
                Text(balanceVisible ? "≈ \(String(format: "$%.2f", displayUSD)) USD" : "≈ •••• USD")
                    .font(.dsBodyMD)
                    .foregroundStyle(Color.white.opacity(0.85))
                    .padding(.top, 4)

                // Pending split row (only shown when funds are locked)
                if hasPending {
                    Divider()
                        .background(Color.white.opacity(0.14))
                        .padding(.top, 16)

                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Total balance")
                                .font(.dsLabelMD)
                                .foregroundStyle(Color.white.opacity(0.75))
                            Text(balanceVisible ? "\(totalValue) \(ticker)" : "••••")
                                .font(.dsButtonLG.monospacedDigit())
                                .foregroundStyle(Color.white)
                        }

                        Spacer()

                        VStack(alignment: .trailing, spacing: 2) {
                            HStack(spacing: 4) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color(red: 0.941, green: 0.776, blue: 0.490)) // #F0C67D
                                Text("Locked")
                                    .font(.dsCaption)
                                    .foregroundStyle(Color.white.opacity(0.75))
                            }
                            Text(balanceVisible ? "\(lockedValue) \(ticker)" : "••••")
                                .font(.dsBodySM.monospacedDigit())
                                .foregroundStyle(Color(red: 0.941, green: 0.776, blue: 0.490))
                        }
                    }
                    .padding(.top, 14)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 22)
            .padding(.bottom, 24)
        }
        .clipShape(RoundedRectangle(cornerRadius: 28))
    }

    /// Extracted so the Zcash case can wrap the exact same figure in a tap target (opens
    /// "Balance Across Pools") without duplicating its styling.
    private func balanceFigure(displayValue: String, ticker: String) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 8) {
            Text(balanceVisible ? displayValue : "••••")
                .font(.system(size: 34, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.white)
            Text(ticker)
                .font(.dsBodyLG)
                .foregroundStyle(Color.white.opacity(0.8))
        }
    }

    // MARK: - Quick actions

    @ViewBuilder
    private func quickActionsRow(_ wallet: BaseWallet) -> some View {
        let canReceive = wallet.moneroWallet != nil || wallet.zcashWallet != nil
        let zcash = wallet.zcashWallet
        let transparentBalance = wallet.accounts.first(where: { $0.index == Int(wallet.activeAccountIndex) })?.transparent
        let canShield = zcash != nil && wallet.capabilities.supportsShielding && (transparentBalance?.isZero == false)

        VStack(spacing: 6) {
            HStack(spacing: 10) {
                quickActionCell(label: "Send", icon: "arrow.up.right", enabled: wallet.capabilities.canSend) {
                    if wallet.isWatchOnly {
                        showingWatchOnlySendAlert = true
                    } else if wallet.zcashWallet != nil {
                        showingSendZEC = true
                    } else {
                        showingSendXMR = true
                    }
                }
                quickActionCell(label: "Receive", icon: "arrow.down.left", enabled: canReceive) {
                    if wallet.zcashWallet != nil {
                        showingReceiveZEC = true
                    } else {
                        showingReceiveXMR = true
                    }
                }
                if canShield, let zcash, let transparentBalance {
                    quickActionCell(
                        label: zcash.isShielding ? "Shielding…" : "Shield",
                        icon: "shield.lefthalf.filled",
                        enabled: !zcash.isShielding
                    ) {
                        showingShieldConfirm = true
                    }
                    .alert("Shield funds?", isPresented: $showingShieldConfirm) {
                        Button("Cancel", role: .cancel) { }
                        Button("Shield") { runShield(zcash) }
                    } message: {
                        Text("Shielding moves your transparent balance of \(transparentBalance.formatted(style: .balance)) ZEC into your private balance. After that, the amount and your activity are no longer visible on the blockchain. A small network fee is deducted from the amount.")
                    }
                    .alert("Shield funds", isPresented: Binding(
                        get: { shieldResultMessage != nil },
                        set: { if !$0 { shieldResultMessage = nil } }
                    )) {
                        Button("OK", role: .cancel) { }
                    } message: {
                        Text(shieldResultMessage ?? "")
                    }
                }
            }

            // Transparent amount, shown under the Shield column only — kept out of the tile
            // itself so Shield stays the same size as Send/Receive.
            if canShield, let transparentBalance {
                HStack(spacing: 10) {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                    Text(balanceVisible ? "\(transparentBalance.formatted(style: .balance)) ZEC" : "••••")
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsTextTertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .alert("View-only wallet", isPresented: $showingWatchOnlySendAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Watch-only wallet, funds can be sent with offline signing only, coming in future versions.")
        }
    }

    private func runShield(_ zcash: ZECWallet) {
        Task {
            let result = await zcash.shieldFunds()
            switch result {
            case .success(let shielded):
                shieldResultMessage = shielded
                    ? "Your transparent balance is being shielded."
                    : "There was no transparent balance to shield."
            case .failure(let error):
                shieldResultMessage = error.userMessage
            }
        }
    }

    @ViewBuilder
    private func quickActionCell(label: String, icon: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(Color.dsJadeSoft)
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.dsAccentStrong)
                }
                .frame(width: 44, height: 44)

                Text(label)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsTextPrimary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Color.dsSurfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color.dsBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    // MARK: - Sync card

    @ViewBuilder
    private func syncCard(_ wallet: BaseWallet) -> some View {
        switch wallet.kind {
        case .monero(let moneroWallet):
            moneroSyncCard(moneroWallet)
        case .zcash:
            zcashSyncCard(wallet)
        }
    }

    @ViewBuilder
    private func moneroSyncCard(_ wallet: XMRWallet) -> some View {
        // walletError takes priority (initialization failure)
        if let error = wallet.walletError {
            syncCardContent(
                icon: "exclamationmark.triangle.fill",
                label: "Wallet error",
                detail: error.userMessage,
                fg: Color.syncConnecting,
                bg: Color.syncConnectingSoft,
                action: { wallet.restartSync() }
            )
        } else {
            switch wallet.walletState {
            case .connecting:
                syncCardContent(
                    icon: "cable.connector",
                    label: "Connecting",
                    detail: nil,
                    fg: Color.syncConnecting,
                    bg: Color.syncConnectingSoft
                )
            case .syncing(let progress, let remaining):
                let blockSuffix = remaining > 0 ? " · \(remaining) blocks remaining" : ""
                syncCardContent(
                    icon: "clock",
                    label: "Syncing",
                    detail: "\(progress)% synced\(blockSuffix)",
                    fg: Color.syncSyncing,
                    bg: Color.syncSyncingSoft
                )
            case .synced:
                syncCardContent(
                    icon: "checkmark.circle.fill",
                    label: "Synced",
                    detail: wallet.walletHeight > 0 ? "Last block \(wallet.walletHeight)" : nil,
                    fg: Color.dsAccentStrong,
                    bg: Color.dsJadeSoft
                )
            case .notSynced(let error):
                let detail = error == .notStarted ? nil : error.description
                syncCardContent(
                    icon: "shield.fill",
                    label: "Not synced",
                    detail: detail,
                    fg: Color.dsDanger,
                    bg: Color.dsDangerSoft,
                    action: { wallet.restartSync() },
                    nodeSettingsAction: (!nodeAutoSelect && error != .notStarted)
                        ? { showingNodeSettings = true }
                        : nil
                )
            case .idle:
                syncCardContent(
                    icon: "shield.fill",
                    label: "Idle",
                    detail: nil,
                    fg: Color.dsTextSecondary,
                    bg: Color.syncIdleSoft
                )
            }
        }
    }

    @ViewBuilder
    private func zcashSyncCard(_ wallet: BaseWallet) -> some View {
        if let error = wallet.walletError {
            syncCardContent(
                icon: "exclamationmark.triangle.fill",
                label: "Wallet error",
                detail: error.userMessage,
                fg: Color.syncConnecting,
                bg: Color.syncConnectingSoft,
                action: { wallet.restartSync() }
            )
        } else {
            switch wallet.syncStatus {
            case .idle:
                syncCardContent(
                    icon: "shield.fill",
                    label: "Idle",
                    detail: nil,
                    fg: Color.dsTextSecondary,
                    bg: Color.syncIdleSoft
                )
            case .connecting:
                syncCardContent(
                    icon: "cable.connector",
                    label: "Connecting",
                    detail: nil,
                    fg: Color.syncConnecting,
                    bg: Color.syncConnectingSoft
                )
            case .syncing(let progress, _):
                // No "blocks remaining" suffix here, unlike Monero's sync card — the Zcash
                // SDK derives it from `latestBlockHeight - fullyScannedHeight`, two values
                // that advance independently (one live, one batch-updated), so it can grow
                // even as `progress` correctly climbs. `progress` alone is the trustworthy one.
                syncCardContent(
                    icon: "clock",
                    label: "Syncing",
                    detail: "\(progress)% synced",
                    fg: Color.syncSyncing,
                    bg: Color.syncSyncingSoft
                )
            case .synced(let height):
                syncCardContent(
                    icon: "checkmark.circle.fill",
                    label: "Synced",
                    detail: height > 0 ? "Last block \(height)" : nil,
                    fg: Color.dsAccentStrong,
                    bg: Color.dsJadeSoft
                )
            case .error(let error):
                syncCardContent(
                    icon: "shield.fill",
                    label: "Not synced",
                    detail: error.userMessage,
                    fg: Color.dsDanger,
                    bg: Color.dsDangerSoft,
                    action: { wallet.restartSync() },
                    nodeSettingsAction: { showingZcashServerSettings = true }
                )
            }
        }
    }

    @ViewBuilder
    private func syncCardContent(icon: String, label: String, detail: String?, fg: Color, bg: Color, action: (() -> Void)? = nil, nodeSettingsAction: (() -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                    .foregroundStyle(fg)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.dsBodyMD)
                        .foregroundStyle(Color.dsTextPrimary)
                    if let detail {
                        Text(detail)
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsTextSecondary)
                    }
                }

                Spacer()

                if let action {
                    Button(action: action) {
                        Text("Restart")
                            .font(.dsCaption)
                            .foregroundStyle(fg)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(fg.opacity(0.15))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if let nodeSettingsAction {
                Button(action: nodeSettingsAction) {
                    HStack(spacing: 6) {
                        Image(systemName: "server.rack")
                        Text("Node Settings")
                    }
                    .font(.dsCaption)
                    .foregroundStyle(fg)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(fg.opacity(0.15))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(bg)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - Transaction section

    @ViewBuilder
    private func transactionSection(_ wallet: BaseWallet, price: Double) -> some View {
        let accountTx = wallet.transactions.filter { $0.account == Int(wallet.activeAccountIndex) }
        let isMonero = wallet.moneroWallet != nil

        if accountTx.isEmpty {
            // Empty state
            VStack(spacing: 8) {
                Image(systemName: "qrcode")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.dsTextTertiary)
                Text("No transactions yet")
                    .font(.dsBodyMD)
                    .foregroundStyle(Color.dsTextTertiary)
                Text("Receive \(wallet.coin.displayName) to get started")
                    .font(.dsBodySM)
                    .foregroundStyle(Color.dsTextTertiary.opacity(0.85))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
        } else {
            // Transaction list card
            VStack(spacing: 0) {
                ForEach(Array(accountTx.enumerated()), id: \.element.hash) { idx, tx in
                    VStack(spacing: 0) {
                        if isMonero {
                            Button { selectedTransactionHash = tx.hash } label: {
                                transactionRow(tx, price: price, coin: wallet.coin, showChevron: true)
                            }
                            .buttonStyle(.plain)
                        } else if wallet.zcashWallet != nil {
                            Button { selectedZcashTransaction = tx } label: {
                                transactionRow(tx, price: price, coin: wallet.coin, showChevron: true)
                            }
                            .buttonStyle(.plain)
                        } else {
                            transactionRow(tx, price: price, coin: wallet.coin, showChevron: false)
                        }

                        if idx < accountTx.count - 1 {
                            Divider()
                                .padding(.leading, 66)
                        }
                    }
                }
            }
            .background(Color.dsSurfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay(
                RoundedRectangle(cornerRadius: 22)
                    .stroke(Color.dsBorder, lineWidth: 1)
            )
        }
    }

    @ViewBuilder
    private func transactionRow(_ tx: WalletTransaction, price: Double, coin: Coin, showChevron: Bool) -> some View {
        if !balanceVisible {
            // Skeleton / privacy mode
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.dsSurface2)
                    .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.dsSurface2)
                        .frame(width: 90, height: 10)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.dsSurface2)
                        .frame(width: 60, height: 8)
                }

                Spacer()

                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.dsSurface2)
                    .frame(width: 56, height: 10)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        } else {
            let isIn = tx.type == .incoming
            let amount = CoinAmount(atomic: abs(tx.amount.atomic), coin: coin)
            let amountDisplay = amount.formatted(style: .balance)
            let usdAmount = amount.fiat(price: price)
            let sign = isIn ? "+" : "−"
            let dateLabel = txDateLabel(tx.timestamp)

            HStack(spacing: 12) {
                // Icon tile
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(tx.isFailed ? Color.dsTextTertiary.opacity(0.12) : isIn ? Color.dsJadeSoft : Color.dsDanger.opacity(0.12))
                    Image(systemName: isIn ? "arrow.down.left" : "arrow.up.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(tx.isFailed ? Color.dsTextTertiary : isIn ? Color.dsAccentStrong : Color.dsDanger)
                }
                .frame(width: 38, height: 38)

                // Left text
                VStack(alignment: .leading, spacing: 2) {
                    Text((tx.isShielding ? "Shielding" : isIn ? "Received" : "Sent") + (tx.isFailed ? " (Failed)" : tx.isPending ? " (Pending)" : ""))
                        .font(.dsBodyMD)
                        .foregroundStyle(Color.dsTextPrimary)
                    Text(dateLabel)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsTextTertiary)
                }

                Spacer()

                // Right amount
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(sign)\(amountDisplay)")
                        .font(.dsBodyMD.monospacedDigit())
                        .foregroundStyle(isIn ? Color.dsAccentStrong : Color.dsTextPrimary)
                    if price > 0 {
                        Text(String(format: "$%.2f", usdAmount))
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsTextTertiary)
                    }
                }

                if showChevron {
                    Image(systemName: "chevron.right")
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsTextTertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
    }

    // MARK: - Helpers

    private func txDateLabel(_ timestamp: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let time = timeFormatter.string(from: date)
        if Calendar.current.isDateInToday(date) {
            return "Today · \(time)"
        } else if Calendar.current.isDateInYesterday(date) {
            return "Yesterday · \(time)"
        } else {
            return shortDateFormatter.string(from: date) + " · " + time
        }
    }

    // MARK: - Mac view (preserved for reference)

    var macView: some View {
        HStack(spacing: 0) {
            VStack {
                HStack {
                    Spacer()
                    Text("New Wallet")
                        .onTapGesture { showingTitleAlert = true }
                        .alert("Enter Wallet Title", isPresented: $showingTitleAlert) {
                            TextField("Wallet Title", text: $titleInput)
                            Button("OK") {}
                                .disabled(titleInput.isEmpty)
                            Button("Cancel") {}
                        }
                    Spacer()
                }
                Divider()
                List {
                    ForEach(walletManager.wallets) { wallet in
                        Text(wallet.title)
                    }
                }
                Spacer()
            }
            .background(.white)
            .frame(minWidth: 100, maxWidth: 100, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)

            HStack {
                Spacer()
                VStack {
                    Spacer()
                    Text("Wallet Details here")
                    Spacer()
                }
                Spacer()
            }
        }
    }
}

// MARK: - Onboarding

private struct OnboardingView: View {
    let onCreateWallet: () -> Void
    let onImportWallet: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    // Decoration circles: left (green600) → right, leftmost on top
    // Dark ramp: green-600 → #2E3324 per design handoff
    private var decorationColors: [Color] {
        colorScheme == .dark
        ? [
            .green600,
            Color(red: 89/255, green: 100/255, blue: 42/255),   // #59642A
            Color(red: 69/255, green: 78/255, blue: 40/255),    // #454E28
            Color(red: 56/255, green: 63/255, blue: 38/255),    // #383F26
            Color(red: 46/255, green: 51/255, blue: 36/255)     // #2E3324
          ]
        : [
            .green600,
            Color(red: 138/255, green: 154/255, blue: 107/255), // #8A9A6B
            Color(red: 174/255, green: 181/255, blue: 150/255), // #AEB596
            Color(red: 199/255, green: 202/255, blue: 180/255), // #C7CAB4
            .green200
          ]
    }

    var body: some View {
        ZStack {
            Color.dsBackground.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                // Decoration zone: 5 circles (88pt each, 52pt step), right-aligned
                Spacer()
                HStack {
                    ZStack(alignment: .leading) {
                        // Draw rightmost first so leftmost (green600) renders on top
                        ForEach((0..<5).reversed(), id: \.self) { i in
                            Circle()
                                .fill(decorationColors[i])
                                .frame(width: 88, height: 88)
                                .offset(x: CGFloat(i) * 52)
                        }
                    }
                    .frame(width: 296, height: 88)
                }
                .padding(.top, 4)
                .padding(.bottom, 32)

                Spacer()

                Text("Private money,")
                    .font(.dsDisplayLG)
                    .foregroundColor(.dsTextPrimary)
                    .kerning(-0.3)

                Text("made simple.")
                    .font(.dsDisplayLG)
                    .foregroundColor(.dsAccentStrong)
                    .kerning(-0.3)
                    .padding(.top, 2)

                Text("A non-custodial Monero wallet built for people who'd rather not explain themselves.")
                    .font(.dsBodyLG)
                    .foregroundColor(.dsTextSecondary)
                    .lineSpacing(4)
                    .frame(maxWidth: 320, alignment: .leading)
                    .padding(.top, 16)

                Spacer()

                VStack(spacing: 12) {
                    Button("Create a new wallet", action: onCreateWallet)
                        .buttonStyle(.dsPrimary)

                    Button("Restore wallet", action: onImportWallet)
                        .buttonStyle(.dsSecondary)

                    Text("No sign-ups. No KYC. Your keys, your XMR.")
                        .font(.dsCaption)
                        .foregroundColor(.dsTextTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 14)
                }
                .padding(.bottom, 20)
            }
            .padding(.horizontal, 24)
        }
    }
}

// MARK: - Wallet removed banner

private struct WalletRemovedNotice: Equatable {
    let id = UUID()
    let removedTitle: String
    /// Title of the wallet that became active after removal; nil when no wallets are left.
    let nowShowingTitle: String?
}

private struct WalletRemovedBanner: View {
    let notice: WalletRemovedNotice
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Color.dsAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text("“\(notice.removedTitle)” removed")
                    .font(.dsBodyMD)
                    .foregroundStyle(Color.dsTextPrimary)
                if let nowShowing = notice.nowShowingTitle {
                    Text("Now showing “\(nowShowing)”")
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsTextSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.dsSurfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.dsBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismiss)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Scroll edge effect

private extension View {
    /// Hides the system scroll edge effect at the top of a scroll view (iOS 26+), which
    /// otherwise renders as a hairline under the status bar once content scrolls beneath it.
    @ViewBuilder
    func hideTopScrollEdgeEffect() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }
}

// MARK: - TransactionType description

extension TransactionType {
    var description: String {
        switch self {
        case .incoming: return "Incoming"
        case .outgoing: return "Outgoing"
        }
    }
}
