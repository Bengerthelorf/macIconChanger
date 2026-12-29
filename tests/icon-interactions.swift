import Foundation

@main
enum IconInteractionTests {
    static func main() {
        assertEqual(
            IconFetchInteractionPolicy.action(
                for: .viewAppeared,
                automaticallyLoadIcons: true,
                hasRequestedIcons: false
            ),
            .loadAllowingCache,
            "opening an app should load icons by default"
        )
        assertEqual(
            IconFetchInteractionPolicy.action(
                for: .viewAppeared,
                automaticallyLoadIcons: false,
                hasRequestedIcons: false
            ),
            .none,
            "opening an app must wait when automatic loading is disabled"
        )
        assertEqual(
            IconFetchInteractionPolicy.action(
                for: .viewAppeared,
                automaticallyLoadIcons: true,
                hasRequestedIcons: true
            ),
            .none,
            "a repeated appearance must not load icons twice"
        )
        assertEqual(
            IconFetchInteractionPolicy.action(
                for: .styleChanged,
                automaticallyLoadIcons: true,
                hasRequestedIcons: false
            ),
            .loadAllowingCache,
            "changing style should load icons when automatic loading is enabled"
        )
        assertEqual(
            IconFetchInteractionPolicy.action(
                for: .styleChanged,
                automaticallyLoadIcons: false,
                hasRequestedIcons: false
            ),
            .none,
            "changing style must wait when automatic loading is disabled"
        )
        assertEqual(
            IconFetchInteractionPolicy.action(
                for: .localIconChanged,
                automaticallyLoadIcons: true,
                hasRequestedIcons: true
            ),
            .none,
            "applying an icon must not refresh remote results"
        )
        assertEqual(
            IconFetchInteractionPolicy.action(
                for: .userRequestedLoad,
                automaticallyLoadIcons: false,
                hasRequestedIcons: false
            ),
            .loadAllowingCache,
            "the load button must work when automatic loading is disabled"
        )
        assertEqual(
            IconFetchInteractionPolicy.action(
                for: .userRequestedRefresh,
                automaticallyLoadIcons: false,
                hasRequestedIcons: true
            ),
            .refreshFromNetwork,
            "the refresh button must explicitly request fresh results"
        )
        assertTrue(
            IconFetchInteractionPolicy.defaultAutomaticallyLoadIcons,
            "automatic icon loading must default to enabled"
        )
        for event in [IconFetchInteractionEvent.viewAppeared, .styleChanged] {
            assertEqual(IconFetchInteractionPolicy.action(
                for: event, automaticallyLoadIcons: true, hasRequestedIcons: false, requiresExplicitSearch: true
            ), .none, "system app browsing should not use the search allowance")
        }
        assertEqual(IconFetchInteractionPolicy.action(
            for: .userRequestedLoad, automaticallyLoadIcons: true, hasRequestedIcons: false, requiresExplicitSearch: true
        ), .loadAllowingCache, "explicit system app searches should still use the cache")
        assertEqual(
            IconRemoteRequestPolicy.normalizedAPIKey("  usable-key \n"),
            "usable-key",
            "API keys should be normalized before use"
        )
        assertEqual(
            IconRemoteRequestPolicy.normalizedAPIKey(" \n\t"),
            nil,
            "a missing API key must stop before usage is recorded"
        )

        assertTrue(
            IconApplicationPolicy.shouldRecordHistory(source: .local),
            "new local icons should be recorded"
        )
        assertTrue(
            IconApplicationPolicy.shouldRecordHistory(source: .remote),
            "new remote icons should be recorded"
        )
        assertTrue(
            IconApplicationPolicy.shouldRecordHistory(source: .favorite),
            "favorites should remain normal icon applications"
        )
        assertFalse(
            IconApplicationPolicy.shouldRecordHistory(source: .history),
            "reusing a history entry must not create another entry"
        )

        assertFalse(DockPreviewPolicy.shouldShow(mode: "never", isDockFilter: true, isFolderFilter: false), "Never must hide the preview even in the Dock filter")
        assertTrue(DockPreviewPolicy.shouldShow(mode: "always", isDockFilter: false, isFolderFilter: false), "Always shows the preview for applications")
        assertFalse(DockPreviewPolicy.shouldShow(mode: "always", isDockFilter: false, isFolderFilter: true), "folder browsing never shows the Dock")
        checkCalendarPreview()

        try! IconWriteVerification.verify(removing: false, hasCustomIcon: true)
        try! IconWriteVerification.verify(removing: true, hasCustomIcon: false)
        for removing in [false, true] {
            do {
                try IconWriteVerification.verify(removing: removing, hasCustomIcon: removing)
                preconditionFailure("an unretained OS write must fail before committing cache/history")
            } catch is IconWriteVerification.Failure { }
            catch { preconditionFailure("unexpected verification error") }
        }

        enum ApplyFailure: Error { case denied }
        var cached = "previous-success"
        var discarded = false
        do {
            try IconApplicationTransaction.perform(
                prepare: { "candidate" },
                apply: { _ in throw ApplyFailure.denied },
                commit: { cached = $0 },
                discard: { _ in discarded = true }
            )
            preconditionFailure("a failed apply must throw")
        } catch ApplyFailure.denied { } catch { preconditionFailure("unexpected error") }
        assertEqual(cached, "previous-success", "failed writes must preserve the last successful cache")
        assertTrue(discarded, "failed writes discard staged images")
        discarded = false
        try! IconApplicationTransaction.perform(
            prepare: { "new-success" },
            apply: { _ in assertEqual(cached, "previous-success", "the candidate must stay invisible until applied") },
            commit: { cached = $0 },
            discard: { _ in discarded = true }
        )
        assertEqual(cached, "new-success", "a successful application commits the new cache")
        assertFalse(discarded, "committed images must remain available")

        print("PASS: automatic remote icon loading is configurable and history reuse is idempotent")
    }

    private static func checkCalendarPreview() {
        let systemPath = "/System/Applications/Calendar.app"
        assertTrue(DockPreviewPolicy.showsCalendarDate(path: systemPath, hasCustomIcon: false), "stock Calendar shows today")
        assertFalse(DockPreviewPolicy.showsCalendarDate(path: systemPath, hasCustomIcon: true), "a custom Calendar icon wins")
        assertFalse(DockPreviewPolicy.showsCalendarDate(path: "/Applications/Calendar.app", hasCustomIcon: false),
                    "do not replace another app with the same name")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 0, minute: 0))!
        let locale = Locale(identifier: "zh_TW")
        let label = DockPreviewPolicy.calendarLabel(for: date, calendar: calendar, locale: locale)
        assertEqual(label.weekday, "週二", "weekday uses the local calendar and locale")
        assertEqual(label.day, "29", "show the day without a localized suffix")
        let previous = DockPreviewPolicy.calendarLabel(for: date.addingTimeInterval(-1), calendar: calendar, locale: locale)
        assertEqual(previous.day, "28", "the date rolls over at local midnight")
        assertEqual(previous.weekday, "週一", "both labels change together")
        print("PASS: local date on the stock Calendar tile preserves custom and unrelated icons")
    }

    private static func assertEqual<T: Equatable>(
        _ actual: T,
        _ expected: T,
        _ message: String
    ) {
        guard actual == expected else {
            fputs("FAIL: \(message); expected \(expected), got \(actual)\n", stderr)
            exit(1)
        }
    }

    private static func assertTrue(_ value: Bool, _ message: String) {
        guard value else {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    private static func assertFalse(_ value: Bool, _ message: String) {
        assertTrue(!value, message)
    }
}
