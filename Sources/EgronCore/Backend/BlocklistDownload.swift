import Foundation

/// Downloads a subscribed blocklist. Only HTTPS is used, also after a redirect; a list larger than
/// `BlocklistParser.maxBytes` is refused while it downloads. Nothing is sent but the request itself (no cookies, no
/// cache, no credentials).
public enum BlocklistDownload {
    public static let refreshInterval: TimeInterval = 7 * 86_400
    /// How soon a list whose last download failed is tried again, so a Mac that was offline does not wait a week.
    public static let retryInterval: TimeInterval = 3600

    public enum Failure: Error, Equatable, Sendable, LocalizedError {
        case notHTTPS
        case http(Int)
        case tooLarge
        case tooManyEntries
        case empty(rejectedLines: Int)
        case notText

        public var errorDescription: String? {
            switch self {
            case .notHTTPS: "Egron only downloads lists over HTTPS."
            case .http(let code): "The server answered with status \(code)."
            case .tooLarge: "The list is larger than \(BlocklistParser.maxBytes / 1_048_576) MB."
            case .tooManyEntries: "The list has more than \(BlocklistParser.maxEntries.formatted()) entries."
            case .empty(let rejected):
                rejected > 0 ? "The download has no domains, addresses or ranges Egron can read (\(rejected) lines skipped)."
                             : "The download is empty."
            case .notText: "The download is not a text file."
            }
        }
    }

    /// A public list offered in the "Subscribe to List" sheet, at its maintainers' own address.
    public struct Offer: Sendable, Hashable, Identifiable {
        public var name: String
        public var summary: String
        public var url: URL
        public var id: URL { url }
    }

