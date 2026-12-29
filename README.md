# Grantiva iOS SDK

Device attestation, in-app feedback, support tickets, and feature flags for iOS apps. Built on Apple's App Attest — tenants are identified automatically by Bundle ID + Team ID, no API keys needed for attestation.

## Requirements

- iOS 18.0+ / macOS 15.0+
- Xcode 16.0+
- Swift 6.0+

## Installation

### Swift Package Manager

In Xcode: **File > Add Package Dependencies** and enter `https://github.com/grantiva/ios-sdk.git`

Or in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/grantiva/ios-sdk.git", from: "1.0.0")
]
```

## Quick Start

```swift
import Grantiva

let grantiva = Grantiva(teamId: "YOUR_TEAM_ID")

// Attest the device — returns a JWT + device intelligence
let result = try await grantiva.validateAttestation()
print(result.token)                                    // JWT for your API calls
print(result.deviceIntelligence.riskScore ?? 0)       // 0–100 (nil in simulator/API key mode)
print(result.deviceIntelligence.riskCategory)         // .trusted / .suspicious / .blocked

// Identify the user (optional — scopes feedback and flag targeting)
await grantiva.identify("user_123")

// Feature requests
let features = try await grantiva.feedback.getFeatureRequests()
try await grantiva.feedback.vote(for: features[0].id)

// Support tickets
let ticket = try await grantiva.feedback.submitTicket(
    subject: "Can't login",
    body: "Getting error 403 on launch"
)

// Feature flags
if try await grantiva.flags.boolValue(for: "dark_mode") {
    enableDarkMode()
}
```

> **Simulator / CI:** App Attest is unavailable in the iOS Simulator. Pass an `apiKey`:
> ```swift
> let grantiva = Grantiva(teamId: "YOUR_TEAM_ID", apiKey: "your-dev-api-key")
> ```
> In this mode `riskScore` is `nil` and no attestation record appears in the dashboard.

### Support ticket ownership

Support tickets are scoped to the authenticated device attestation key, or to the
API key used in simulator/development mode. `identify(_:)` supplies a user label;
it does not verify that user's identity or unlock tickets from other devices.
`getUsersTickets()` lists tickets owned by the current credential. Rotating that
credential does not transfer ticket ownership. Avoid sharing development API keys
between users who need separate ticket access.

Tickets created before verified ownership was introduced remain available to
staff through the dashboard and org API/CLI. They are not automatically assigned
to a device from their old, caller-supplied user ID or device hash.

## Attestation

```swift
// Token is cached automatically — subsequent calls return the cached value
if grantiva.isTokenValid() {
    let token = grantiva.getCurrentToken()
}

// Returns the current attestation, re-attesting first only if the token has expired.
// Returns nil if the device has never attested.
let fresh = try await grantiva.refreshToken()

// Clear stored keys and tokens (useful for testing fresh flows)
grantiva.clearStoredData()
```

### DeviceIntelligence

```swift
public struct DeviceIntelligence {
    public let deviceId: String
    public let riskScore: Int?             // nil in simulator/API key mode
    public let riskCategory: RiskCategory  // available on all tiers
    public let deviceIntegrity: String
    public let jailbreakDetected: Bool
    public let attestationCount: Int
    public let lastAttestationDate: Date?
}

public enum RiskCategory: String {
    case trusted     // score 0–20
    case suspicious  // score 21–75
    case blocked     // score 76–100
}
```

### What your backend receives

`DeviceIntelligence` above is the **HTTP response body** the SDK decodes. Separately, the SDK holds an
RS256-signed **JWT** — forward that as `Authorization: Bearer <token>` and your backend verifies it
against `https://api.grantiva.io/.well-known/jwks.json`.

The two are not the same shape. The JWT is flat and `snake_case`, and on paid plans it carries signed
device intelligence:

```json
{
  "sub": "<App Attest key id>",
  "iat": 1772107200,
  "exp": 1772110800,
  "iss": "<your organization's issuer>",
  "aud": "<your organization's audience>",
  "team_id": "ABBM6U9RM5",
  "bundle_id": "com.acme.app",
  "risk_score": 12,
  "device_integrity": "high",
  "jailbreak_detected": false,
  "attestation_count": 47,
  "custom_claims": { "user_tier": "premium" }
}
```

Three things to know before you write the verification code:

- There is **no `risk_category` claim in the JWT** — that field exists only in the response body above.
- `risk_score` is a **snapshot from when the token was issued**, and tokens live 1 hour by default. Treat
  it as advisory; re-attest before high-stakes actions.
- Which claims are present depends on your plan. The Free plan token carries no device intelligence.

Full per-plan claim table, decoded examples, and Node/Python verification code:
**https://docs.grantiva.io/concepts/jwt-claims**

## Subscriptions

Grantiva can attach a subscription entitlement to a **sharing unit** (e.g. a family/household)
and surface it in the attestation JWT as `custom_claims.subscription`. One paying member can
entitle every device in the unit.

Set the sharing-unit id **before attesting**, on **every** member's device:

```swift
grantiva.setSubjectId(familyId.uuidString)   // call before validateAttestation()
let result = try await grantiva.validateAttestation()
// result.token now carries custom_claims.subscription when an entitlement exists
```

The id is opaque and stable. Use the **same value** in all three places:

| Where | What |
| --- | --- |
| Grantiva SDK | `grantiva.setSubjectId(familyId)` |
| Apple purchase | `Product.PurchaseOption.appAccountToken(familyId)` |
| Stripe Checkout | `client_reference_id = familyId` |

Apple requires `appAccountToken` to be a `UUID`, so use a UUID string. Call `clearSubjectId()`
on sign-out / when leaving the unit. `setSubjectId` is distinct from `identify(_:)` — the latter
sets the individual user for feedback/flag scoping; the former sets the entitlement sharing unit.

Your **own backend** reads the entitlement by verifying the JWT against Grantiva's public JWKS
(`/.well-known/jwks.json`, RS256) and reading `custom_claims.subscription` — no API key required.

## Push Notifications

Register the device's APNs token so the backend can subscribe it to feedback threads
and push it when an admin replies to a feature you submitted or commented on, or to a
support ticket.

Apple delivers the token to your `UIApplicationDelegate` — forward it to the SDK:

```swift
func application(_ app: UIApplication, didFinishLaunchingWithOptions opts: ...) -> Bool {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
        guard granted else { return }
        DispatchQueue.main.async { app.registerForRemoteNotifications() }
    }
    return true
}

func application(_ app: UIApplication,
                 didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    grantiva.setPushToken(deviceToken)            // environment auto-detected
}
```

Once a token is set, it's attached automatically to `feedback.submitFeatureRequest(...)`,
`feedback.addComment(...)`, `feedback.submitTicket(...)` and `feedback.reply(to:body:)` —
the server subscribes the device to that thread. Nothing else to call. The token is held in
memory only, so call `setPushToken` on every launch.

The push payload has an `event` at its root, plus the id of the thread to open:

| Reply to | `event` | Id |
|---|---|---|
| Feature request | `feedback:admin-reply` | `featureID` |
| Support ticket | `feedback:ticket-reply` | `ticketID` |

```swift
grantiva.setPushToken(deviceToken, environment: .production)  // override detection
let token = grantiva.pushToken                                // currently registered token
grantiva.clearPushToken()                                     // on opt-out / unregister
```

The APNs environment defaults to `PushEnvironment.detected` (reads the provisioning
profile, falls back to the build configuration). Feature threads require the org to have a
linked push app; support tickets require a push app with your app's bundle ID and team ID.
Without one the token is ignored server-side.

## New Installs

Get an `app.installed` webhook when someone opens your app for the first time:

```swift
.task { await grantiva.reportInstall() }
```

Call it at every launch. Each download is reported once. Reinstalls, updates, TestFlight and Xcode builds
don't count, and neither do people who downloaded the app more than a week before they got a version with
this call. The webhook needs the Pro plan or higher:

```json
{
  "event": "app.installed",
  "timestamp": "2026-12-29T17:41:07Z",
  "data": {
    "install_id": "0E1B3C0A-6B0F-4F57-9D50-0D7A4B5B7F11",
    "bundle_id": "com.example.app",
    "team_id": "TEAM123456",
    "installed_at": "2026-12-29T17:40:21Z",
    "country": "DE",
    "app_version": "1.2",
    "platform": "iOS"
  }
}
```

`X-Grantiva-Signature` is `sha256=` and the hex HMAC-SHA256 of the raw body, keyed with the webhook's secret.
A delivery can arrive more than once, so skip an `install_id` you have seen. `country` can be missing.

## Error Handling

```swift
do {
    let result = try await grantiva.validateAttestation()
} catch GrantivaError.deviceNotSupported {
    // App Attest unavailable (simulator, old device)
} catch GrantivaError.networkError(let underlying) {
    // Network issue
} catch GrantivaError.limitExceeded(let limit, let current) {
    // Tenant's Monthly Active Device limit reached
    // error.localizedDescription = "Monthly attestation limit reached (current/limit MAD). Upgrade at grantiva.io/upgrade."
    showUpgradePrompt()
} catch GrantivaError.rateLimited {
    // Too many requests
} catch GrantivaError.serverError(let reason) {
    // Server rejected the attestation
} catch {
    // Other errors
}
```

All error cases:

```swift
public enum GrantivaError: LocalizedError {
    case deviceNotSupported
    case attestationNotAvailable
    case networkError(Error)
    case validationFailed
    case tokenExpired
    case configurationError
    case keyGenerationFailed
    case challengeExpired
    case invalidResponse
    case rateLimited
    case feedbackNotAvailable
    case serverError(reason: String)
    /// Tenant's Monthly Active Device quota was exhausted.
    /// `localizedDescription` includes the current/limit counts and an upgrade URL.
    case limitExceeded(limit: Int, current: Int)
    case simulatorAPIKeyRequired
    case keyAlreadyAttested
    case assertionKeyInvalid
}
```

## Security

- Keys and tokens stored in Keychain with device-only accessibility
- JWT tokens cached until near expiration, refreshed automatically
- App Attest keys are per-device, non-exportable
- No sensitive data in logs; all communication over TLS

## Privacy Manifest

The SDK ships an Apple privacy manifest at `Sources/Grantiva/PrivacyInfo.xcprivacy`. It is
bundled as an SPM resource, so Xcode picks it up automatically and folds it into your app's
privacy report — you do not need to copy anything into your project.

### What the manifest declares

`NSPrivacyTracking` is **false** and `NSPrivacyTrackingDomains` is **empty**. Grantiva does not
track users across apps or websites owned by other companies, and does not contact any domain
for advertising or measurement. The SDK never calls `ATTrackingManager` and never touches the
IDFA.

`NSPrivacyAccessedAPITypes` is **empty**. The SDK uses none of Apple's required-reason APIs — no
`UserDefaults`, no file timestamp APIs, no system boot time, no disk space APIs, no active
keyboard APIs. Credentials are stored in the Keychain, which is not a required-reason API.

The following data types are declared. All of them are marked **linked to the user** (because
`Grantiva.identify(_:)` associates a developer-supplied user id with the same requests), **not
used for tracking**, and collected solely for **App Functionality**:

| Declared type | What it actually is | Where in the code |
|---|---|---|
| User ID | The `userId` you pass to `identify(_:)`, sent as `submitterId` / `voterId` / `authorId`. Also the optional `subjectId` you set for entitlement sharing, sent with attestation. | `IdentityProvider`, `FeedbackAPIClient`, `NetworkModels.AttestationRequest` |
| Device ID | A SHA-256 device fingerprint sent with attestation; a SHA-256 device hash sent with feedback writes for spam prevention; the raw vendor identifier (`identifierForVendor` on iOS, `IOPlatformSerialNumber` on macOS) sent with the heartbeat **only in API-key / simulator mode**; the APNs push token you supply via `setPushToken(_:environment:)`, sent so the backend can subscribe the device to a feedback thread or support ticket. | `PlatformSupport`, `DeviceHasher`, `HeartbeatAPIClient`, `PushTokenStore` |
| Email Address | Only the optional `email` argument to `feedback.submitTicket(subject:body:email:)`. Nothing is read from the device — the value comes from your UI. If you never pass an email, none is transmitted. | `FeedbackService.submitTicket` |
| Customer Support | The subject and message bodies of support tickets and ticket replies, typed by the user. | `FeedbackService.submitTicket` / `reply(to:body:)` |
| Other User Content | Feature request titles and descriptions, and comments on feature requests, typed by the user. | `FeedbackService.submitFeatureRequest` / `addComment(to:body:)` |
| Product Interaction | Periodic heartbeats carrying app state (`active` / `background`), feature-request votes, and "release note seen" marks. | `HeartbeatManager`, `FeedbackService.vote`, `WhatsNewAPIClient.markSeen` |
| Other Data Types | Device model, OS version, app version and build number, and platform, sent with attestation so the backend can validate and risk-score the device. | `PlatformSupport`, `NetworkModels.AttestationRequest` |

### What the SDK does *not* collect

- **No analytics.** There is no analytics module in this SDK today, and the manifest deliberately
  does not declare analytics collection.
- **No location, contacts, photos, health, or financial data.**
- **No advertising identifier, and no cross-app tracking.**
- **Custom user properties stay on the device.** The `properties` dictionary on `UserContext` is
  held in memory for future targeting and is never transmitted by any current code path. Only the
  `userId` leaves the device.
- **Crash and performance data are not collected.**

### What you must add to your own app's privacy disclosure

The SDK's manifest covers what the SDK does. App Store Connect's **App Privacy** questionnaire is
separate, and you must answer it for your app as a whole. Concretely, if you use these Grantiva
features, disclose the corresponding items:

1. **Always** — you are collecting a **Device ID** for App Functionality (app functionality
   covers security, authentication and fraud prevention). Not used for tracking.
2. **If you call `identify(_:)`** — you are collecting a **User ID** for App Functionality.
3. **If you ship feedback or support UI** (including the drop-in views in `GrantivaUI`) — you are
   collecting **User Content** and **Customer Support** data for App Functionality. Anything your
   users type in a feature request, comment, or ticket is sent to Grantiva and stored there.
4. **If your support form has an email field** (the `GrantivaUI` `SubmitTicketView` does) — you
   are collecting an **Email Address** for App Functionality. Whatever your users type there is
   transmitted verbatim; the SDK does not validate, redact, or hash it.
5. **If you call `reportInstall()`** — Apple's identifier for the download and its date are sent for people
   who downloaded the app within the last week, to count new installs. That is **Device ID** and **Product
   Interaction** used for **Analytics**. The server keeps only a hash of the identifier, for 30 days.
6. **Never check "Used for Tracking"** on Grantiva's account — the SDK does not track, and its
   manifest asserts so.

Two things worth telling your users plainly in your privacy policy: free-text feedback is stored
by Grantiva on your behalf and is visible to your team in the Grantiva dashboard, and support
tickets are correspondence — treat them as such, and don't prompt users for payment details,
government IDs, or health information inside a ticket body.

Grantiva's own handling of this data is described at
[grantiva.io/privacy](https://grantiva.io/privacy).

## Pricing

| Plan | MAD / month | Apps | Custom Claims | Support |
|------|-------------|------|---------------|---------|
| **Free** | 1,000 | 2 | — | Community |
| **Pro** | 25,000 | 3 | 5 | Email |
| **Business** | 250,000 | 10 | 10 | Priority |
| **Enterprise** | Unlimited | Unlimited | 20 | Dedicated + SLA |

Full pricing at [grantiva.io/pricing](https://grantiva.io/pricing).

## Support

- [Full documentation](https://docs.grantiva.io)
- [GitHub Issues](https://github.com/grantiva/ios-sdk/issues)
- Email: support@grantiva.com

## License

MIT License. See [LICENSE](LICENSE) for details.
