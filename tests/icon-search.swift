import Foundation

// No Security framework calls. Exercise the same account names and data as
// the app, with a separate test-only backend that can model cancelled access.
enum KeychainHelper {
    static let account = "macOSicons.keys.v1"
    static let fixture = APIKeys(primary: "fixture-key", additional: ["fixture-extra"])
    static var items = [account: try! JSONEncoder().encode(fixture)]
    static var reads = [String]()
    static var writes = [String]()
    static var denied: String?
    static var rejectSave = false

    static func read(account: String) throws -> Data? {
        reads.append(account)
        if account == denied { throw CocoaError(.fileReadNoPermission) }
        return items[account]
    }

    static func write(account: String, data: Data, creating: Bool) throws {
        guard !rejectSave, creating == (items[account] == nil) else { throw CocoaError(.fileWriteNoPermission) }
        writes.append(account)
        items[account] = data
    }
}

enum AppPaths {
    static let applicationSupportRoot = FileManager.default.temporaryDirectory
}

private final class FixtureURLProtocol: URLProtocol {
    struct SearchRequest: Equatable {
        let method: String
        let query: String
        let page: Int
        let filters: [String]

        init(method: String, query: String, page: Int = 0, filters: [String] = []) {
            self.method = method
            self.query = query
            self.page = page
            self.filters = filters
        }
    }

    static var requestLog: [SearchRequest] = []
    static var timeoutLog: [TimeInterval] = []
    static var keyLog: [String] = []
    static var response: (SearchRequest) -> (Int, [String: Any]) = { _ in (200, ["hits": []]) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let method = request.httpMethod ?? ""
        let search: SearchRequest

        if method == "POST" {
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 1024)
                while stream.hasBytesAvailable {
                    let size = stream.read(&bytes, maxLength: bytes.count)
                    guard size > 0 else { break }
                    body.append(contentsOf: bytes.prefix(size))
                }
            }
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let options = json?["searchOptions"] as? [String: Any]
            search = .init(
                method: method,
                query: json?["query"] as? String ?? "",
                page: options?["page"] as? Int ?? 0,
                filters: options?["filters"] as? [String] ?? []
            )
        } else {
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            search = .init(method: method, query: items?.first(where: { $0.name == "q" })?.value ?? "")
        }

        Self.requestLog.append(search)
        Self.timeoutLog.append(request.timeoutInterval)
        Self.keyLog.append(request.value(forHTTPHeaderField: "x-api-key") ?? "")
        let (status, json) = Self.response(search)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: json))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@main
struct IconSearchTests {
    private static var failures: [String] = []

