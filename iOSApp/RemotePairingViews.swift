import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PairingView: View {
    let store: RemoteStore
    @State private var address = ""
    @State private var code = ""
    @State private var showScanner = false
    @State private var showManual = false
    @State private var showComputers = false
    @State private var bonjour = RemoteBonjourBrowser()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var focusedField: PairingField?

    var body: some View {
        NavigationStack {
            ZStack {
                RemoteBackdrop(accentGlow: RemoteInstrument.beacon)
                ScrollView {
                    let wide = (horizontalSizeClass == .regular || verticalSizeClass == .compact)
                        && !dynamicTypeSize.isAccessibilitySize
                    let layout = wide
                        ? AnyLayout(HStackLayout(alignment: .top, spacing: 28))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
                    VStack(spacing: 22) {
                        layout {
                            PairingHero()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            PairingActions(address: $address, code: $code, showManual: $showManual,
                                focusedField: $focusedField,
                                savedAddress: store.savedMacAddress,
                                requiresPairing: store.requiresPairing,
                                isConnecting: store.isConnecting,
                                discoveredMacs: bonjour.discovered,
                                onScan: { showScanner = true },
                                onSelectDiscovered: { mac in
                                    address = mac.pairingAddress
                                    showManual = true
                                    focusedField = .code
                                },
                                onReconnect: {
                                    if store.requiresPairing {
                                        address = store.savedMacAddress ?? address
                                        showManual = true
                                        focusedField = .code
                                    } else {
                                        Task { await store.connectSaved() }
                                    }
                                },
                                onForget: { store.forgetSavedMac() },
                                onConnect: { Task { await store.connect(address: address, code: code) } })
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        PairingAssurances()
                        RemoteAppVersionFooter(
                            version: RemoteAppVersion.current.version,
                            build: RemoteAppVersion.current.build)
                    }
                    .frame(maxWidth: wide ? 900 : 560)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    RemoteWordmark(isLive: !bonjour.discovered.isEmpty)
                }.vampUtilityAction()
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if store.pairedComputers.count > 1 {
                        Button { showComputers = true } label: {
                            Image(systemName: "desktopcomputer.and.macbook")
                        }
                        .accessibilityLabel("Choose a Vamp Assistant computer")
                    }
                    AppearanceMenuButton()
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .remoteNavigationChrome()
            .alert(store.errorTitle, isPresented: errorBinding) { Button("OK") { store.errorMessage = nil } }
                message: { Text(store.errorMessage ?? "Unknown error") }
            .sheet(isPresented: $showScanner) {
                QRScannerSheet(onScan: { value in
                    address = value; showScanner = false
                    Task { await store.connect(address: value, code: "") }
                }, onCancel: { showScanner = false })
            }
            .sheet(isPresented: $showComputers) { ComputerSwitcherSheet(store: store) }
            .keyboardDismissToolbar()
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
#if DEBUG
                if ProcessInfo.processInfo.environment["VAMP_REMOTE_TEST_SCREEN"] == nil {
                    bonjour.start()
                }
#else
                bonjour.start()
#endif
                guard store.requiresPairing else { return }
                address = store.savedMacAddress ?? address
                showManual = true
            }
            .onDisappear {
                bonjour.stop()
            }
        }
    }
    private var errorBinding: Binding<Bool> { Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } }) }
}

