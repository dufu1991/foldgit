import FoldGitCore
import Foundation
import Testing
@testable import FoldGit

struct SidebarOrganizationTests {
    private let api = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/work/api"))
    private let web = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/work/web"))
    private let other = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/personal/site"))

    @Test func searchMatchesGroupOriginalNameAndAliasWithoutChangingSavedEntries() {
        var group = WorkspaceEntry(url: api.url.deletingLastPathComponent(), children: [web, api])
        group.setInfrequent(true, repository: web)
        var names = RepositoryDisplayNames()
        names.setName("客户网站", for: web)
        let original = [group, other]
        var projection = SidebarOrganization(folders: original, names: names, query: "WORK")
        #expect(projection.entries == [group])
        projection.query = "客户"
        #expect(projection.entries.first?.children == [web])
        #expect(projection.entries.first?.infrequentRepositories == [web])
        projection.query = "WEB"
        #expect(projection.entries.first?.children == [web])
        projection.query = "missing"
        #expect(projection.entries.isEmpty)
        projection.query = ""
        #expect(projection.entries == original)
    }

    @Test func namesUseNaturalOrderAndManualOrderSurvivesAutomaticSorting() {
        let ten = WorkspaceEntry(url: URL(fileURLWithPath: "/project10"))
        let two = WorkspaceEntry(url: URL(fileURLWithPath: "/project2"))
        var names = RepositoryDisplayNames()
        names.setName("project1", for: other)
        let original = [ten, two, other]
        var projection = SidebarOrganization(folders: original, names: names)
        #expect(projection.sort == .manual)
        #expect(projection.entries == original)
        projection.sort = .name
        #expect(projection.entries == [other, two, ten])
        #expect(projection.reorderingEntry(two.identity, action: .first) == nil)
        projection.ascending = false
        #expect(projection.entries == [ten, two, other])
        projection.sort = .manual
        #expect(projection.entries == original)
    }

    @Test func manualOrderMovesTopLevelRepositoriesAndGroupsBetweenRows() {
        let group = WorkspaceEntry.group(name: "Work", repositories: [web, api])
        let empty = WorkspaceEntry.group(name: "Empty")
        var projection = SidebarOrganization(folders: [group, other, empty], names: RepositoryDisplayNames())

        #expect(projection.reorderingEntry(group.identity, action: .down) == [other, group, empty])
        #expect(projection.reorderingEntry(other.identity, action: .down) == [group, empty, other])
        #expect(projection.reorderingEntry(empty.identity, action: .up) == [group, empty, other])
        #expect(projection.reorderingEntry(empty.identity, action: .first) == [empty, group, other])
        #expect(projection.reorderingEntry(group.identity, action: .last) == [other, empty, group])
        #expect(projection.reorderingEntry(group.identity, action: .up) == nil)
        #expect(projection.reorderingEntry(group.identity, action: .first) == nil)
        #expect(projection.reorderingEntry(empty.identity, action: .down) == nil)
        #expect(projection.reorderingEntry(empty.identity, action: .last) == nil)

        projection.query = "Empty"
        #expect(projection.entries == [empty])
        #expect(projection.reorderingEntry(empty.identity, action: .first) == nil)
    }

