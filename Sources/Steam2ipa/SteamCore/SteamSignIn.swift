// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright 2026 Jfishin, 125hz
// Madeira Converter Exception: see LICENSE-EXCEPTION.md
//
// The sign-in model is adapted from the account model built around Jfishin's
// Madeira Steam client (used with the author's permission, see
// docs/STEAM_SIGNIN.md, "Provenance"); the public API is 125hz's.

import Foundation
import SwiftUI
import UIKit

/// The public face of Steam sign-in, for other parts of the app (Madeira Dock
/// is the first user). The sign-in token lives only in the iOS Keychain
/// (SteamTokenStore: this device only, available while unlocked).
enum SteamSignIn {
    /// Posted on the main queue after a sign-in is stored or removed.
    static let didChange = Notification.Name("SteamVaultSignInDidChange")

    /// `env.NAME` from madeira.cfg, then the process environment. "0" is off.
    static func flag(_ name: String, default fallback: Bool) -> Bool { fallback }

    /// `env.MADEIRA_STEAM_SIGNIN = 0` hides the sign-in button.
    static var isEnabled: Bool { flag("MADEIRA_STEAM_SIGNIN", default: true) }

    static var isSignedIn: Bool { credentialsForDock() != nil }

    static var accountName: String? { credentialsForDock()?.accountName }

    /// SteamID64 decoded from the signed access-token subject claim.
    static var steamID: UInt64? {
        guard let tokens = SteamTokenStore().loadTokens(), tokens.steamID > 0 else { return nil }
        return tokens.steamID
    }