struct PairingHero: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PairingDeviceIllustration()
            VStack(alignment: .leading, spacing: 10) {
                Text("Your Mac, within reach.")
                    .font(.system(.largeTitle, design: .default).weight(.bold))
                    .tracking(-0.9)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("Continue your conversations, steer agents, approve changes, and control your Mac from this device.")
                    .font(.subheadline)
                    .foregroundStyle(RemoteInstrument.secondaryInk)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                PairingSetupStep(number: "01", title: "Open Remote Sessions", detail: "In Vamp Assistant or Companion on your Mac.")
                PairingSetupStep(number: "02", title: "Scan the pairing code", detail: "Pairs privately over Wi-Fi or Tailscale.")
            }
        }
        .foregroundStyle(RemoteInstrument.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Always-live Nothing × TE hardware pairing stage: gentle floating depth + living dotted signal link.
private struct PairingDeviceIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var settled = false

    private var animates: Bool { !reduceMotion && scenePhase == .active }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animates)) { timeline in
            let t = animates ? timeline.date.timeIntervalSinceReferenceDate : 0
            let macFloat = animates ? CGFloat(sin(t * 1.35) * 2.6) : 0
            let phoneFloat = animates ? CGFloat(sin(t * 1.35 + 1.4) * 3.0) : 0

            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(RemoteInstrument.panel)
                    .overlay {
                        VampDotMatrixPattern(spacing: 12, dotSize: 1.1, opacity: 0.05)
                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(RemoteInstrument.seam.opacity(0.65), lineWidth: 0.75)
                    }
                    .shadow(color: RemoteInstrument.ambientShadow, radius: 16, y: 8)

                // Living dotted signal bridge between Mac and iPhone
                HStack(spacing: 5) {
                    ForEach(0..<4, id: \.self) { index in
                        let wave = animates ? (sin(t * 3.8 - Double(index) * 0.78) + 1) * 0.5 : 0.65
                        Circle()
                            .fill(index == 1 ? RemoteInstrument.beacon : RemoteInstrument.ink)
                            .frame(width: 3.5, height: 3.5)
                            .opacity(0.2 + 0.78 * wave)
                            .scaleEffect(0.85 + 0.3 * wave)
                    }
                }
                .offset(x: 34, y: 6)

                PairingMonitor()
                    .rotationEffect(.degrees(settled ? -3.0 : -6.0))
                    .offset(x: -58, y: (settled ? -2 : 4) + macFloat)

                PairingPocket()
                    .rotationEffect(.degrees(settled ? 5.0 : 9.0))
                    .offset(x: settled ? 96 : 108, y: 10 + phoneFloat)
            }
            .frame(height: 176)
            .frame(maxWidth: .infinity)
        }
        .onAppear { settled = true }
        .animation(reduceMotion ? nil : .spring(response: 0.65, dampingFraction: 0.84), value: settled)
        .accessibilityHidden(true)
    }
}

private struct PairingMonitor: View {
    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(RemoteInstrument.pearl)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(RemoteInstrument.console)
                    .padding(5)
                RemoteBeaconMark(ink: Color(red: 0.96, green: 0.96, blue: 0.97), size: 64, isActive: false, ambientHalo: true)
            }
            .frame(width: 164, height: 108)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(RemoteInstrument.housingRim.opacity(0.65), lineWidth: 0.75)
            }
            Capsule()
                .fill(RemoteInstrument.seam)
                .frame(width: 44, height: 4)
        }
        .shadow(color: .black.opacity(0.24), radius: 14, y: 8)
    }
}

private struct PairingPocket: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.08, green: 0.085, blue: 0.10))
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(RemoteInstrument.console)
                .padding(3.5)
            VStack(spacing: 12) {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 22, height: 4)
                RemoteBeaconMark(ink: .white, size: 34, ambientHalo: true)
                Image(systemName: "link")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(RemoteInstrument.beaconFill, in: Circle())
                    .shadow(color: RemoteInstrument.beaconFill.opacity(0.45), radius: 5, y: 2)
            }
        }
        .frame(width: 78, height: 132)
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.28), radius: 14, y: 8)
    }
}