    @Test func manualOrderMovesGroupedRepositoriesWithinTheirActivitySection() {
        let docs = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/work/docs"))
        let service = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/work/service"))
        let demo = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/work/demo"))
        var group = WorkspaceEntry.group(name: "Work", repositories: [api, web, other, docs, service, demo])
        group.setInfrequent(true, repository: web)
        group.setInfrequent(true, repository: docs)
        group.setInfrequent(true, repository: demo)
        let projection = SidebarOrganization(folders: [group], names: RepositoryDisplayNames())

        var activeMoved = group
        activeMoved.children = [other, web, api, docs, service, demo]
        #expect(projection.reorderingEntry(api.identity, action: .down) == [activeMoved])
        activeMoved.children = [other, web, service, docs, api, demo]
        #expect(projection.reorderingEntry(api.identity, action: .last) == [activeMoved])

        var inactiveMoved = group
        inactiveMoved.children = [api, docs, other, web, service, demo]
        #expect(projection.reorderingEntry(docs.identity, action: .up) == [inactiveMoved])
        inactiveMoved.children = [api, demo, other, web, service, docs]
        #expect(projection.reorderingEntry(demo.identity, action: .first) == [inactiveMoved])
        #expect(projection.reorderingEntry(web.identity, action: .up) == nil)
        #expect(projection.reorderingEntry(service.identity, action: .down) == nil)

        // Canonical identity matching: non-canonical infrequent URLs still classify the child as inactive.
        let nonCanonicalWebURL = URL(fileURLWithPath: "/projects/work/web/../web")
        let canonicalGroup = WorkspaceEntry(
            url: group.url,
            children: [api, web, other, docs],
            infrequentRepositoryURLs: [nonCanonicalWebURL, docs.url]
        )
        let empty = WorkspaceEntry.group(name: "Empty")
        let canonicalProjection = SidebarOrganization(folders: [canonicalGroup, empty], names: RepositoryDisplayNames())
        #expect(canonicalProjection.manualPosition(for: web.identity)?.indices == [1, 3])
        #expect(canonicalProjection.manualPosition(for: api.identity)?.indices == [0, 2])
        #expect(canonicalProjection.manualPosition(for: empty.identity)?.indices == [0, 1])
        #expect(canonicalProjection.manualPositions[web.identity]?.indices == [1, 3])
        #expect(canonicalProjection.manualPosition(for: URL(fileURLWithPath: "/missing")) == nil)
        #expect(canonicalProjection.reorderingEntry(web.identity, action: .down) != nil)
    }

    @Test func dateSortsUseLatestChildDateStableTiesAndUnknownDatesLast() {
        let old = Date(timeIntervalSince1970: 100)
        let new = Date(timeIntervalSince1970: 200)
        let group = WorkspaceEntry(url: api.url.deletingLastPathComponent(), children: [api, web])
        let unknown = WorkspaceEntry(url: URL(fileURLWithPath: "/unknown"))
        let values = [api.identity.path: old, web.identity.path: new, other.identity.path: old]
        var projection = SidebarOrganization(folders: [other, unknown, group], names: RepositoryDisplayNames(),
                                             sort: .recentlyOpened, ascending: false,
                                             dates: SidebarDates(added: values, opened: values), modified: values)
        for mode in [SidebarSort.recentlyOpened, .recentlyAdded, .recentlyModified] {
            projection.sort = mode
            projection.ascending = false
            #expect(projection.entries == [group, other, unknown])
            projection.ascending = true
            #expect(projection.entries == [other, group, unknown])
        }
    }

    @Test func discoveryPreservesExistingOrderAndAppendsNewRepositories() {
        let newer = WorkspaceEntry(url: api.url.deletingLastPathComponent().appendingPathComponent("new"))
        let group = WorkspaceEntry(url: api.url.deletingLastPathComponent(), children: [web, api])
        let discovered = WorkspaceEntry(url: group.url, children: [api, newer, web])
        #expect(group.mergingDiscovery(discovered).children == [web, api, newer])
    }

    @Test func addedRepositoryKeepsItsExplicitGroupMembershipAndDatesPersist() throws {
        var group = WorkspaceEntry.group(name: "工作项目", repositories: [api])
        group.setInfrequent(true, repository: api)
        let added = SidebarOrganization.adding(web, to: [group, other])
        #expect(added == [web, group, other])
        #expect(SidebarOrganization.adding(web, to: added) == added)
        #expect(SidebarOrganization.adding(api, to: added) == added)
        var dates = SidebarDates()
        let first = Date(timeIntervalSince1970: 100)
        dates.register([group], now: first)
        dates.register(added, now: Date(timeIntervalSince1970: 200))
        #expect(dates.added[api.identity.path] == first)
        #expect(dates.added[web.identity.path] == Date(timeIntervalSince1970: 200))
        #expect(SidebarDates.decode(try JSONEncoder().encode(dates)) == dates)
    }
}
