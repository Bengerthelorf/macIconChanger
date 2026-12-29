//
//  Request.swift
//  IconChanger
//

import Foundation
import CoreFoundation
import CryptoKit
import os

private struct RequestKey: Hashable, Sendable {
    let query: String
    let style: IconStyle
    let explicitKey: String?
}

// MARK: - API Usage Tracker

class APIUsageTracker {
    static let shared = APIUsageTracker()

    private let legacyCountKey = "com.iconchanger.apiQueryCount"
    private let countsKey = "com.iconchanger.apiKeyQueryCounts"
    private let resetDateKey = "com.iconchanger.apiQueryResetDate"
    private let lock = NSLock()

    private let keyManager: APIKeyManager

    init(keyManager: APIKeyManager = .shared) {
        self.keyManager = keyManager
    }

    func primaryKeyForTesting() throws -> String {
        try keyManager.load().primary
    }

    private var selectedKey: String? {
        guard let keys = try? keyManager.load().enabled(), !keys.isEmpty else { return nil }
        return keys[APIKeyManager.selectedIndex % keys.count]
    }

    var currentCount: Int {
        let currentKey = selectedKey
        lock.lock()
        defer { lock.unlock() }
        let counts = currentCounts(selectedKey: currentKey)
        return currentKey.map { counts[Self.identity($0), default: 0] } ?? 0
    }

    var monthlyLimit: Int {
        let stored = UserDefaults.standard.integer(forKey: "apiMonthlyLimit")
        return stored > 0 ? stored : 50
    }

    var remaining: Int {
        max(0, monthlyLimit - currentCount)
    }

    /// Prompt outside the quota lock. Explicit connection tests never retrieve
    /// another credential and never rotate to a different key.
    func authorizeRequest(explicitKey: String?, excluding exhausted: Set<String> = []) throws -> String {
        let keys: [String]
        let explicit = explicitKey != nil
        if let explicitKey {
            keys = [explicitKey].compactMap(IconRemoteRequestPolicy.normalizedAPIKey)
        } else {
            do { keys = try keyManager.load().enabled() }
            catch { throw APIError.keychainUnavailable }
        }
        try Task.checkCancellation()
        guard !keys.isEmpty else { throw APIError.apiKeyMissing }
        lock.lock()
        defer { lock.unlock() }
        let start = explicit ? 0 : APIKeyManager.selectedIndex % keys.count
        let limit = monthlyLimit
        var counts = currentCounts(selectedKey: explicit ? nil : keys[start])
        for offset in keys.indices {
            let index = (start + offset) % keys.count
            let key = keys[index]
            guard !exhausted.contains(key) else { continue }
            let id = Self.identity(key)
            guard counts[id, default: 0] < limit else { continue }
            counts[id, default: 0] += 1
            UserDefaults.standard.set(counts, forKey: countsKey)
            if !explicit && index != start { APIKeyManager.selectedIndex = index }
            return key
        }
        throw APIError.rateLimitExceeded(used: counts[Self.identity(keys[start]), default: limit], limit: limit)
    }

    func resetCount() {
        let current = selectedKey
        lock.lock()
        defer { lock.unlock() }
        var counts = currentCounts(selectedKey: current)
        if let current { counts.removeValue(forKey: Self.identity(current)) }
        UserDefaults.standard.set(counts, forKey: countsKey)
    }

    private func currentCounts(selectedKey: String?) -> [String: Int] {
        let defaults = UserDefaults.standard
        let lastReset = defaults.object(forKey: resetDateKey) as? Date ?? .distantPast
        if !Calendar.current.isDate(lastReset, equalTo: Date(), toGranularity: .month) {
            defaults.removeObject(forKey: legacyCountKey)
            defaults.removeObject(forKey: countsKey)
            defaults.set(Date(), forKey: resetDateKey)
        }
        var counts = defaults.dictionary(forKey: countsKey) as? [String: Int] ?? [:]
        if let selectedKey, let legacyCount = defaults.object(forKey: legacyCountKey) as? Int {
            counts[Self.identity(selectedKey), default: 0] += max(0, legacyCount)
            defaults.set(counts, forKey: countsKey)
            defaults.removeObject(forKey: legacyCountKey)
        }
        return counts
    }

    private static func identity(_ key: String) -> String {
        Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
    }
}

class MyQueryRequestController {
    static let shared = MyQueryRequestController()

