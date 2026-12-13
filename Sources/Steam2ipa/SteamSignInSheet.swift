import SwiftUI

struct SteamSignInSheet: View {
    @ObservedObject private var model = SteamSignInModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var method = "qr"
    @State private var account = ""
    @State private var password = ""
    @State private var guardCode = ""
    @AppStorage("steamvault.login.keepActive") private var keepLoginActive = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Connect Steam", systemImage: "steam")
                        .font(.title2.bold())
                    Text("Sign in directly with Steam. Your password is sent to Steam for authentication and is not saved. Session tokens are stored in this device's Keychain.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let name = model.accountName {
                    Section("Connected account") {
                        Label(name, systemImage: "person.crop.circle.fill")
                        Button("Sign out", role: .destructive) { model.signOut() }
                    }
                } else if let prompt = model.guardPrompt {
                    Section("Steam Guard") {
                        if prompt.codeType != nil {
                            Text(prompt.codeType == .device
                                 ? "Enter the code from your Steam Guard app."
                                 : "Enter the code Steam sent to your email. " + prompt.hint)
                            TextField("Steam Guard code", text: $guardCode)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                            Button("Submit code") {
                                model.submitGuardCode(guardCode)
                                guardCode = ""
                            }
                            .disabled(guardCode.trimmingCharacters(in: .whitespaces).isEmpty || model.signInBusy)
                        }
                        if prompt.canApprove {
                            Label("You can also approve this sign-in in the Steam app.", systemImage: "iphone")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Button("Cancel sign-in", role: .cancel) { model.cancelSignIn() }
                    }
                } else {
                    Section("Login protection") {
                        Toggle("Keep Login Active", isOn: $keepLoginActive)
                        Text("Requests extra background execution time if you leave SteamVault during sign-in. iOS may still suspend the app before login finishes.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Section("Sign-in method") {
                        Picker("Method", selection: $method) {
                            Text("QR code").tag("qr")
                            Text("Password").tag("password")
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: method) { _, value in
                            model.cancelSignIn()
                            if value == "qr" { model.beginQR() }
                        }
                    }

                    if method == "qr" {
                        Section("Scan with Steam Guard") {
                            if let image = model.qrImage {
                                Image(uiImage: image)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: 230)
                                    .padding(12)
                                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                                    .frame(maxWidth: .infinity)
                                Text("Scan this code using Steam Guard on another device.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            } else if model.signInBusy {
                                ProgressView("Requesting Steam QR code…")
                            } else {
                                Button("Generate QR code") { model.beginQR() }
                            }
                        }
                    } else {
                        Section("Steam account") {
                            TextField("Account name", text: $account)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textContentType(.username)
                            SecureField("Password", text: $password)
                                .textContentType(.password)
                            Button {
                                model.signIn(account: account, password: password)
                                password = ""
                            } label: {
                                HStack {
                                    Text("Sign in to Steam")
                                    Spacer()
                                    if model.signInBusy { ProgressView() }
                                }
                            }
                            .disabled(account.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty || model.signInBusy)
                        }
                    }
                }

                if let error = model.signInError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Steam account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                model.refresh()
                if !model.signedIn && method == "qr" { model.beginQR() }
            }
            .onChange(of: model.accountName) { _, value in
                if value != nil { dismiss() }
            }
            .onDisappear {
                if !model.signedIn { model.cancelSignIn() }
            }
        }
    }
}
