import Testing
@testable import FoldGit

@MainActor
struct DiffReviewStoreTests {
    @Test func tracksViewedFilesAndCountsPerScope() {
        let store = DiffReviewStore(maxScopes: 4)
        let scopeA = "/repo#abc111"
        let scopeB = "/repo#def222"

        store.setViewed(true, path: "a.swift", scope: scopeA)
        store.setViewed(true, path: "b.swift", scope: scopeA)
        #expect(store.isViewed("a.swift", scope: scopeA))
        #expect(!store.isViewed("a.swift", scope: scopeB))
        #expect(store.viewedCount(for: ["a.swift", "b.swift", "c.swift"], scope: scopeA) == 2)

        store.setViewed(false, path: "a.swift", scope: scopeA)
        #expect(!store.isViewed("a.swift", scope: scopeA))
        #expect(store.viewedCount(for: ["a.swift", "b.swift", "c.swift"], scope: scopeA) == 1)

        store.clear(scope: scopeA)
        #expect(store.viewedCount(for: ["a.swift", "b.swift"], scope: scopeA) == 0)
    }

    @Test func evictsLeastRecentlyUsedScopeWhenCapacityExceeded() {
        let store = DiffReviewStore(maxScopes: 2)
        store.setViewed(true, path: "one.swift", scope: "s1")
        store.setViewed(true, path: "two.swift", scope: "s2")
        // Touch s1 so s2 becomes LRU.
        store.setViewed(true, path: "one-again.swift", scope: "s1")
        store.setViewed(true, path: "three.swift", scope: "s3")

        #expect(store.isViewed("one.swift", scope: "s1"))
        #expect(store.isViewed("three.swift", scope: "s3"))
        #expect(!store.isViewed("two.swift", scope: "s2"))
    }
}
