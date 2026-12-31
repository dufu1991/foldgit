import AppKit
import FoldGitCore
import SwiftUI

extension Image {
    static let gitBranch = Image("git.branch")
    /// Toolbar labels drop asset-catalog symbols loaded by name, so load the same symbol through NSImage.
    static let toolbarGitBranch = Image(nsImage: NSImage(named: "git.branch") ?? NSImage())
    static let gitMark = Image("git.mark")
    static let toolbarGitMark = Image(nsImage: NSImage(named: "git.mark")?
        .withSymbolConfiguration(.init(pointSize: 16, weight: .regular)) ?? NSImage())
}

extension RepositoryBrowseMode {
    var icon: Image {
        switch self {
        case .commits: .gitMark
        case .files: Image(systemName: "folder")
        }
    }

    var toolbarIcon: Image {
        switch self {
        case .commits: .toolbarGitMark
        case .files: Image(systemName: "folder")
        }
    }
}

extension GitRef {
    var icon: Image {
        kind == .tag ? Image(systemName: "tag") : .gitBranch
    }
}
