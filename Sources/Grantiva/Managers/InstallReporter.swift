import Foundation
import Security
import StoreKit

/// Reports a first download from the App Store once. See ``Grantiva/reportInstall()``.
internal struct InstallReporter: Sendable {
    /// What StoreKit's app transaction says about this copy of the app.
    struct Download: Sendable, Equatable {
        /// Signed by Apple, so that the server doesn't have to trust the app.
        let signedTransaction: String
        /// The first download by this Apple Account. Reinstalls keep it.
        let date: Date
    }

    /// Someone who has had the app for longer than this only got an update with this SDK in it.
    /// The server applies the same limit.
    static let maxAge: TimeInterval = 7 * 24 * 3600

    /// `nil` for anything that isn't an App Store build.
    var download: @Sendable () async throws -> Download?
    var isDone: @Sendable () -> Bool
    var markDone: @Sendable () -> Void
    var send: @Sendable (_ signedTransaction: String) async throws -> Void

    func report(now: Date = Date()) async {
        guard !isDone() else { return }
        do {
            guard let download = try await download() else { return }
            // Nothing leaves the device for people who already had the app.
            if now.timeIntervalSince(download.date) <= Self.maxAge {
                try await send(download.signedTransaction)
            }
            markDone()
        } catch {
            // Not marked as done, so the next launch tries again.
            Logger.warning("[Grantiva] Could not report the install: \(error)")
        }
    }
}

extension InstallReporter {
    @Sendable static func appStoreDownload() async throws -> Download? {
        // StoreKit can ask for an Apple Account in builds that didn't come from the App Store or TestFlight.
        #if targetEnvironment(simulator)
        return nil
        #else
        guard PushEnvironment.detected == .production else { return nil }
        let result = try await AppTransaction.shared
        guard case .verified(let transaction) = result, transaction.environment == .production else { return nil }
        return Download(signedTransaction: result.jwsRepresentation, date: transaction.originalPurchaseDate)
        #endif
    }

    /// In the keychain like the rest of the SDK's state, because `UserDefaults` is a required-reason API.
    enum Mark {
        private static var query: [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "com.grantiva.sdk.installs",
                kSecAttrAccount as String: "reported",
            ]
        }

        @Sendable static func isSet() -> Bool {
            SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
        }

        @Sendable static func set() {
            var item = query
            item[kSecValueData as String] = Data("true".utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(item as CFDictionary, nil)
            if status != errSecSuccess, status != errSecDuplicateItem {
                Logger.error("[InstallReporter] Failed to save the mark (OSStatus \(status))")
            }
        }
    }
}

/// The body of `POST /api/v1/installs`.
internal struct InstallReportRequest: Codable, Equatable {
    let appTransaction: String
    let appVersion: String?
    let platform: String
}

internal final class InstallAPIClient: Sendable {
    private let configuration: GrantivaConfiguration
    private let transport: AuthenticatedTransport

    init(configuration: GrantivaConfiguration, transport: AuthenticatedTransport) {
        self.configuration = configuration
        self.transport = transport
    }

    /// The server counts each download once, so sending it again is safe.
    func report(_ signedTransaction: String) async throws {
        #if os(macOS)
        let platform = "macOS"
        #else
        let platform = "iOS"
        #endif
        let body = InstallReportRequest(
            appTransaction: signedTransaction, appVersion: PlatformSupport.getAppVersion(), platform: platform)
        let request = try transport.request(url: URL(string: "\(configuration.baseURL)/api/v1/installs")!, method: "POST", body: body)
        _ = try await RetryManager.executeWithRetry(
            maxAttempts: max(1, configuration.retryAttempts), baseDelay: configuration.retryBaseDelay
        ) { [transport] in
            try await transport.send(request)
        }
    }
}
