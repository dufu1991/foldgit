import AppKit
import SwiftUI

enum RepositoryTabBarMetrics {
    static let height: CGFloat = 42
}

struct RepositoryTabBar<TabMenu: View>: View {
    let newTab: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    let tabs: RepositoryTabs
    let tabMenu: (RepositoryTab) -> TabMenu
    @State private var hoveredTab: UUID?
    private let tabSpacing: CGFloat = 4
    private let minimumTabWidth: CGFloat = 148
    private let maximumTabWidth: CGFloat = 220

    init(newTab: @escaping () -> Void, tabs: RepositoryTabs,
         @ViewBuilder tabMenu: @escaping (RepositoryTab) -> TabMenu = { _ in EmptyView() }) {
        self.newTab = newTab
        self.tabs = tabs
        self.tabMenu = tabMenu
    }

    var body: some View {
        HStack(spacing: 4) {
            tabStrip
                .frame(maxWidth: CGFloat(tabs.visibleTabs.count) * (maximumTabWidth + tabSpacing) - tabSpacing)
            Button(action: newTab) {
                Image(systemName: "plus")
                    .font(.callout.weight(.medium))
                    .frame(width: 28, height: 28)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.75), in: Circle())
                    .overlay { Circle().strokeBorder(.quaternary, lineWidth: 1).allowsHitTesting(false) }
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("New Tab"))
            .accessibilityIdentifier("newRepositoryTab")
            .help(Text("New Tab"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: RepositoryTabBarMetrics.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Tabs"))
        .accessibilityIdentifier("repositoryTabBar")
    }

    private var tabStrip: some View {
        GeometryReader { geometry in
            let count = CGFloat(tabs.visibleTabs.count)
            let width = (geometry.size.width - (count - 1) * tabSpacing) / count

            if width >= minimumTabWidth {
                HStack(spacing: tabSpacing) {
                    tabButtons(width: width)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: tabSpacing) {
                            tabButtons(width: min(minimumTabWidth, geometry.size.width))
                        }
                    }
                    .scrollIndicators(.never)
                    .onChange(of: tabs.selected.id, initial: true) { _, id in proxy.scrollTo(id) }
                }
            }
        }
    }

    private func tabButtons(width: CGFloat) -> some View {
        ForEach(tabs.visibleTabs) { tab in
            tabButton(tab)
                .frame(width: width)
                .contentShape(Rectangle())
                .contextMenu {
                    tabMenu(tab)
                    if tabs.canClose {
                        if tab.filePath != nil { Divider() }
                        Button("Close Tab", systemImage: "xmark") { tabs.close(tab) }
                    }
                }
                .id(tab.id)
        }
    }

    private func tabButton(_ tab: RepositoryTab) -> some View {
        let isSelected = tab.id == tabs.selected.id
        let isHovered = hoveredTab == tab.id
        let title = tabs.title(for: tab)
        return ZStack(alignment: .leading) {
            Button { tabs.select(tab) } label: {
                HStack(spacing: 5) {
                    if let path = tab.filePath {
                        Image(nsImage: FileIconTheme.bundled.image(filePath: path, isDark: colorScheme == .dark))
                            .resizable().scaledToFit().frame(width: 15, height: 15)
                    }
                    Text(verbatim: title)
                        .italic(tab.isPreview)
                        .font(.callout.weight(isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.leading, 26)
                .padding(.trailing, 10)
                .frame(maxWidth: .infinity, alignment: .center)
                .frame(height: 28)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                tabs.keepPreview(tab)
            })
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(tab.isPreview ? Text("Preview Tab") : Text(verbatim: ""))
            .accessibilityIdentifier("repositoryTab")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help(Text(verbatim: tab.mode == .files ? tab.filePath ?? title : title))
            if tabs.canClose && (isSelected || isHovered) {
                Button { tabs.close(tab) } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 22)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .padding(.leading, 5)
                .accessibilityLabel(Text("Close Tab"))
                .help(Text("Close Tab"))
            }
        }
        .background {
            Capsule().fill(isSelected ? Color(nsColor: .controlBackgroundColor).opacity(0.85)
                           : Color.primary.opacity(isHovered ? 0.05 : 0))
        }
        .overlay {
            if isSelected {
                Capsule().strokeBorder(.quaternary, lineWidth: 1).allowsHitTesting(false)
            }
        }
        .onHover { hovering in
            if hovering { hoveredTab = tab.id }
            else if hoveredTab == tab.id { hoveredTab = nil }
        }
    }
}

/// Route repository tab shortcuts before AppKit handles window closing or focus traversal.
struct RepositoryTabShortcuts: NSViewRepresentable {
    let tabs: RepositoryTabs

    let newTab: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) {
        view.tabs = tabs
        view.newTab = newTab
    }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stopMonitoring() }

    final class MonitorView: NSView {
        var tabs: RepositoryTabs?
        var newTab: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, (event.window ?? NSApp.keyWindow) === window,
                      window.attachedSheet == nil, let newTab, tabs?.handleShortcut(event, newTab: newTab) == true else { return event }
                return nil
            }
        }

        func stopMonitoring() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
