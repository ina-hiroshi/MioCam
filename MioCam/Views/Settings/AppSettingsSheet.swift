//
//  AppSettingsSheet.swift
//  MioCam
//
//  アプリ設定シート（ユーザー名）
//

import SwiftUI

/// アプリ設定シート
struct AppSettingsSheet: View {
    @EnvironmentObject var authService: AuthenticationService
    @EnvironmentObject var subscriptionService: SubscriptionService
    @EnvironmentObject var consentService: ConsentService
    @EnvironmentObject var onboardingReplayPresenter: OnboardingReplayPresenter
    @Environment(\.dismiss) private var dismiss

    @State private var displayNameInput: String = ""
    @State private var isSavingDisplayName = false
    @State private var displayNameError: String?
    @State private var showDeleteAccountConfirmation = false
    @State private var showDeleteAccountReauth = false

    var body: some View {
        NavigationStack {
            Form {
                // ユーザー名
                Section(header: Text(String(localized: "user_name"))) {
                    TextField(String(localized: "display_name_placeholder"), text: $displayNameInput)
                        .frame(minHeight: 44)
                        .textContentType(.username)
                        .autocapitalization(.words)
                        .disabled(isSavingDisplayName)

                    if let error = displayNameError {
                        Text(error)
                            .font(.caption)
                            .foregroundColor(.mioError)
                    }

                    Button {
                        saveDisplayName()
                    } label: {
                        HStack {
                            Spacer()
                            if isSavingDisplayName {
                                ProgressView()
                                    .scaleEffect(0.8)
                            } else {
                                Text(String(localized: "save"))
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                        .frame(minHeight: 44)
                    }
                    .disabled(displayNameInput.isEmpty || isSavingDisplayName)
                }
                .listRowBackground(Color.mioSecondaryBg)

                // アカウント削除
                Section {
                    Button(role: .destructive) {
                        showDeleteAccountConfirmation = true
                    } label: {
                        Text("delete_account")
                            .foregroundStyle(Color.mioError)
                            .frame(minHeight: 44)
                    }
                }
                .listRowBackground(Color.mioSecondaryBg)

                if consentService.isPrivacyOptionsRequired {
                    Section(header: Text(String(localized: "ad_privacy_section_title"))) {
                        Button {
                            Task {
                                try? await consentService.presentPrivacyOptionsForm()
                            }
                        } label: {
                            Text("ad_privacy_options").frame(minHeight: 44)
                        }
                    }
                    .listRowBackground(Color.mioSecondaryBg)
                }

                Section {
                    Button {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            onboardingReplayPresenter.startReplay()
                        }
                    } label: {
                        Text("onboarding_show_again").frame(minHeight: 44)
                    }
                } footer: {
                    Text(String(localized: "onboarding_show_again_footer"))
                }
                .listRowBackground(Color.mioSecondaryBg)
            }
            .scrollContentBackground(.hidden)
            .background(Color.mioPrimary.ignoresSafeArea())
            .navigationTitle(String(localized: "settings_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                displayNameInput = authService.displayName ?? ""
            }
            .onChange(of: authService.displayName) { newValue in
                displayNameInput = newValue ?? ""
            }
            .confirmationDialog(String(localized: "delete_account"), isPresented: $showDeleteAccountConfirmation, titleVisibility: .visible) {
                Button(String(localized: "cancel"), role: .cancel) {}
                Button(String(localized: "delete_confirm"), role: .destructive) {
                    showDeleteAccountReauth = true
                }
            } message: {
                Text(String(localized: "delete_account_confirm"))
            }
            .sheet(isPresented: $showDeleteAccountReauth) {
                DeleteAccountReauthSheet()
                    .environmentObject(authService)
                    .environmentObject(subscriptionService)
                    .onDisappear {
                        showDeleteAccountReauth = false
                    }
            }
        }
    }

    // MARK: - Actions

    private func saveDisplayName() {
        let name = displayNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            displayNameError = String(localized: "display_name_required")
            return
        }

        displayNameError = nil
        isSavingDisplayName = true

        Task {
            do {
                try await authService.updateDisplayName(name)
            } catch {
                displayNameError = error.localizedDescription
            }
            isSavingDisplayName = false
        }
    }
}

#Preview {
    AppSettingsSheet()
        .environmentObject(AuthenticationService.shared)
        .environmentObject(SubscriptionService.shared)
        .environmentObject(ConsentService.shared)
        .environmentObject(OnboardingReplayPresenter())
}