    private static func steamID(from accessToken: String) -> UInt64 {
        let parts = accessToken.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return 0 }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let subject = claims["sub"] as? String,
              let id = UInt64(subject), id > 0 else { return 0 }
        return id
    }

    /// The stored account name and refresh token, or nil when there is no
    /// usable sign-in. A token whose own expiry time has passed counts as
    /// none. Valve still decides whether the token is accepted.
    static func credentialsForDock() -> (accountName: String, refreshToken: String)? {
        guard let tokens = SteamTokenStore().loadTokens() else { return nil }
        return usable(accountName: tokens.accountName, refreshToken: tokens.refreshToken, now: Date())
    }

    static func signOut() {
        SteamTokenStore().clearTokens()
        SteamLog.event("[steam-signin] signed out")
        notifyChange()
    }

    /// Stores a sign-in. Returns false when the Keychain did not keep it.
    static func store(accountName: String, refreshToken: String, accessToken: String) -> Bool {
        let store = SteamTokenStore()
        store.saveTokens(accountName: accountName, refreshToken: refreshToken, accessToken: accessToken, steamID: steamID(from: accessToken))
        let saved = store.loadTokens()?.refreshToken == refreshToken
        notifyChange()
        return saved
    }

    /// Pure check behind `credentialsForDock()` (host-tested).
    static func usable(accountName: String, refreshToken: String, now: Date) -> (accountName: String, refreshToken: String)? {
        let name = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !refreshToken.isEmpty else { return nil }
        if let expiry = expiry(of: refreshToken), expiry <= now { return nil }
        return (name, refreshToken)
    }

    /// The `exp` claim of a JWT, when there is one. Anything else is nil: the
    /// token is not validated here, only an expiry it states itself is honoured.
    static func expiry(of token: String) -> Date? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1].utf8.count <= 8192 else { return nil }
        var encoded = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = json["exp"] as? NSNumber else { return nil }
        return Date(timeIntervalSince1970: exp.doubleValue)
    }

    private static func notifyChange() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
    }

    // MARK: Messages

    /// Stable SteamVault-owned ID used for support searches and diagnostics.
    static func errorID(_ error: Error) -> String {
        if let steam = error as? SteamError { return steam.errorID }
        if let archive = error as? SteamArchiveValidationError { return archive.errorID }
        if error is SteamFileError { return "SV-FILE-001" }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet: return "SV-NET-006"
            case .networkConnectionLost: return "SV-NET-007"
            case .timedOut: return "SV-NET-001"
            case .cannotFindHost, .dnsLookupFailed: return "SV-NET-008"
            case .cannotConnectToHost: return "SV-NET-009"
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return "SV-NET-010"
            case .cancelled: return "SV-GEN-002"
            default: return "SV-NET-099"
            }
        }

        // Preserve useful distinctions when Foundation reports filesystem failures.
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case 4, 260: return "SV-FILE-002"       // missing file
            case 257, 513: return "SV-FILE-003"    // permission denied
            case 516: return "SV-FILE-004"         // destination already exists
            case 259: return "SV-FILE-005"         // corrupt/unreadable file
            case 640: return "SV-STORAGE-002"      // no space
            default: return "SV-FILE-099"
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            switch ns.code {
            case 2: return "SV-FILE-002"           // ENOENT
            case 1, 13: return "SV-FILE-003"       // EPERM / EACCES
            case 17: return "SV-FILE-004"          // EEXIST
            case 5: return "SV-FILE-006"           // EIO
            case 28: return "SV-STORAGE-002"       // ENOSPC
            default: return "SV-FILE-099"
            }
        }
        return "SV-GEN-001"
    }

    static func message(_ error: Error) -> String {
        let detail: String
        if let steam = error as? SteamError, let text = steam.errorDescription {
            detail = text
        } else if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet: detail = "No internet connection. Connect and try again."
            case .networkConnectionLost: detail = "The network connection was interrupted. Try signing in again."
            case .timedOut: detail = "Steam did not respond in time. Try again."
            default: detail = "A network error occurred (\(url.code.rawValue)). Try again."
            }
        } else {
            detail = error.localizedDescription
        }
        return "[\(errorID(error))] \(detail)"
    }

    /// Short, credential-free reason for the log, including our searchable ID.
    static func reason(_ error: Error) -> String {
        let detail: String
        switch error {
        case SteamError.invalidCredentials: detail = "credentials"
        case SteamError.rateLimited: detail = "rate-limited"
        case SteamError.accountDisabled: detail = "disabled"
        case SteamError.authSessionExpired: detail = "expired"
        case SteamError.qrCodeExpired: detail = "qr-expired"
        case SteamError.rsaKeyFetchFailed: detail = "rsa"
        case SteamError.protobufError: detail = "protobuf"
        case SteamError.authenticationFailed: detail = "refused"
        case let url as URLError: detail = "url-\(url.code.rawValue)"
        default: detail = String(describing: type(of: error))
        }
        return "\(errorID(error)) \(detail)"
    }
}

/// Requests finite background execution time. iOS determines the actual duration.
@MainActor
enum SteamLoginBackgroundTask {
    private static var identifier: UIBackgroundTaskIdentifier = .invalid
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "steamvault.login.keepActive") }
    static func beginIfEnabled() {
        guard isEnabled, identifier == .invalid else { return }
        identifier = UIApplication.shared.beginBackgroundTask(withName: "SteamVault Steam Login") {
            Task { @MainActor in
                SteamLog.event(code: "AUTH-006", severity: .warning, message: "iOS background execution time expired during Steam login")
                end()
            }
        }
        if identifier != .invalid { SteamLog.event(code: "AUTH-005", message: "Requested iOS background execution time for Steam login") }
    }
    static func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

/// State of the sign-in sheet: password + Steam Guard (code or in-app
/// approval, offered together when Steam allows both) or a QR code.
@MainActor
final class SteamSignInModel: ObservableObject {
    static let shared = SteamSignInModel()

    enum SignInMethod: String { case password, qr }

    @Published private(set) var accountName: String?
    @Published private(set) var qrImage: UIImage?
    @Published private(set) var qrLink: URL?
    @Published private(set) var guardPrompt: SteamGuardPrompt?
    @Published private(set) var signInBusy = false
    @Published var signInError: String?