    static func main() async throws {
        defer {
            for key in [
                "apiMonthlyLimit", "apiRetryCount", "apiTimeoutSeconds", "t2e", "t2ki",
                "com.iconchanger.apiQueryCount", "com.iconchanger.apiQueryResetDate", "com.iconchanger.apiKeyQueryCounts",
            ] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        UserDefaults.standard.set(50, forKey: "apiMonthlyLimit")
        UserDefaults.standard.set(0, forKey: "apiRetryCount")
        try await checkLiveTimeout()

        for (variant, query, title) in [
            ("discord ptb", "discord", "Discord"),
            ("  pycharm\t professional edition ", "pycharm", "PyCharm"),
        ] {
            useFixture { request in (200, request.method == "POST" ? ["hits": [hit(title)]] : ["icons": []]) }
            let names = try await search(variant).map(\.appName)
            expect(names == [title], "\(variant) finds \(title)")
            expect(log == [.init(method: "POST", query: query, page: 1)], "\(variant) normalizes before the request")
        }

        useFixture { _ in (200, ["hits": [hit("Archiver", downloads: 900), hit("Arc Browser", downloads: 300), hit("Arc", downloads: 10), hit("Arc", downloads: 10)]]) }
        let ranked = try await search("Arc").map(\.appName)
        expect(ranked == ["Arc", "Arc Browser"], "exact short name outranks whole-word broader results and excludes unrelated prefixes")

        useFixture { _ in (200, ["hits": [hit("Visual-Studio Code"), hit("Visual Studio Code")]]) }
        let multiword = try await search("Visual   Studio Code").map(\.appName)
        expect(multiword == ["Visual Studio Code", "Visual-Studio Code"], "normalize whitespace and prioritize exact multiword names")

        useFixture { _ in (200, ["hits": [hit("Slack")]]) }
        let typo = try await search("Slak").map(\.appName)
        expect(typo == ["Slack"], "retain single-edit long-name matches from upstream")

        useFixture { _ in (200, ["hits": [hit("Votes")]]) }
        let weak = try await search("notes")
        useFixture { _ in (200, ["hits": [hit("Apple Notes")]]) }
        let strong = try await search("apple notes")
        let suggestions = IconSearchPolicy.rankAndDeduplicate(weak + strong, queries: ["notes", "apple notes"])
        expect(!IconSearchPolicy.hasStrongMatch(weak, query: "notes"), "a typo suggestion does not complete the search")
        expect(IconSearchPolicy.hasStrongMatch(strong, query: "apple notes") && suggestions.map(\.appName) == ["Apple Notes", "Votes"], "an exact alternate outranks the typo suggestion")

        useFixture { request in
            if request.method == "POST" { return (200, ["hits": []]) }
            return (200, ["icons": [
                hit("A&B Unverified"),
                hit("A&B Classic", glass: false),
                hit("Irrelevant", glass: true),
                hit("A&B", glass: true),
            ]])
        }
        let glass = try await search("A&B", style: .liquidGlass).map(\.appName)
        expect(glass == ["A&B"], "backup enforces Liquid Glass metadata and relevance")
        expect(log == [
            .init(method: "POST", query: "a&b", page: 1, filters: ["isLiquidGlass = true"]),
            .init(method: "GET", query: "a&b"),
        ], "backup preserves query delimiters")
        expect(APIUsageTracker.shared.currentCount == 2, "backup request consumes quota")

        useFixture { request in
            request.method == "POST" ? (200, ["hits": []]) : (200, ["icons": [hit("C++")]])
        }
        let plus = try await search("C++").map(\.appName)
        expect(plus == ["C++"] && log.last?.query == "c++", "backup preserves literal plus signs")

        useFixture { request in
            let hits = request.page == 1 ? [hit("Archiver")] : [hit("Arc")]
            return (200, ["hits": hits, "totalPages": 9])
        }
        let paged = try await search("Arc").map(\.appName)
        expect(paged == ["Arc"], "qualified results on page 2 are discoverable")
        expect(log.map(\.page) == [1, 2], "automatically loads at most one extra page")
        expect(APIUsageTracker.shared.currentCount == 2, "second page consumes quota")

        useFixture { request in
            let hits = request.page == 1 ? [hit("Archiver")] : [hit("Arc")]
            return (200, ["hits": hits, "totalHits": 20, "limit": 10])
        }
        let providerPageSize = try await search("Arc")
        expect(providerPageSize.map(\.appName) == ["Arc"] && log.map(\.page) == [1, 2], "uses the provider's page size with totalHits when totalPages is absent")

        useFixture { request in
            let hits = (1...12).map { hit("Arc \($0)") }
            return (200, ["hits": hits, "totalPages": 9])
        }
        let sufficient = try await search("Arc")
        expect(sufficient.count == 12 && log.map(\.page) == [1], "a useful first page does not spend quota on later pages")

        useFixture { request in
            request.page == 1 ? (200, ["hits": [hit("Arc")], "totalPages": 2]) : (503, ["message": "Fixture failure"])
        }
        let partial = try await request("Arc")
        expect(partial.icons.map(\.appName) == ["Arc"] && !partial.isComplete && log.map(\.page) == [1, 2], "preserves earlier results and marks them incomplete if a later page fails")

        for status in [401, 403, 429, 503] {
            useFixture { request in
                if request.query == "browser" { return (200, ["hits": [hit("Browser")]]) }
                return request.page == 1
                    ? (200, ["hits": [hit("Arc")], "totalPages": 2])
                    : (status, ["message": "Fixture interruption"])
            }
            let combined = try await IconSearchCoordinator.fetch(queries: ["arc", "browser"], extendedSearch: true) {
                try await request($0)
            }
            let canContinue = status == 503
            expect(log.map(\.query) == (canContinue ? ["arc", "arc", "browser"] : ["arc", "arc"]),
                   "page two HTTP \(status) must respect account-wide limits across aliases")
            expect(!combined.isComplete && combined.icons.map(\.appName) == (canContinue ? ["Arc", "Browser"] : ["Arc"]),
                   "page two HTTP \(status) must preserve useful results without caching a partial search")
        }

        UserDefaults.standard.set(1, forKey: "apiMonthlyLimit")
        useFixture { _ in (200, ["hits": []]) }
        do {
            _ = try await search("Fixture")
            expect(false, "exhausted quota is reported before backup")
        } catch APIError.rateLimitExceeded {
            expect(log.count == 1, "no backup request dispatched after quota exhausted")
        }

        UserDefaults.standard.set(50, forKey: "apiMonthlyLimit")
        UserDefaults.standard.set(2, forKey: "apiRetryCount")
        useFixture { _ in
            log.count == 1 ? (503, ["message": "Retry fixture"]) : (200, ["hits": [hit("Arc")]])
        }
        let retried = try await search("Arc")
        expect(retried.map(\.appName) == ["Arc"] && log.count == 2, "transient error retries the request")
        expect(APIUsageTracker.shared.currentCount == 2, "retry consumes quota")

        useFixture { request in
            if request.method == "POST" { return (200, ["hits": []]) }
            return log.count == 2 ? (503, ["message": "Retry backup"]) : (200, ["icons": [hit("Arc")]])
        }
        let backupRetry = try await search("Arc")
        expect(backupRetry.map(\.appName) == ["Arc"] && log.map(\.method) == ["POST", "GET", "GET"], "retries the failed backup without repeating the primary")
        expect(APIUsageTracker.shared.currentCount == 3, "counts the backup retry")

        useFixture { _ in (403, ["message": "Wrong credentials"]) }
        do {
            _ = try await search("Arc")
            expect(false, "HTTP 403 throws")
        } catch APIError.httpError(let status, _) {
            expect(status == 403 && log.count == 1, "HTTP 403 does not retry")
        }

        useFixture { _ in (200, ["unrecognized": []]) }
        do {
            _ = try await search("Arc")
            expect(false, "invalid response shape is not a valid empty result")
        } catch APIError.networkError {
            expect(log.allSatisfy { $0.method == "POST" }, "invalid primary response does not become backup hits")
        }

        try await checkKeyAccounting()
        try await checkCredentialReads()
        try checkMigrationAndBackups()

        if !failures.isEmpty {
            for failure in failures { print("FAIL: \(failure)") }
            exit(1)
        }
        print("PASS: online icon matching, filtering, paging, recovery and request allowance")
    }

    private static func hit(_ name: String, downloads: Int = 10, glass: Bool? = nil) -> [String: Any] {
        let path = Data(name.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        var hit: [String: Any] = [
            "appName": name,
            "icnsUrl": "https://fixture.invalid/\(path).icns",
            "lowResPngUrl": "https://fixture.invalid/\(path).png",
            "downloads": downloads,
        ]
        if let glass { hit["isLiquidGlass"] = glass }
        return hit
    }

    private static var log: [FixtureURLProtocol.SearchRequest] { FixtureURLProtocol.requestLog }
    private static var keyLog: [String] { FixtureURLProtocol.keyLog }

    private static func useFixture(resetQuota: Bool = true, _ response: @escaping (FixtureURLProtocol.SearchRequest) -> (Int, [String: Any])) {
        FixtureURLProtocol.requestLog = []
        FixtureURLProtocol.keyLog = []
        FixtureURLProtocol.response = response
        if resetQuota { APIUsageTracker.shared.resetCount() }
    }

    private static func search(_ query: String, style: IconStyle = .all) async throws -> [IconRes] {
        try await request(query, style: style).icons
    }

    private static func request(_ query: String, style: IconStyle = .all, apiKey: String? = nil) async throws -> IconSearchResult {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        return try await MyQueryRequestController(session: session).sendRequest(query, style: style, apiKey: apiKey)
    }

    private static func checkLiveTimeout() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let controller = MyQueryRequestController(session: session)
        useFixture { _ in (200, ["hits": [hit("Arc")]]) }
        FixtureURLProtocol.timeoutLog = []
        for seconds in [3.5, 90, 0, -1] {
            UserDefaults.standard.set(seconds, forKey: "apiTimeoutSeconds")
            _ = try await controller.sendRequest("Arc")
        }
        expect(FixtureURLProtocol.timeoutLog == [3.5, 90, 15, 15],
               "existing sessions must use current timeout settings and ignore invalid values")
        UserDefaults.standard.removeObject(forKey: "apiTimeoutSeconds")
    }

    private static func checkKeyAccounting() async throws {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "t2e")
        defaults.set(0, forKey: "t2ki")
        defaults.set(1, forKey: "apiMonthlyLimit")
        defaults.set(0, forKey: "apiRetryCount")
        defaults.removeObject(forKey: "com.iconchanger.apiKeyQueryCounts")
        defaults.set(1, forKey: "com.iconchanger.apiQueryCount")
        defaults.set(Date(), forKey: "com.iconchanger.apiQueryResetDate")
        expect(APIUsageTracker.shared.currentCount == 1, "migrates the current-month counter for the selected key")
        useFixture(resetQuota: false) { _ in (200, ["hits": [hit("Arc")]]) }
        _ = try await request("Arc")
        expect(keyLog == ["fixture-extra"] && APIUsageTracker.shared.currentCount == 1, "local exhaustion reserves and sends the alternate key")
        do {
            _ = try await request("Arc")
            expect(false, "previously exhausted keys do not regain allowance")
        } catch APIError.rateLimitExceeded {
            expect(keyLog == ["fixture-extra"], "exhausted keys never dispatch an HTTP request")
        }

        defaults.removeObject(forKey: "com.iconchanger.apiKeyQueryCounts")
        defaults.set(0, forKey: "t2ki")
        useFixture { _ in
            keyLog == ["fixture-key"] ? (429, ["message": "Provider limit"]) : (200, ["hits": [hit("Arc")]])
        }
        _ = try await request("Arc")
        expect(keyLog == ["fixture-key", "fixture-extra"] && APIUsageTracker.shared.currentCount == 1, "provider 429 moves to a separately counted alternate key")
        defaults.set(0, forKey: "t2ki")
        expect(APIUsageTracker.shared.currentCount == 1, "the initial 429 also consumes that key's local allowance")

        useFixture { _ in (200, ["hits": [hit("Arc")]]) }
        _ = try await request("Arc", apiKey: "explicit-fixture")
        expect(keyLog == ["explicit-fixture"] && APIUsageTracker.shared.currentCount == 0, "an explicit key's estimate is isolated from the selected key")
        do {
            _ = try await request("Arc", apiKey: "explicit-fixture")
            expect(false, "explicit key does not rotate when locally exhausted")
        } catch APIError.rateLimitExceeded {
            expect(keyLog == ["explicit-fixture"], "explicit exhaustion never dispatches a managed key")
        }
    }