    public static let offers: [Offer] = [
        Offer(name: "HaGeZi Light", summary: "Ads, tracking, metrics and phishing, with very little that sites need. About 80,000 domains.",
              url: URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/light.txt")!),
        Offer(name: "HaGeZi Normal", summary: "All-round protection against ads, tracking, metrics, phishing and malware. About 180,000 domains.",
              url: URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/multi.txt")!),
        Offer(name: "HaGeZi Threat Intelligence Mini", summary: "Malware, phishing, scam and cryptojacking domains seen recently. About 170,000 domains.",
              url: URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/tif.mini.txt")!),
        Offer(name: "OISD Small", summary: "Ads, tracking and malware, tuned to break nothing. About 60,000 domains.",
              url: URL(string: "https://small.oisd.nl/domainswild")!),
        Offer(name: "OISD Big", summary: "The full OISD list of ads, tracking, malware and phishing. About 210,000 domains.",
              url: URL(string: "https://big.oisd.nl/domainswild")!),
        Offer(name: "Steven Black Unified Hosts", summary: "Ads and malware hosts merged from several curated sources. About 80,000 hosts.",
              url: URL(string: "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts")!),
        Offer(name: "Peter Lowe’s Ad and Tracking Servers", summary: "A small, long-running list of ad and tracking servers. About 3,500 domains.",
              // The Adblock Plus format names whole domains (`||domain^`), so their subdomains are blocked too.
              url: URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=0&mimetype=plaintext")!),
    ]

    /// A list address the user typed: HTTPS with a host, no user name or password in it. A bare host gets `https://`.
    public static func subscriptionURL(_ text: String) -> URL? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains(where: \.isWhitespace) else { return nil }
        if !raw.contains("://") { raw = "https://" + raw }
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https", let host = url.host(), !host.isEmpty,
              url.user() == nil, url.password() == nil else { return nil }
        return url
    }

    /// Whether a subscribed list should be downloaded again at `now`.
    public static func isDue(_ list: Blocklist, now: Date) -> Bool {
        guard list.remoteURL != nil else { return false }
        guard let checked = list.checkedAt else { return true }
        let interval = list.lastError == nil ? refreshInterval : retryInterval
        return now.timeIntervalSince(checked) >= interval || checked > now
    }

    /// Downloads and parses the list. Throws `Failure` when it cannot be used, so the caller keeps the entries it has.
    public static func fetch(_ url: URL) async throws -> BlocklistParser.Result {
        guard case .downloaded(let parsed, _) = try await check(url, ifNoneMatch: nil) else { throw Failure.http(304) }
        return parsed
    }

    public enum Update: Sendable {
        case downloaded(BlocklistParser.Result, eTag: String?)
        case notModified
    }

    /// Revalidate only a previously successful direct download. Redirects get unconditional requests.
    public static func check(_ url: URL, ifNoneMatch: String?) async throws -> Update {
        guard url.scheme?.lowercased() == "https" else { throw Failure.notHTTPS }
        let tag = validETag(ifNoneMatch)
        let (data, response) = try await download(url, tag: tag)
        if response.statusCode == 304 {
            guard tag != nil, response.url == url else { throw Failure.http(304) }
            return .notModified
        }
        let newTag = response.url == url ? validETag(response.value(forHTTPHeaderField: "ETag")) : nil
        return .downloaded(try read(data), eTag: newTag)
    }

    /// Accept a single bounded, quoted ASCII entity tag, never a wildcard or a list of tags.
    static func validETag(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 512 else { return nil }
        let tag = value.hasPrefix("W/") ? value.dropFirst(2) : value[...]
        guard tag.utf8.count >= 2, tag.first == "\"", tag.last == "\"",
              tag.utf8.dropFirst().dropLast().allSatisfy({ $0 == 33 || (35...126).contains($0) }) else { return nil }
        return value
    }

    static func redirectedRequest(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url, subscriptionURL(url.absoluteString) == url else { return nil }
        var redirected = request
        redirected.setValue(nil, forHTTPHeaderField: "If-None-Match")
        return redirected
    }

    /// Parses a downloaded body.
    static func read(_ data: Data, maxEntries: Int = BlocklistParser.maxEntries) throws -> BlocklistParser.Result {
        if data.prefix(1024).contains(0) { throw Failure.notText }
        let parsed = BlocklistParser.parse(String(decoding: data, as: UTF8.self), maxEntries: maxEntries)
        if parsed.isOverLimit { throw Failure.tooManyEntries }
        guard !parsed.entries.isEmpty else { throw Failure.empty(rejectedLines: parsed.rejectedLines) }
        return parsed
    }

    /// A body capped at `limit` bytes, kept apart from the session delegate so the cap can be tested.
    struct Body {
        let limit: Int
        private(set) var data = Data()

        init(limit: Int) { self.limit = limit }

        /// Checks the length the server announces before the body arrives (-1 when it does not say).
        func admit(expectedLength: Int64) throws {
            if expectedLength > Int64(limit) { throw Failure.tooLarge }
        }

        mutating func append(_ chunk: Data) throws {
            guard data.count + chunk.count <= limit else { throw Failure.tooLarge }
            data.append(chunk)
        }
    }

    public static func ruleGroup(_ url: URL) async throws -> FirewallImport {
        guard subscriptionURL(url.absoluteString) == url else { throw Failure.notHTTPS }
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await download(url, tag: nil, limit: RulesArchive.maxBytes) }
        catch Failure.tooLarge { throw RulesArchive.ImportError.tooLarge }
        guard response.statusCode == 200 else { throw Failure.http(response.statusCode) }
        let result = try FirewallImport.readFile(data, littleSnitchOnly: true)
        guard !result.isEmpty else { throw RulesArchive.ImportError.invalid("No usable rules or blocklist entries.") }
        return result
    }

    private static func download(_ url: URL, tag: String?, limit: Int = BlocklistParser.maxBytes) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let delegate = Collector(limit: limit)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("text/plain, application/json, */*;q=0.1", forHTTPHeaderField: "Accept")
        request.setValue(tag, forHTTPHeaderField: "If-None-Match")
        let task = session.dataTask(with: request)
        let data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        guard let response = task.response as? HTTPURLResponse else { throw Failure.http(0) }
        return (data, response)
    }

    /// Collects the body, stops when it grows past `limit`, and refuses redirects that leave HTTPS.
    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var body: Body
        private var failure: Error?
        private var continuation: CheckedContinuation<Data, Error>?

        init(limit: Int) { body = Body(limit: limit) }

        func start(_ continuation: CheckedContinuation<Data, Error>) { lock.withLock { self.continuation = continuation } }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let redirected = redirectedRequest(request) else {
                lock.withLock { failure = Failure.notHTTPS }
                task.cancel()
                return completionHandler(nil)
            }
            completionHandler(redirected)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 304, response.url == dataTask.originalRequest?.url,
               dataTask.currentRequest?.value(forHTTPHeaderField: "If-None-Match") != nil {
                return completionHandler(.allow)
            }
            // We never request a byte range. A 206 body could parse as a smaller valid list.
            var failed: Error? = (200..<300).contains(status) && status != 206 ? nil : Failure.http(status)
            if failed == nil {
                do { try lock.withLock { try body.admit(expectedLength: response.expectedContentLength) } } catch { failed = error }
            }
            if let failed {
                lock.withLock { failure = failed }
                return completionHandler(.cancel)
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let over = lock.withLock { () -> Bool in
                do { try body.append(chunk); return false } catch { failure = error; return true }
            }
            if over { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (continuation, result) = lock.withLock { () -> (CheckedContinuation<Data, Error>?, Result<Data, Error>) in
                defer { self.continuation = nil }
                if let failure { return (self.continuation, .failure(failure)) }
                if let error { return (self.continuation, .failure(error)) }
                return (self.continuation, .success(body.data))
            }
            continuation?.resume(with: result)
        }
    }
}
