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
        #expect(projection.canMove)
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
        #expect(!projection.canMove)
        projection.ascending = false
        #expect(projection.entries == [ten, two, other])
        projection.sort = .manual
        #expect(projection.entries == original)
        projection.query = "project"
        #expect(!projection.canMove)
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

    @Test func manualChildReorderPreservesInfrequentSlotsAndSurvivesDiscovery() {
        let newer = WorkspaceEntry(url: api.url.deletingLastPathComponent().appendingPathComponent("new"))
        let reordered = SidebarOrganization.moving([api, web], in: [api, other, web], from: IndexSet(integer: 0), to: 2)
        #expect(reordered == [web, other, api])
        let group = WorkspaceEntry(url: api.url.deletingLastPathComponent(), children: [web, api])
        let discovered = WorkspaceEntry(url: group.url, children: [api, newer, web])
        #expect(group.mergingDiscovery(discovered).children == [web, api, newer])
    }

    @Test func manualGroupReorderMovesWholeGroupAcrossTopLevelEntries() throws {
        var group = WorkspaceEntry.group(name: "Work", repositories: [web, api])
        group.setInfrequent(true, repository: api)
        let empty = WorkspaceEntry.group(name: "Empty")
        let original = [group, other, empty]
        var projection = SidebarOrganization(folders: original, names: RepositoryDisplayNames())
        let moved = try #require(projection.movingGroup(group.identity, relativeTo: empty.identity, after: true))
        #expect(moved == [other, empty, group])
        #expect(try JSONDecoder().decode([WorkspaceEntry].self, from: JSONEncoder().encode(moved)) == moved)

        projection = SidebarOrganization(folders: moved, names: RepositoryDisplayNames())
        #expect(projection.movingGroup(group.identity, relativeTo: other.identity, after: false) == original)
        #expect(projection.movingGroup(group.identity, relativeTo: group.identity, after: false) == nil)
        #expect(projection.movingGroup(other.identity, relativeTo: empty.identity, after: true) == nil)
        projection.query = "Work"
        #expect(projection.movingGroup(group.identity, relativeTo: other.identity, after: false) == nil)
        projection.query = ""
        projection.sort = .name
        #expect(projection.movingGroup(group.identity, relativeTo: other.identity, after: false) == nil)
    }

    @Test func droppingOnARepositoryMovesUngroupedAndGroupedRepositoriesIntoItsGroup() throws {
        let standalone = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/standalone"))
        var source = WorkspaceEntry.group(name: "Source", repositories: [api, web])
        source.setInfrequent(true, repository: api)
        let target = WorkspaceEntry.group(name: "Target", repositories: [other])
        let projection = SidebarOrganization(folders: [source, standalone, target], names: RepositoryDisplayNames())

        let moved = try #require(projection.placingRepositories([api.identity, standalone.identity],
                                                                relativeTo: other.identity, in: target.identity, after: false))
        #expect(moved.map(\.identity) == [source.identity, target.identity])
        #expect(moved[0].repositories == [web])
        #expect(moved[1].frequentRepositories == [standalone, other])
        #expect(moved[1].infrequentRepositories == [api])
    }

    @Test func repositoryDropsRetainManualTopLevelAndInGroupOrdering() throws {
        let standalone = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/standalone"))
        let group = WorkspaceEntry.group(name: "Work", repositories: [api, web])
        let projection = SidebarOrganization(folders: [other, group, standalone], names: RepositoryDisplayNames())
        let root = try #require(projection.placingRepositories([standalone.identity], relativeTo: other.identity,
                                                                in: nil, after: false))
        #expect(root == [standalone, other, group])
        let grouped = try #require(projection.placingRepositories([web.identity], relativeTo: api.identity,
                                                                   in: group.identity, after: false))
        #expect(grouped[1].repositories == [web, api])
    }

    @Test func groupedRowsAcceptMembershipChangesInSortedAndFilteredLists() throws {
        let source = WorkspaceEntry.group(name: "Source", repositories: [api])
        let target = WorkspaceEntry.group(name: "Target", repositories: [other, web])
        var projection = SidebarOrganization(folders: [source, target], names: RepositoryDisplayNames(), sort: .name)
        for (sort, query) in [(SidebarSort.name, ""), (.manual, "i")] {
            projection.sort = sort
            projection.query = query
            let moved = try #require(projection.placingRepositories([api.identity], relativeTo: other.identity,
                                                                    in: target.identity, after: false))
            #expect(moved[0].repositories.isEmpty)
            #expect(moved[1].repositories == [other, web, api])
            #expect(projection.placingRepositories([web.identity], relativeTo: other.identity,
                                                    in: target.identity, after: false) == nil)
        }
    }

    @Test func selectedDestinationRowStillAcceptsRepositoriesFromAnotherGroup() throws {
        let source = WorkspaceEntry.group(name: "Source", repositories: [api])
        let target = WorkspaceEntry.group(name: "Target", repositories: [other, web])
        let projection = SidebarOrganization(folders: [source, target], names: RepositoryDisplayNames())
        let moved = try #require(projection.placingRepositories([api.identity, other.identity],
                                                                relativeTo: other.identity, in: target.identity, after: true))
        #expect(moved[0].repositories.isEmpty)
        #expect(moved[1].repositories == [other, web, api])
    }

    @MainActor
    @Test func dragFeedbackClearsAcrossTargetsAndIgnoresLateUpdatesAfterEnding() {
        let feedback = SidebarDragFeedback()
        let first = SidebarDragFeedback.Target()
        let second = SidebarDragFeedback.Target()

        feedback.begin()
        feedback.show(.edge(.bottom), at: first)
        #expect(first.placement == .edge(.bottom))
        feedback.show(.inside, at: second)
        feedback.clear(first)
        #expect(first.placement == nil)
        #expect(second.placement == .inside)

        feedback.finish()
        feedback.show(.edge(.top), at: second)
        #expect(second.placement == nil)
        feedback.begin()
        feedback.show(.edge(.top), at: second)
        #expect(second.placement == .edge(.top))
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