private struct PairingSetupStep: View {
    let number: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption2.monospaced().weight(.bold))
                .foregroundStyle(BeetTheme.accentBright)
                .frame(width: 30, height: 30)
                .background(RemoteInstrument.recess, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(RemoteInstrument.seam.opacity(0.65), lineWidth: 0.75)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(RemoteInstrument.secondaryInk)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct PairingActions: View {
    @Environment(\.remoteAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var address: String
    @Binding var code: String
    @Binding var showManual: Bool
    var focusedField: FocusState<PairingField?>.Binding
    let savedAddress: String?
    let requiresPairing: Bool
    let isConnecting: Bool
    var discoveredMacs: [DiscoveredVampMac] = []
    let onScan: () -> Void
    var onSelectDiscovered: (DiscoveredVampMac) -> Void = { _ in }
    let onReconnect: () -> Void
    let onForget: () -> Void
    let onConnect: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            if let savedAddress {
                SavedMacReconnectCard(
                    address: savedAddress,
                    requiresPairing: requiresPairing,
                    isConnecting: isConnecting,
                    onReconnect: onReconnect,
                    onForget: onForget
                )
                HStack(spacing: 10) {
                    Capsule().fill(RemoteInstrument.seam.opacity(0.6)).frame(height: 0.75)
                    Text("or pair another Mac")
                        .font(.caption2.monospaced())
                        .foregroundStyle(RemoteInstrument.secondaryInk)
                    Capsule().fill(RemoteInstrument.seam.opacity(0.6)).frame(height: 0.75)
                }
                .padding(.vertical, 2)
            }

            VStack(alignment: .leading, spacing: 12) {
                VampMicroLabel(title: "Connect your Mac")
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onScan()
                } label: {
                    HStack(spacing: 13) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.title2.weight(.medium))
                            .frame(width: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Scan pairing code").font(.headline)
                            Text("Use the QR code shown on your Mac")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.82))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold))
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 4)
                }
                .buttonStyle(RemotePrimaryButtonStyle())
            }

            if !discoveredMacs.isEmpty {
                NearbyMacsCard(macs: discoveredMacs, onSelect: onSelectDiscovered)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            DisclosureGroup(isExpanded: $showManual) {
                VStack(spacing: 12) {
                    RemoteField(title: "Mac address", placeholder: "http://192.168.1.x:9575", text: $address, field: .address, focusedField: focusedField)
                        .submitLabel(.next)
                        .onSubmit { focusedField.wrappedValue = .code }
                    RemoteField(title: "Pairing code", placeholder: "Six-digit code", text: $code, field: .code, focusedField: focusedField)
                        .submitLabel(.go)
                        .onSubmit { if !address.isEmpty && !code.isEmpty { onConnect() } }
                    Button(action: onConnect) {
                        HStack {
                            if isConnecting { ProgressView().tint(.white) }
                            Label(isConnecting ? "Connecting…" : "Connect to Mac", systemImage: "link")
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(RemotePrimaryButtonStyle())
                    .disabled(address.isEmpty || code.count != 6 || isConnecting)
                }
                .padding(.top, 12)
            } label: {
                Label("Enter connection manually", systemImage: "keyboard")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RemoteInstrument.secondaryInk)
                    .frame(minHeight: 44)
            }
            .tint(RemoteInstrument.secondaryInk)

            Button { TailscaleLauncher.open() } label: {
                Label("Open Tailscale", systemImage: "network")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(RemoteSecondaryButtonStyle())
            .accessibilityHint("Opens the Tailscale app, or its App Store page if it is not installed.")
        }
        .padding(RemoteInstrument.Space.page)
        .remoteFaceplate(radius: 20)
        .animation(reduceMotion ? nil : RemoteInstrument.motion, value: showManual)
        .animation(reduceMotion ? nil : RemoteInstrument.motion, value: discoveredMacs)
        .foregroundStyle(RemoteInstrument.ink)
    }
}