    private let credentials = SteamCredentialAuth()
    private let qr = SteamQRAuth()
    private var signInTask: Task<Void, Never>?

    var signedIn: Bool { accountName != nil }

    init() { refresh() }

    func refresh() { accountName = SteamSignIn.accountName }

    func beginQR() {
        cancelSignIn()
        signInBusy = true; signInError = nil
        SteamLoginBackgroundTask.beginIfEnabled()
        SteamLog.event(code: "AUTH-002", message: "QR sign-in started")
        qr.onNewChallenge = { [weak self] image, url in
            self?.qrImage = image; self?.qrLink = URL(string: url)
        }
        signInTask = Task { @MainActor in
            do {
                let image = try await qr.beginQRAuth()
                qrImage = image
                if case .showingQR(_, let url) = qr.authState { qrLink = URL(string: url) }
                signInBusy = false
                let tokens = try await qr.pollForConfirmation()
                finishSignIn(account: tokens.accountName, refresh: tokens.refreshToken, access: tokens.accessToken, method: "qr")
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { failSignIn(error, method: "qr") }
            }
        }
    }

    func signIn(account: String, password: String) {
        cancelSignIn()
        let name = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !password.isEmpty else { return }
        signInBusy = true; signInError = nil
        SteamLoginBackgroundTask.beginIfEnabled()
        SteamLog.event(code: "AUTH-003", message: "Password sign-in started")
        signInTask = Task { @MainActor in
            do {
                let prompt = try await credentials.begin(username: name, password: password)
                guardPrompt = prompt
                signInBusy = prompt == nil
                let tokens = try await credentials.pollForTokens()
                finishSignIn(account: tokens.accountName, refresh: tokens.refreshToken, access: tokens.accessToken, method: "password")
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { failSignIn(error, method: "password") }
            }
        }
    }

    /// Submit a Steam Guard code; the running poll receives the tokens.
    func submitGuardCode(_ code: String) {
        guard let type = guardPrompt?.codeType, !code.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        signInBusy = true; signInError = nil
        Task { @MainActor in
            do { try await credentials.submitSteamGuardCode(code, type: type) }
            catch {
                signInError = SteamSignIn.message(error); signInBusy = false
                SteamLog.event(code: "AUTH-001", severity: .error, message: "Steam Guard code submission failed", details: SteamSignIn.reason(error))
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel(); signInTask = nil
        SteamLoginBackgroundTask.end()
        qr.cancel(); qr.onNewChallenge = nil
        qrImage = nil; qrLink = nil; guardPrompt = nil; signInBusy = false
    }

    func signOut() {
        cancelSignIn()
        SteamSignIn.signOut()
        refresh()
    }

    private func failSignIn(_ error: Error, method: String) {
        SteamLoginBackgroundTask.end()
        signInError = SteamSignIn.message(error)
        signInBusy = false; guardPrompt = nil; qrImage = nil; qrLink = nil
        SteamLog.event(code: "AUTH-001", severity: .error, message: "Steam sign-in failed (\(method))", details: SteamSignIn.reason(error))
    }

    private func finishSignIn(account: String, refresh: String, access: String, method: String) {
        // This runs inside the sign-in task: clear its state without cancelling it.
        signInTask = nil; qr.onNewChallenge = nil
        SteamLoginBackgroundTask.end()
        qrImage = nil; qrLink = nil; guardPrompt = nil; signInBusy = false
        guard SteamSignIn.store(accountName: account, refreshToken: refresh, accessToken: access) else {
            signInError = "Steam accepted the sign-in, but Madeira could not save it in this device's Keychain. Check the app's signing and try again."
            SteamLog.event(code: "AUTH-004", severity: .error, message: "Steam sign-in succeeded but Keychain storage failed (\(method))")
            return
        }
        signInError = nil
        self.refresh()
        SteamLog.event(code: "AUTH-000", message: "Steam sign-in completed (\(method))")
    }
}
