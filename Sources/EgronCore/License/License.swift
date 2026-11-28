import Foundation

/// An activated Egron Pro license on this Mac.
///
/// Egron has no account and no server of its own: a license is a key sold through Polar (polar.sh, the merchant
/// of record). Activating it reserves one of the key's device slots and returns an activation id that is stored
/// with the key. Egron talks to Polar only to activate, re-check and deactivate.
public struct LicenseRecord: Sendable, Codable, Hashable {
    /// The full key the buyer pasted ("EGRON-...").
    public var key: String
    /// The key as Polar shows it, with most characters hidden ("****-4F2A").
    public var displayKey: String
    /// The device slot this Mac holds.
    public var activationID: String
    /// The name the slot was given (the Mac's name), as shown in Polar's customer portal.
    public var deviceLabel: String
    /// The buyer's email when Polar reports one.
    public var customerEmail: String?
    public var activatedAt: Date
    /// When Polar last confirmed the key and this activation.
    public var lastValidatedAt: Date

    public init(key: String, displayKey: String, activationID: String, deviceLabel: String, customerEmail: String?,
                activatedAt: Date, lastValidatedAt: Date) {
        self.key = key; self.displayKey = displayKey; self.activationID = activationID; self.deviceLabel = deviceLabel
        self.customerEmail = customerEmail; self.activatedAt = activatedAt; self.lastValidatedAt = lastValidatedAt
    }
}

/// Why a license operation failed. Only `.invalidKey` from a re-check means the license is gone; everything else
/// (no network, Polar down, rate limited) leaves a stored license as it is.
public enum LicenseError: Error, Sendable, Hashable, LocalizedError {
    /// Polar does not know the key, or it was revoked, disabled or refunded, or this activation was removed.
    case invalidKey
    /// The key exists but cannot be activated here: usually every device slot is in use.
    case notPermitted(String)
    /// Polar rejected the request itself (malformed key).
    case rejected(String)
    /// Polar could not be reached.
    case unreachable(String)
    /// Polar answered with an unexpected status.
    case server(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidKey: "This license key isn’t valid. Check that you pasted the whole key from your receipt."
        case .notPermitted(let detail):
            detail.isEmpty ? "This key can’t be activated on this Mac." : "This key can’t be activated on this Mac: \(detail)"
        case .rejected(let detail): detail.isEmpty ? "Polar rejected the license key." : "Polar rejected the license key: \(detail)"
        case .unreachable(let detail):
            "Couldn’t reach Polar to check the license. \(detail) If a rule in Egron or another firewall blocks api.polar.sh, allow it and try again."
        case .server(let code): "Polar answered with an unexpected error (HTTP \(code)). Try again later."
        }
    }

    /// True when the failure says nothing about the license (network, server trouble).
    public var isTransient: Bool {
        switch self {
        case .unreachable, .server: true
        case .invalidKey, .notPermitted, .rejected: false
        }
    }
}

/// Activates, re-checks and deactivates license keys.
public protocol LicenseService: Sendable {
    func activate(key: String, deviceLabel: String, now: Date) async throws(LicenseError) -> LicenseRecord
    /// Confirms the key and its activation; returns the record with `lastValidatedAt` updated.
    func validate(_ record: LicenseRecord, now: Date) async throws(LicenseError) -> LicenseRecord
    /// Frees this Mac's device slot.
    func deactivate(_ record: LicenseRecord) async throws(LicenseError)
}

/// Where the activated license is kept on this Mac.
public protocol LicenseVault: Sendable {
    func load() -> LicenseRecord?
    func save(_ record: LicenseRecord) throws
    func remove() throws
}

/// Egron's store on Polar.
public enum EgronStore {
    /// Public identifier of the Egron organization on Polar (not a secret).
    public static let polarOrganizationID = "4b6bfd24-b10f-43db-8ff0-758a297d41e0"
    /// Polar checkout for Egron Pro.
    public static let checkoutURL = URL(string: "https://buy.polar.sh/polar_cl_xqKHayvZ1l63g1rfw8oWFRNT3RQUw9O50AtLe1S9zfj")!
    /// Polar's customer portal: receipts, the key, and the devices it is activated on.
    public static let customerPortalURL = URL(string: "https://polar.sh/egron/portal")!
    /// The only host Egron contacts for licensing.
    public static let licenseHost = "api.polar.sh"
}