private struct NearbyMacsCard: View {
    @Environment(\.remoteAppearance) private var appearance
    let macs: [DiscoveredVampMac]
    let onSelect: (DiscoveredVampMac) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                RemoteSignal(color: RemoteInstrument.green, isActive: true)
                Text("NEARBY MACS")
                    .font(.caption2.monospaced().weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(RemoteInstrument.secondaryInk)
                Spacer()
                Text("Tap to fill")
                    .font(.caption2)
                    .foregroundStyle(RemoteInstrument.secondaryInk)
            }
            VStack(spacing: 7) {
                ForEach(macs) { mac in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSelect(mac)
                    } label: {
                        HStack(spacing: 11) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(RemoteInstrument.recess)
                                    .frame(width: 36, height: 36)
                                Image(systemName: "desktopcomputer")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(BeetTheme.accentBright)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(mac.name)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    if mac.isTLS {
                                        Label("TLS 1.3", systemImage: "lock.fill")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(RemoteInstrument.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(RemoteInstrument.green.opacity(0.14), in: Capsule())
                                    }
                                }
                                Text("\(mac.host):\(mac.port)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(RemoteInstrument.secondaryInk)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(RemoteInstrument.secondaryInk)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .frame(minHeight: 48)
                        .background(RemoteInstrument.recess.opacity(0.55), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(RemoteInstrument.seam.opacity(0.65), lineWidth: 0.75)
                        }
                    }
                    .buttonStyle(VampScalePressStyle(scale: 0.98))
                    .accessibilityLabel("\(mac.name), \(mac.isTLS ? "TLS 1.3 pinned, " : "")\(mac.host) port \(mac.port)")
                    .accessibilityHint("Fills in this Mac's address so you can enter the six-digit pairing code.")
                }
            }
        }
        .padding(.top, 2)
    }
}

struct SavedMacReconnectCard: View {
    @Environment(\.remoteAppearance) private var appearance
    let address: String
    let requiresPairing: Bool
    let isConnecting: Bool
    let onReconnect: () -> Void
    let onForget: () -> Void
    @State private var showForget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(RemoteInstrument.recess)
                        .frame(width: 40, height: 40)
                    Image(systemName: "desktopcomputer")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(BeetTheme.accentBright)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(requiresPairing ? "Pair this Mac again" : "Your paired Mac")
                        .font(.subheadline.weight(.semibold))
                    Text(address)
                        .font(.caption.monospaced())
                        .foregroundStyle(RemoteInstrument.secondaryInk)
                        .lineLimit(1)
                }
                Spacer()
                Menu {
                    Button("Forget this Mac", systemImage: "trash", role: .destructive) { showForget = true }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 36, height: 36).hitTarget()
                }
                .foregroundStyle(RemoteInstrument.secondaryInk)
                .accessibilityLabel("Paired Mac options")
            }
            Button(action: onReconnect) {
                HStack(spacing: 8) {
                    if isConnecting { ProgressView().tint(.white).controlSize(.small) }
                    Label(
                        isConnecting ? "Looking for your Mac…" : (requiresPairing ? "Enter new pairing code" : "Connect again"),
                        systemImage: requiresPairing ? "key.fill" : "bolt.horizontal.circle.fill")
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(RemotePrimaryButtonStyle())
            .disabled(isConnecting)
        }
        .padding(14)
        .background(RemoteInstrument.recess.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(RemoteInstrument.seam.opacity(0.65), lineWidth: 0.75)
        }
        .confirmationDialog(
            "Forget this Mac?",
            isPresented: $showForget,
            titleVisibility: .visible) {
                Button("Forget this Mac", role: .destructive, action: onForget)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The saved address and access token are deleted. You will need the pairing code from your Mac to connect again.")
            }
    }
}

enum PairingField: Hashable {
    case address, code
}

struct RemoteField: View {
    @Environment(\.remoteAppearance) private var appearance
    let title: String, placeholder: String
    @Binding var text: String
    let field: PairingField
    var focusedField: FocusState<PairingField?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(RemoteInstrument.secondaryInk)
            TextField(placeholder, text: $text,
                      prompt: Text(placeholder).foregroundStyle(RemoteInstrument.secondaryInk))
                .textContentType(field == .code ? .oneTimeCode : .URL)
                .keyboardType(field == .code ? .numberPad : .URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused(focusedField, equals: field)
                .accessibilityLabel(title)
                .onChange(of: text) { _, value in
                    guard field == .code else { return }
                    let digits = String(value.filter(\.isNumber).prefix(6))
                    if digits != text { text = digits }
                    if digits.count == 6 { focusedField.wrappedValue = nil }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .remoteRecess(focused: focusedField.wrappedValue == field, radius: 12)
        }
    }
}

