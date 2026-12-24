import Testing
@testable import AnglesiteCore

@Suite struct DependencyVersionComparatorTests {
    @Test func detectsANewerMajorVersion() {
        #expect(DependencyVersionComparator.isNewer("^6.4.8", than: "^5.0.0") == true)
    }

    @Test func detectsAnOlderVersionIsNotNewer() {
        #expect(DependencyVersionComparator.isNewer("^5.0.0", than: "^6.4.8") == false)
    }

    @Test func equalVersionsAreNotNewer() {
        #expect(DependencyVersionComparator.isNewer("^6.4.8", than: "^6.4.8") == false)
    }

    @Test func toleratesDifferentRangePrefixCharacters() {
        #expect(DependencyVersionComparator.isNewer("~4.0.0", than: ">=3.9.9") == true)
    }

    @Test func treatsAMissingPatchComponentAsZero() {
        #expect(DependencyVersionComparator.isNewer("^6.4", than: "^6.4.8") == false)
        #expect(DependencyVersionComparator.isNewer("^6.5", than: "^6.4.8") == true)
    }

    @Test func toleratesAPreReleaseSuffixOnTheLastComponent() {
        #expect(DependencyVersionComparator.isNewer("^6.4.8-beta.1", than: "^6.4.7") == true)
    }

    /// The template pins its `@dwk` packages to pre-releases, and moves them to the release later.
    @Test func ordersPreReleasesAsSemverDoes() {
        let ordered = [
            "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta.9", "1.0.0-beta.18", "^1.0.0", "1.0.1-beta.1",
        ]
        for (older, newer) in zip(ordered, ordered.dropFirst()) {
            #expect(DependencyVersionComparator.isNewer(newer, than: older) == true, "\(newer) > \(older)")
            #expect(DependencyVersionComparator.isNewer(older, than: newer) == false, "\(older) > \(newer)")
        }
        #expect(DependencyVersionComparator.isNewer("1.0.0-beta.18", than: "1.0.0-beta.18") == false)
        #expect(DependencyVersionComparator.isNewer("5.20261210.1", than: "5.20261209.1") == true)
    }

    @Test func isNilWhenEitherSideHasNoParseableVersion() {
        #expect(DependencyVersionComparator.isNewer("*", than: "^6.4.8") == nil)
        #expect(DependencyVersionComparator.isNewer("^6.4.8", than: "workspace:*") == nil)
        #expect(DependencyVersionComparator.isNewer("latest", than: "next") == nil)
    }
}