    private static let apiBaseURL = "https://api.macosicons.com/api"
    private static let searchHitsPerPage = 50
    private static let sufficientSearchResults = 8
    private static let testHitsPerPage = 10
    private static let backupSearchLimit = 50

    private let session: URLSession
    private let usage: APIUsageTracker
    private let logger: Logger
    private let dedup = SharedTaskPool<RequestKey, IconSearchResult>()

    private var retryCount: Int {
        UserDefaults.standard.integer(forKey: "apiRetryCount")
    }

    init(session: URLSession? = nil, usage: APIUsageTracker = .shared) {
        self.usage = usage
        self.session = session ?? MyQueryRequestController.makeSession()
        self.logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "IconChanger", category: "Network")
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.requestCachePolicy = .reloadRevalidatingCacheData
        configuration.urlCache = URLCache(
            memoryCapacity: 5 * 1024 * 1024,
            diskCapacity: 30 * 1024 * 1024,
            diskPath: "IconQueryCache"
        )
        return URLSession(configuration: configuration)
    }

    func sendRequest(_ query: String, style: IconStyle = .all, apiKey: String? = nil) async throws -> IconSearchResult {
        let query = IconSearchPolicy.normalizedQuery(query)
        guard !query.isEmpty else { return IconSearchResult(icons: []) }
        try Task.checkCancellation()

        let diagnosticsContext = DiagnosticsContext(operation: .network)
        let diagnosticsTimer = DiagnosticsTimer()
        DiagnosticsLogger.shared.log(
            .operation,
            phase: "icon_search.start",
            context: diagnosticsContext,
            details: [
                "query_length": String(query.count),
                "style": style.displayName,
                "retry_count": String(retryCount),
            ]
        )

        let key = RequestKey(query: query, style: style, explicitKey: apiKey)
        do {
            let results = try await dedup.value(for: key, onJoin: {
                DiagnosticsLogger.shared.log(
                    .step,
                    phase: "icon_search.request_deduplicated",
                    context: diagnosticsContext
                )
            }) { [self] in
                try await search(query, style: style, apiKey: apiKey)
            }
            DiagnosticsLogger.shared.log(
                .operation,
                phase: "icon_search.completed",
                context: diagnosticsContext,
                durationMilliseconds: diagnosticsTimer.elapsedMilliseconds,
                details: ["result_count": String(results.icons.count), "is_complete": String(results.isComplete)]
            )
            return results
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            DiagnosticsLogger.shared.log(
                .failure,
                phase: "icon_search.failed",
                context: diagnosticsContext,
                durationMilliseconds: diagnosticsTimer.elapsedMilliseconds,
                details: diagnosticDetails(for: error)
            )
            throw error
        }
    }

    private func diagnosticDetails(for error: Error) -> [String: String] {
        var details = DiagnosticsLogger.errorDetails(error)
        guard let apiError = error as? APIError else { return details }
        switch apiError {
        case .rateLimitExceeded(let used, let limit):
            details["error_kind"] = "rate_limit_exceeded"
            details["used"] = String(used)
            details["limit"] = String(limit)
        case .requestTimeout:
            details["error_kind"] = "request_timeout"
        case .keychainUnavailable:
            details["error_kind"] = "keychain_unavailable"
        case .apiKeyMissing:
            details["error_kind"] = "api_key_missing"
        case .httpError(let statusCode, _):
            details["error_kind"] = "http_error"
            details["http_status"] = String(statusCode)
        case .noResults:
            details["error_kind"] = "no_results"
        case .networkError:
            details["error_kind"] = "network_error"
        }
        return details
    }
    
    private func search(_ query: String, style: IconStyle, apiKey: String?) async throws -> IconSearchResult {
        let first = try await searchPage(query, style: style, page: 1, apiKey: apiKey)
        var results = IconSearchPolicy.rankAndDeduplicate(first.icons, queries: [query])
        if results.count < Self.sufficientSearchResults && first.hasAnotherPage {
            do {
                let second = try await searchPage(query, style: style, page: 2, apiKey: apiKey)
                results = IconSearchPolicy.rankAndDeduplicate(results + second.icons, queries: [query])
            } catch is CancellationError {
                throw CancellationError()
            } catch where !results.isEmpty {
                logger.debug("Returning first-page results after a later page failed")
                return IconSearchResult(
                    icons: results, isComplete: false,
                    stopsAlternateQueries: (error as? APIError)?.stopsAlternateQueries == true
                )
            }
        }

        if !results.isEmpty { return IconSearchResult(icons: results) }
        let backup = try await sendBackupRequest(query, style: style, apiKey: apiKey)
        return IconSearchResult(icons: IconSearchPolicy.rankAndDeduplicate(backup, queries: [query]))
    }

    private func searchPage(
        _ query: String, style: IconStyle, page: Int, apiKey: String?
    ) async throws -> (icons: [IconRes], hasAnotherPage: Bool) {
        var request = URLRequest(url: URL(string: "\(Self.apiBaseURL)/search")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let options: [String: Any] = [
            "hitsPerPage": Self.searchHitsPerPage,
            "page": page,
            "filters": style.filterQuery.map { [$0] } ?? [],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "searchOptions": options])

        guard let data = try await requestData(request, apiKey: apiKey),
              let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hits = response["hits"] as? [Any] else {
            throw APIError.networkError("Invalid search response: expected a hits array.")
        }
        let totalPages = Self.integer(response["totalPages"])
        let totalHits = Self.integer(response["totalHits"])
        let responseLimit = Self.integer(response["limit"]).flatMap {
            (1...Self.searchHitsPerPage).contains($0) ? $0 : nil
        } ?? Self.searchHitsPerPage
        let hasAnotherPage = totalPages.map { $0 > page }
            ?? totalHits.map { $0 > page * responseLimit }
            ?? false
        return (Self.decodeIcons(hits, style: style, requireStyleMetadata: false), hasAnotherPage)
    }

    private func sendBackupRequest(_ query: String, style: IconStyle, apiKey: String?) async throws -> [IconRes] {
        var components = URLComponents(string: "\(Self.apiBaseURL)/icons")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: String(Self.backupSearchLimit)),
        ]
        // Form-style decoders otherwise treat literal plus signs as spaces.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else {
            throw APIError.networkError("Invalid backup search URL")
        }

        guard let data = try await requestData(URLRequest(url: url), apiKey: apiKey, notFoundIsEmpty: true) else {
            return []
        }
        let response = try? JSONSerialization.jsonObject(with: data)
        let dictionary = response as? [String: Any]
        guard let hits = dictionary?["data"] as? [Any]
            ?? dictionary?["icons"] as? [Any]
            ?? response as? [Any] else {
            throw APIError.networkError("Invalid backup search response: expected an icons array.")
        }
        return Self.decodeIcons(hits, style: style, requireStyleMetadata: true)
    }

    private static func decodeIcons(_ hits: [Any], style: IconStyle, requireStyleMetadata: Bool) -> [IconRes] {
        hits.compactMap { value in
            guard let hit = value as? [String: Any],
                  let name = hit["appName"] as? String ?? hit["name"] as? String,
                  let icon = (hit["icnsUrl"] as? String).flatMap(URL.init(string:)),
                  let preview = (hit["lowResPngUrl"] as? String).flatMap(URL.init(string:)) else {
                return nil
            }
            if style == .liquidGlass && (requireStyleMetadata || hit["isLiquidGlass"] != nil) {
                guard let isLiquidGlass = hit["isLiquidGlass"] as? NSNumber,
                      CFGetTypeID(isLiquidGlass) == CFBooleanGetTypeID(),
                      isLiquidGlass.boolValue else {
                    return nil
                }
            }
            return IconRes(appName: name, icnsUrl: icon, lowResPngUrl: preview, downloads: integer(hit["downloads"]) ?? 0)
        }
    }

    private static func integer(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? String).flatMap(Int.init)
    }

    private func requestData(
        _ request: URLRequest, apiKey: String?, notFoundIsEmpty: Bool = false
    ) async throws -> Data? {
        var retries = 0
        var exhaustedKeys = Set<String>()
        var lastRateError: APIError?
        let maxRetries = max(0, retryCount)

        while true {
            try Task.checkCancellation()
            let key: String
            do {
                key = try usage.authorizeRequest(explicitKey: apiKey, excluding: exhaustedKeys)
            } catch let error as APIError {
                if case .rateLimitExceeded = error, let lastRateError { throw lastRateError }
                throw error
            }

            do {
                let (data, response) = try await readResponse(request, apiKey: key)
                if response.statusCode == 404 && notFoundIsEmpty { return nil }
                guard response.statusCode == 200 else {
                    let message = Self.extractAPIMessage(from: data) ?? "HTTP \(response.statusCode)"
                    throw APIError.httpError(statusCode: response.statusCode, message: message)
                }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as APIError {
                if case .httpError(statusCode: 429, _) = error, apiKey == nil {
                    exhaustedKeys.insert(key)
                    lastRateError = error
                    continue
                }
                guard !error.isNonRetryable, retries < maxRetries else { throw error }
                retries += 1
                try await Task.sleep(nanoseconds: UInt64(retries) * 500_000_000)
            }
        }
    }

    private func readResponse(_ request: URLRequest, apiKey: String) async throws -> (Data, HTTPURLResponse) {
        var request = request
        // The shared session outlives Settings. Read the timeout for each attempt.
        let timeout = UserDefaults.standard.double(forKey: "apiTimeoutSeconds")
        request.timeoutInterval = timeout > 0 && timeout.isFinite ? timeout : 15
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else {
                throw APIError.networkError("Invalid response from server")
            }
            return (data, response)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw APIError.requestTimeout
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.networkError(error.localizedDescription)
        }
    }

    func testAPIConnection(apiKey: String? = nil) async throws -> (success: Bool, iconCount: Int) {
        let diagnosticsContext = DiagnosticsContext(operation: .network)
        let diagnosticsTimer = DiagnosticsTimer()
        let testQuery = "test_api_connection"
        logger.debug("Testing API connectivity.")
        DiagnosticsLogger.shared.log(
            .operation,
            phase: "api_connection_test.start",
            context: diagnosticsContext,
            details: ["using_explicit_key": String(apiKey != nil)]
        )

        do {
            let urlString = "\(Self.apiBaseURL)/search"
            guard let URL = URL(string: urlString) else {
                throw NSError(domain: "IconChanger", code: 1001, userInfo: [NSLocalizedDescriptionKey: "Invalid API endpoint URL"])
            }

            var request = URLRequest(url: URL)
            request.httpMethod = "POST"

            guard let resolvedKey = IconRemoteRequestPolicy.normalizedAPIKey(
                try apiKey ?? usage.primaryKeyForTesting()
            ) else {
                throw NSError(domain: "IconChanger", code: 1002, userInfo: [NSLocalizedDescriptionKey: "API key not provided"])
            }

            request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        
            let bodyObject: [String: Any] = [
                "query": testQuery,
                "searchOptions": [
                    "hitsPerPage": Self.testHitsPerPage,
                    "page": 1,
                    "sort": ["timeStamp:desc"]
                ]
            ]
        
            let jsonData = try JSONSerialization.data(withJSONObject: bodyObject, options: [])
            request.httpBody = jsonData

            let key = try usage.authorizeRequest(explicitKey: resolvedKey)
            let (data, httpResponse) = try await readResponse(request, apiKey: key)

            if httpResponse.statusCode != 200 {
                let message = Self.extractAPIMessage(from: data) ?? "HTTP \(httpResponse.statusCode)"
                throw NSError(domain: "IconChanger", code: httpResponse.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
        
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let hits = json["hits"] as? [Any] else {
                throw NSError(domain: "IconChanger", code: 1004,
                              userInfo: [NSLocalizedDescriptionKey: "Invalid API response format"])
            }

            let iconCount = hits.count
            DiagnosticsLogger.shared.log(
                .operation,
                phase: "api_connection_test.completed",
                context: diagnosticsContext,
                durationMilliseconds: diagnosticsTimer.elapsedMilliseconds,
                details: [
                    "http_status": String(httpResponse.statusCode),
                    "result_count": String(iconCount),
                ]
            )
            return (true, iconCount)
        } catch {
            var details = DiagnosticsLogger.errorDetails(error)
            let nsError = error as NSError
            if (100...599).contains(nsError.code) {
                details["http_status"] = String(nsError.code)
            }
            DiagnosticsLogger.shared.log(
                .failure,
                phase: "api_connection_test.failed",
                context: diagnosticsContext,
                durationMilliseconds: diagnosticsTimer.elapsedMilliseconds,
                details: details
            )
            throw error
        }
    }
    
    private static func extractAPIMessage(from data: Data) -> String? {
        guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return response["message"] as? String ?? response["statusMessage"] as? String
    }
}