    private static func checkCredentialReads() async throws {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "t2e")
        defaults.set(0, forKey: "t2ki")
        defaults.set(50, forKey: "apiMonthlyLimit")
        defaults.removeObject(forKey: "com.iconchanger.apiKeyQueryCounts")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let manager = APIKeyManager()
        let tracker = APIUsageTracker(keyManager: manager)
        let controller = MyQueryRequestController(session: session, usage: tracker)

        KeychainHelper.reads = []
        APIKeyManager.migrateIfNeeded()
        expect(KeychainHelper.reads.isEmpty, "startup leaves managed Keychain items alone")
        useFixture(resetQuota: false) { _ in (200, ["hits": [hit("Arc")]]) }
        _ = try await controller.sendRequest("Arc", apiKey: "explicit")
        _ = try await controller.testAPIConnection(apiKey: "explicit")
        expect(KeychainHelper.reads.isEmpty, "explicit keys never open managed items")

        useFixture(resetQuota: false) { request in
            request.method == "POST" ? (200, ["hits": [], "totalPages": 2]) : (200, ["icons": []])
        }
        _ = try await IconSearchCoordinator.fetch(queries: ["a", "b"], extendedSearch: true) {
            try await controller.sendRequest($0)
        }
        expect(log.count == 6 && KeychainHelper.reads == [KeychainHelper.account],
               "two names, two pages and fallback use one Keychain item")
        useFixture(resetQuota: false) { _ in
            keyLog == ["fixture-key"] ? (429, ["message": "Quota"]) : (200, ["hits": [hit("Arc")]])
        }
        _ = try await controller.sendRequest("Arc")
        let stored = try manager.load()
        expect(keyLog == ["fixture-key", "fixture-extra"] && stored == KeychainHelper.fixture &&
               tracker.currentCount == 1 && KeychainHelper.reads == [KeychainHelper.account],
               "search, settings, quota and rotation share a single read for the session")
        useFixture(resetQuota: false) { _ in (200, ["hits": [hit("Arc")]]) }
        _ = try await controller.testAPIConnection()
        expect(keyLog == ["fixture-key"] && KeychainHelper.reads == [KeychainHelper.account],
               "testing the saved primary key reuses the authorized item even after rotation")
        defaults.set(false, forKey: "t2e")
        expect(stored.enabled() == ["fixture-key"], "additional keys remain inactive when disabled")
        defaults.set(true, forKey: "t2e")
        defaults.set(0, forKey: "t2ki")