struct PairingAssurances: View {
    var body: some View {
        Label("A direct, private connection over your local network or Tailscale.", systemImage: "lock.shield")
            .font(.footnote)
            .foregroundStyle(RemoteInstrument.secondaryInk)
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .accessibilityElement(children: .combine)
    }
}

private enum TailscaleLauncher {
    @MainActor static func open() {
        let app = UIApplication.shared
        if let url = URL(string: "tailscale://"), app.canOpenURL(url) { app.open(url) }
        else if let url = URL(string: "https://apps.apple.com/app/tailscale/id1470499037") { app.open(url) }
    }
}

struct RemotePrimaryButtonStyle: ButtonStyle {
    var alignment: Alignment = .center
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 46, alignment: alignment)
            .foregroundStyle(RemoteInstrument.signalInk)
            .modifier(RemoteKeySurface(isPressed: configuration.isPressed, prominent: true, radius: 12))
    }
}

struct RemoteSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .foregroundStyle(configuration.role == .destructive ? RemoteInstrument.danger : RemoteInstrument.ink)
            .modifier(RemoteKeySurface(isPressed: configuration.isPressed, radius: 12))
    }
}

struct ComputerSwitcherSheet: View {
    let store: RemoteStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.remoteAppearance) private var appearance
    @State private var showPairing = false
    @State private var showDiagnostics = false

    var body: some View {
        NavigationStack {
            ZStack {
                RemoteBackdrop()
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ComputerSwitcherIntro()
                        Button { showDiagnostics = true } label: {
                            Label("Connection details", systemImage: "network")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(RemoteSecondaryButtonStyle())

                        VStack(spacing: 0) {
                            ForEach(store.pairedComputers) { computer in
                                ComputerChoiceCard(
                                    computer: computer,
                                    isActive: computer.id == store.activeComputerID,
                                    isConnected: computer.id == store.activeComputerID && store.isConnected,
                                    isLast: computer.id == store.pairedComputers.last?.id,
                                    onSelect: {
                                        Task {
                                            await store.switchComputer(to: computer.id)
                                            if store.isConnected { dismiss() }
                                        }
                                    },
                                    onRemove: { store.removeComputer(computer.id) })
                            }
                        }
                        .remoteFaceplate(radius: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                        Button { showPairing = true } label: {
                            Label("Pair another computer", systemImage: "plus")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .buttonStyle(RemotePrimaryButtonStyle())
                    }
                    .padding(18)
                }
            }
            .navigationTitle("Your computers")
            .navigationBarTitleDisplayMode(.inline)
            .remoteNavigationChrome()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }.vampUtilityAction()
            }
            .sheet(isPresented: $showDiagnostics) { RemoteDiagnosticsView(store: store) }
            .sheet(isPresented: $showPairing) { PairAnotherMacSheet(store: store) }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct PairAnotherMacSheet: View {
    let store: RemoteStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.remoteAppearance) private var appearance
    @State private var address = ""
    @State private var code = ""
    @State private var showScanner = false
    @State private var showManual = true
    @FocusState private var focusedField: PairingField?

    var body: some View {
        NavigationStack {
            ZStack {
                RemoteBackdrop()
                ScrollView {
                    VStack(spacing: 16) {
                        Text("Scan the QR on your Mac, or enter its LAN or Tailscale address and pairing code.")
                            .font(.subheadline)
                            .foregroundStyle(RemoteInstrument.secondaryInk)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        PairingActions(
                            address: $address,
                            code: $code,
                            showManual: $showManual,
                            focusedField: $focusedField,
                            savedAddress: nil,
                            requiresPairing: false,
                            isConnecting: store.isConnecting,
                            onScan: { showScanner = true },
                            onReconnect: {},
                            onForget: {},
                            onConnect: {
                                Task {
                                    if await store.connect(address: address, code: code) { dismiss() }
                                }
                            })
                    }
                    .padding(18)
                }
            }
            .navigationTitle("Pair another Mac")
            .navigationBarTitleDisplayMode(.inline)
            .remoteNavigationChrome()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }.vampUtilityAction()
            }
            .sheet(isPresented: $showScanner) {
                QRScannerSheet(onScan: { value in
                    address = value
                    showScanner = false
                    Task {
                        if await store.connect(address: value, code: "") { dismiss() }
                    }
                }, onCancel: { showScanner = false })
            }
            .keyboardDismissToolbar()
            .scrollDismissesKeyboard(.interactively)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct RemoteReconnectBanner: View {
    let store: RemoteStore

    var body: some View {
        Button {
            Task { await store.connectSaved() }
        } label: {
            RemoteNoticeLabel(title: store.isConnecting ? "Reconnecting to Mac" : "Mac unreachable",
                detail: store.connectionSubtitle, actionTitle: store.isConnecting ? "Connecting…" : "Retry",
                symbol: "wifi.exclamationmark", isWorking: store.isConnecting)
        }
        .buttonStyle(VampScalePressStyle(scale: 0.985))
        .disabled(store.isConnecting)
        .accessibilityLabel(store.isConnecting ? "Reconnecting to Mac" : "Mac unreachable. Retry connection.")
    }
}

struct ComputerSwitcherIntro: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "desktopcomputer.and.macbook")
                .font(.title3.weight(.semibold))
                .foregroundStyle(BeetTheme.accentBright)
                .frame(width: 46, height: 46)
                .background(RemoteInstrument.recess, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(RemoteInstrument.seam.opacity(0.65), lineWidth: 0.75)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text("One remote, every Mac")
                    .font(.headline)
                Text("Switch computers without pairing again.")
                    .font(.subheadline)
                    .foregroundStyle(RemoteInstrument.secondaryInk)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 2)
    }
}

