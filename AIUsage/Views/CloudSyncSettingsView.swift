import AppKit
import SwiftUI

struct CloudSyncSettingsView: View {
    @Environment(\.appLanguage) private var appLanguage
    let sync: CloudSyncController
    @Binding var isExpanded: Bool

    @State private var registering = false
    @State private var account = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var serviceAddress: String?
    @State private var deviceName = Host.current().localizedName ?? "Mac"
    @State private var role = CloudSyncRole.hybrid
    @State private var advanced = false

    var body: some View {
        let _ = appLanguage
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                if let connection = sync.connection {
                    connected(connection)
                } else {
                    accountForm
                }
                if let error = sync.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(UsagePalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 8)
            .controlSize(.small)
        } label: {
            Label(L10n.tr("Cloud Sync"), systemImage: "arrow.trianglehead.clockwise.icloud")
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }

    private var accountForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L10n.tr("Cloud sync account"), selection: $registering) {
                Text(L10n.tr("Sign In")).tag(false)
                Text(L10n.tr("Create Account")).tag(true)
            }
            .pickerStyle(.segmented)

            HStack {
                TextField(L10n.tr("Account name"), text: $account)
                    .textContentType(.username)
                SecureField(L10n.tr("Password"), text: $password)
                    .textContentType(registering ? .newPassword : .password)
            }
            if registering {
                SecureField(L10n.tr("Confirm password"), text: $confirmation)
                    .textContentType(.newPassword)
                Text(L10n.tr("Choose an account name and a password of at least 12 characters."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                if sync.isAuthenticating { ProgressView().controlSize(.mini) }
                Spacer()
                Button(
                    L10n.tr(registering ? "Create Account and Enable Sync" : "Sign In and Enable Sync"),
                    action: submit
                )
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
            }

            DisclosureGroup(L10n.tr("Advanced"), isExpanded: $advanced) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(L10n.tr("Sync service address"), text: Binding(
                        get: { serviceAddress ?? sync.serviceAddress },
                        set: { serviceAddress = $0 }
                    ))
                    HStack {
                        TextField(L10n.tr("Device name"), text: $deviceName)
                        Picker(L10n.tr("Device role"), selection: $role) {
                            ForEach(CloudSyncRole.allCases) { role in Text(role.title).tag(role) }
                        }
                    }
                }
                .padding(.top, 6)
            }

            Text(L10n.tr("Only quota readings and status are synced. Agent credentials stay on this Mac."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(sync.isAuthenticating)
        .onChange(of: registering) { _, _ in confirmation = "" }
    }

    private var canSubmit: Bool {
        !sync.isAuthenticating && !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !password.isEmpty && (!registering || password == confirmation)
    }

    private func submit() {
        guard canSubmit else { return }
        let enteredPassword = password
        let creatingAccount = registering
        Task {
            await sync.authenticate(
                server: serviceAddress ?? sync.serviceAddress, account: account, password: enteredPassword,
                role: role, name: deviceName, registering: creatingAccount
            )
            if sync.connection != nil {
                password = ""
                confirmation = ""
                registering = false
            }
        }
    }

    private func connected(_ connection: CloudSyncConnection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(connection.account)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(connection.role.title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let lastSyncAt = sync.lastSyncAt {
                HStack(spacing: 4) {
                    Text(L10n.tr("Last sync"))
                    Text(lastSyncAt, style: .relative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            HStack {
                Toggle(L10n.tr("Mac notifications"), isOn: Binding(
                    get: { sync.nativeNotifications },
                    set: { enabled in Task { await sync.setNativeNotifications(enabled) } }
                ))
                Spacer()
                Button(L10n.tr("Sync now"), action: sync.requestSync)
                    .disabled(sync.isSyncing || sync.isSigningOut)
                Button(L10n.tr("Sign Out")) { Task { await sync.signOut() } }
                    .disabled(sync.isSigningOut)
            }
        }
    }
}