        let locked = APIKeyManager()
        let blocked = MyQueryRequestController(session: session, usage: APIUsageTracker(keyManager: locked))
        KeychainHelper.reads = []
        KeychainHelper.denied = KeychainHelper.account
        useFixture(resetQuota: false) { _ in (200, ["hits": [hit("Arc")]]) }
        for _ in 0..<2 {
            do {
                _ = try await IconSearchCoordinator.fetch(queries: ["a", "b"], extendedSearch: true) {
                    try await blocked.sendRequest($0)
                }
                expect(false, "a denied key must stop a search")
            } catch APIError.keychainUnavailable {}
        }
        expect(KeychainHelper.reads == [KeychainHelper.account] && log.isEmpty,
               "no HTTP, alias retries, automatic prompts or legacy reads after denial")
        KeychainHelper.denied = nil
        _ = try locked.load(retry: true)
        _ = try await blocked.sendRequest("Arc")
        expect(KeychainHelper.reads.count == 2 && log.count == 1, "one deliberate retry resumes online search")
    }

    private static func checkMigrationAndBackups() throws {
        let suite = "IconChangerKeyTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = KeychainHelper.account
        let old = ["apiKey": Data("fixture-key".utf8), "t2k": Data(#"["fixture-extra"]"#.utf8)]
        KeychainHelper.items = old
        KeychainHelper.writes = []
        KeychainHelper.reads = []
        let manager = APIKeyManager(defaults: defaults)
        let settings = AppSettings(defaults: defaults, keyManager: manager)
        let plain = try settings.exportSettings(tier2Enabled: true)
        let ignored = try settings.importSettings(["apiKey": .string("ignored"), "t2k": .string("[]")])
        expect(plain["apiKey"] == nil && plain["t2k"] == nil && ignored == 0 && KeychainHelper.reads.isEmpty,
               "plaintext configuration does not read or write credentials")

        KeychainHelper.denied = "t2k"
        do {
            _ = try manager.load()
            expect(false, "migration cannot succeed with partial data")
        } catch APIKeyManager.AccessError.unavailable {}
        expect(KeychainHelper.items == old && KeychainHelper.writes.isEmpty && !KeychainHelper.reads.contains("apiExtraKeys"),
               "declining an old item leaves all legacy entries untouched")
        KeychainHelper.denied = nil
        KeychainHelper.rejectSave = true
        do {
            _ = try manager.load(retry: true)
            expect(false, "migration reports a failed save")
        } catch APIKeyManager.AccessError.saveFailed {}
        expect(KeychainHelper.items == old && defaults.string(forKey: "apiKey") == nil, "no plaintext recovery copy")
        KeychainHelper.rejectSave = false
        let migrated = try manager.load(retry: true)
        expect(migrated == KeychainHelper.fixture && KeychainHelper.writes == [account] &&
               old.allSatisfy { KeychainHelper.items[$0.key] == $0.value },
               "both sets migrate into one item, keeping legacy records for rollback")
        let backup = try settings.exportSettings(tier2Enabled: true, includeSensitive: true)
        expect(backup["apiKey"] == .string("fixture-key") && backup["t2k"] == .string(#"["fixture-extra"]"#),
               "password-protected export preserves the old schema")
        let imported = try settings.importSettings(["apiKey": .string("updated"), "t2k": .string(#"["a","b"]"#)], includeSensitive: true)
        let changed = try manager.load()
        expect(imported == 2 && KeychainHelper.writes == [account, account] &&
               changed == APIKeys(primary: "updated", additional: ["a","b"]), "import writes one complete combined item")
        try manager.update(primary: "other")
        let retained = try manager.load()
        expect(retained.additional == ["a","b"], "editing one field preserves other keys")
        KeychainHelper.rejectSave = true
        do {
            try manager.update(additional: ["unsaved"])
            expect(false, "write should have failed")
        } catch APIKeyManager.AccessError.saveFailed {}
        KeychainHelper.rejectSave = false
        let afterFailure = try manager.load()
        expect(afterFailure == retained, "a failed save does not poison the session cache")

        KeychainHelper.reads = []
        let nextLaunch = APIKeyManager(defaults: defaults)
        DispatchQueue.concurrentPerform(iterations: 20) { _ in
            precondition((try? nextLaunch.load()) == retained)
        }
        expect(KeychainHelper.reads == [account], "concurrent first use on the next launch reads only the combined item once")
        KeychainHelper.items[account] = Data("corrupt".utf8)
        do {
            _ = try APIKeyManager(defaults: defaults).load()
            expect(false, "corrupt combined data must not resurrect old keys")
        } catch APIKeyManager.AccessError.unavailable {}
        KeychainHelper.items[account] = nil
        let cleared = try APIKeyManager(defaults: defaults).load()
        expect(cleared == APIKeys(), "deliberate removal must not resurrect obsolete keys")

        defaults.removePersistentDomain(forName: suite)
        defaults.set("very-old-primary", forKey: "apiKey")
        KeychainHelper.items = ["apiExtraKeys": Data(#"["older-backup"]"#.utf8)]
        let legacy = APIKeyManager(defaults: defaults)
        KeychainHelper.rejectSave = true
        do {
            _ = try legacy.load()
            expect(false, "a failed consolidation must surface a save error")
        } catch APIKeyManager.AccessError.saveFailed {}
        expect(defaults.string(forKey: "apiKey") == "very-old-primary", "preserve the original until the write succeeds")
        KeychainHelper.rejectSave = false
        let migratedLegacy = try legacy.load(retry: true)
        expect(migratedLegacy == APIKeys(primary: "very-old-primary", additional: ["older-backup"]) &&
               defaults.string(forKey: "apiKey") == nil, "migrate the earliest field names without a plaintext duplicate")
        let oldBackup = AppSettings(defaults: defaults, keyManager: legacy)
        _ = try oldBackup.importSettings(["apiExtraKeys": .string(#"["older-import"]"#)], includeSensitive: true)
        let restored = try legacy.load()
        expect(restored == APIKeys(primary: "very-old-primary", additional: ["older-import"]),
               "an older encrypted archive can restore additional keys alone")
        let before = KeychainHelper.items
        do {
            _ = try oldBackup.importSettings(["apiKey": .string("should-not-be-saved"), "t2k": .string("malformed")],
                                             includeSensitive: true)
            expect(false, "malformed additional keys must fail the entire import")
        } catch is DecodingError {}
        expect(KeychainHelper.items == before, "malformed backups cannot partially replace the primary key")
        print("PASS: one Keychain item, migration, concurrent reuse, denial, retry and encrypted settings round-trip")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { failures.append(message) }
    }
}