/// Polar's public customer-portal license endpoints. They need no access token (nothing secret ships in the app),
/// only the organization id and the buyer's key.
public struct PolarLicenseService: LicenseService {
    public let baseURL: URL
    public let organizationID: String
    private let session: URLSession

    public init(baseURL: URL = URL(string: "https://\(EgronStore.licenseHost)")!,
                organizationID: String = EgronStore.polarOrganizationID, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.organizationID = organizationID
        self.session = session ?? {
            let config = URLSessionConfiguration.ephemeral
            // In Alert mode the first call waits while the user answers the alert for api.polar.sh.
            config.timeoutIntervalForRequest = 90
            config.timeoutIntervalForResource = 120
            config.urlCache = nil
            return URLSession(configuration: config)
        }()
    }

    public func activate(key: String, deviceLabel: String, now: Date) async throws(LicenseError) -> LicenseRecord {
        let body = ActivateBody(key: key, organization_id: organizationID, label: deviceLabel)
        let data = try await post("activate", body: body, expecting: 200)
        guard let created = try? JSONDecoder().decode(ActivationCreated.self, from: data) else { throw .server(200) }
        return LicenseRecord(key: key, displayKey: created.license_key.display_key, activationID: created.id,
                             deviceLabel: created.label, customerEmail: created.license_key.customer?.email,
                             activatedAt: now, lastValidatedAt: now)
    }

    public func validate(_ record: LicenseRecord, now: Date) async throws(LicenseError) -> LicenseRecord {
        let body = ValidateBody(key: record.key, organization_id: organizationID, activation_id: record.activationID)
        let data = try await post("validate", body: body, expecting: 200)
        guard let key = try? JSONDecoder().decode(GrantedKey.self, from: data) else { throw .server(200) }
        guard key.status == "granted" else { throw .invalidKey }
        var updated = record
        updated.displayKey = key.display_key
        updated.customerEmail = key.customer?.email ?? record.customerEmail
        updated.lastValidatedAt = now
        return updated
    }

    public func deactivate(_ record: LicenseRecord) async throws(LicenseError) {
        let body = ValidateBody(key: record.key, organization_id: organizationID, activation_id: record.activationID)
        do { _ = try await post("deactivate", body: body, expecting: 204) }
        catch LicenseError.invalidKey { return }   // already gone on Polar's side: nothing left to free
    }

    // MARK: Transport

    private func post(_ action: String, body: some Encodable, expecting success: Int) async throws(LicenseError) -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/customer-portal/license-keys/\(action)"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONEncoder().encode(body)
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { throw .unreachable(error.localizedDescription) }
        guard let http = response as? HTTPURLResponse else { throw .server(0) }
        let detail = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.detail ?? ""
        switch http.statusCode {
        case success: return data
        case 404: throw .invalidKey
        case 403: throw .notPermitted(detail)
        case 400, 422: throw .rejected(detail)
        default: throw .server(http.statusCode)
        }
    }

    private struct ActivateBody: Encodable { var key: String; var organization_id: String; var label: String }
    private struct ValidateBody: Encodable { var key: String; var organization_id: String; var activation_id: String }
    private struct Customer: Decodable { var email: String? }
    private struct GrantedKey: Decodable { var display_key: String; var status: String; var customer: Customer? }
    private struct ActivationCreated: Decodable { var id: String; var label: String; var license_key: GrantedKey }
    /// 403 / 404 bodies carry a string `detail`; 422 carries a list, which decodes to `nil` here.
    private struct ErrorBody: Decodable {
        var detail: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            detail = try? c.decode(String.self, forKey: .detail)
        }
        enum CodingKeys: String, CodingKey { case detail }
    }
}

/// Keeps the license in the login keychain (a generic password owned by Egron).
public struct KeychainLicenseVault: LicenseVault {
    public let service: String
    public let account: String

    public init(service: String = "io.egron.app.license", account: String = "Egron Pro") {
        self.service = service; self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func load() -> LicenseRecord? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(LicenseRecord.self, from: data)
    }

    public func save(_ record: LicenseRecord) throws {
        let data = try JSONEncoder().encode(record)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        add[kSecAttrLabel as String] = "Egron Pro license"
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    public struct KeychainError: Error, LocalizedError {
        public var status: OSStatus
        public var errorDescription: String? {
            let text = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            return "The keychain couldn’t store the license: \(text)"
        }
    }
}