struct ComputerChoiceCard: View {
    let computer: PairedBeetCodeComputer
    let isActive: Bool
    let isConnected: Bool
    var isLast: Bool = false
    let onSelect: () -> Void
    let onRemove: () -> Void
    @State private var showRemove = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onSelect) {
                HStack(spacing: 13) {
                    Image(systemName: "macmini")
                        .accessibilityHidden(true)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isActive ? Color.white : BeetTheme.accentBright)
                        .frame(width: 40, height: 40)
                        .background(isActive ? BeetTheme.accent : RemoteInstrument.recess,
                                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(computer.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(computer.baseURL.host ?? computer.baseURL.absoluteString)
                            .font(.caption.monospaced())
                            .foregroundStyle(RemoteInstrument.secondaryInk)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if isConnected {
                        RemoteSignal(color: RemoteInstrument.green, isActive: true)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(RemoteInstrument.secondaryInk)
                            .accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(RemotePressButtonStyle())

            Menu {
                Button("Remove computer", systemImage: "trash", role: .destructive) { showRemove = true }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 44, height: 44)
            }
            .foregroundStyle(RemoteInstrument.secondaryInk)
            .accessibilityLabel("Options for \(computer.name)")
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 12)
        .background(isActive ? RemoteInstrument.recess.opacity(0.5) : Color.clear)
        .overlay(alignment: .bottom) { if !isLast { VampHairline().padding(.horizontal, 12) } }
        .confirmationDialog(
            "Remove \(computer.name)?",
            isPresented: $showRemove,
            titleVisibility: .visible) {
                Button("Remove computer", role: .destructive, action: onRemove)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its saved access token is deleted. You will need the pairing code from that Mac to add it again.")
            }
    }
}
