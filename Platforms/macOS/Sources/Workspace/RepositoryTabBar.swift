import AppKit
import SwiftUI

struct RepositoryTabBar: View {
    static let height: CGFloat = 36
    let tabs: RepositoryTabs
    @State private var hoveredTab: UUID?
    private let tabSpacing: CGFloat = 4
    private let minimumTabWidth: CGFloat = 148

    var body: some View {
        HStack(spacing: 4) {
            Picker("Repository View", selection: Binding(
                get: { tabs.selected.mode },
                set: { tabs.switchToMode($0) }
            )) {
                ForEach(RepositoryBrowseMode.allCases, id: \.self) { mode in
                    Text(mode.titleResource).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.trailing, 5)
            .accessibilityIdentifier("repositoryBrowseMode")

            tabStrip
            Button { tabs.add(mode: AppPreferences.initialRepositoryView()) } label: {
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
        .padding(.horizontal, 9)
        .frame(height: Self.height)
        .background(.bar, ignoresSafeAreaEdges: [])
        .background(RepositoryTabShortcuts(tabs: tabs))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Tabs"))
        .accessibilityIdentifier("repositoryTabBar")
    }

    private var tabStrip: some View {
        GeometryReader { geometry in
            let count = CGFloat(tabs.items.count)
            let width = (geometry.size.width - (count - 1) * tabSpacing) / count

            if width >= minimumTabWidth {
                HStack(spacing: tabSpacing) {
                    tabButtons(width: width)
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: tabSpacing) {
                            tabButtons(width: minimumTabWidth)
                        }
                    }
                    .scrollIndicators(.never)
                    .onChange(of: tabs.selected.id, initial: true) { _, id in proxy.scrollTo(id) }
                }
            }
        }
    }

    private func tabButtons(width: CGFloat) -> some View {
        ForEach(tabs.items) { tab in
            tabButton(tab)
                .frame(width: width)
                .id(tab.id)
        }
    }

    private func tabButton(_ tab: RepositoryTab) -> some View {
        let isSelected = tab.id == tabs.selected.id
        let isHovered = hoveredTab == tab.id
        let title = tabs.title(for: tab)
        return ZStack(alignment: .leading) {
            Button { tabs.select(tab) } label: {
                Text(verbatim: title)
                    .italic(tab.isPreview)
                    .font(.callout.weight(isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, tabs.canClose ? 27 : 10)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .frame(height: 28)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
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
private struct RepositoryTabShortcuts: NSViewRepresentable {
    let tabs: RepositoryTabs

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.tabs = tabs }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stopMonitoring() }

    final class MonitorView: NSView {
        var tabs: RepositoryTabs?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, (event.window ?? NSApp.keyWindow) === window,
                      window.attachedSheet == nil, tabs?.handleShortcut(event) == true else { return event }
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
