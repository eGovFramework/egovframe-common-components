import Testing
import Foundation
@testable import MaruWorkbench

struct ProviderRetryTests {
    let now = Date(timeIntervalSince1970: 784111777) // Sun, 06 Nov 1994 08:49:37 GMT

    @Test func deltaSeconds() {
        #expect(ProviderRetry.seconds("120", now: now) == 120)
        #expect(ProviderRetry.seconds("  0042 \t", now: now) == 42)
        #expect(ProviderRetry.seconds("31536000", now: now) == 31_536_000)
    }

    @Test func futureAndPastDates() {
        #expect(ProviderRetry.seconds("Sun, 06 Nov 1994 08:50:37 GMT", now: now) == 60)
        #expect(ProviderRetry.seconds(" Sun, 06 Nov 1994 08:50:37 GMT ", now: now) == 60)
        #expect(ProviderRetry.seconds("Sun, 06 Nov 1994 08:48:37 GMT", now: now) == 0)
        #expect(ProviderRetry.seconds("Sun, 06 Nov 1994 08:49:37 GMT", now: now) == 0)
    }

    @Test func excessiveValues() {
        #expect(ProviderRetry.seconds("31536001", now: now) == nil)
        #expect(ProviderRetry.seconds("99999999999999999999999", now: now) == nil)
        #expect(ProviderRetry.seconds("Mon, 06 Nov 1995 08:49:37 GMT", now: now) == 31_536_000)
        #expect(ProviderRetry.seconds("Mon, 06 Nov 1995 08:49:38 GMT", now: now) == nil)
    }

    @Test func malformedValues() {
        for bad in [nil, "", "   ", "1.5", "1e3", "-1", "+1", "abc", "１２", "12 s",
                    "Sunday, 06-Nov-94 08:49:37 GMT", "Sun, 32 Nov 1994 08:49:37 GMT"] {
            #expect(ProviderRetry.seconds(bad, now: now) == nil)
        }
    }
}
