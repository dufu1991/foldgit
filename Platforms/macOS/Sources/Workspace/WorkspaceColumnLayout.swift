import AppKit
import QuartzCore
import SwiftUI

struct WorkspaceColumnConfiguration: NSViewRepresentable {
    var historyWidth: CGFloat
    var defaultSidebarWidth: CGFloat
    var minSidebarWidth: CGFloat
    var maxSidebarWidth: CGFloat

    func makeNSView(context: Context) -> WorkspaceColumnLayoutView {
        let view = WorkspaceColumnLayoutView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: WorkspaceColumnLayoutView, context: Context) {
        apply(to: view)
        view.configureSidebarBounds()
    }

    private func apply(to view: WorkspaceColumnLayoutView) {
        view.defaultWidth = historyWidth
        view.defaultSidebarWidth = defaultSidebarWidth
        view.minSidebarWidth = minSidebarWidth
        view.maxSidebarWidth = maxSidebarWidth
    }

    static func dismantleNSView(_ view: WorkspaceColumnLayoutView, coordinator: ()) {
        view.stopMonitoring()
    }
}

final class WorkspaceColumnLayoutView: NSView {
    var defaultWidth: CGFloat = 400
    var defaultSidebarWidth: CGFloat = 260
    var minSidebarWidth: CGFloat = 200
    var maxSidebarWidth: CGFloat = 420
    private var eventMonitor: Any?

    private weak var initializedWindow: NSWindow?

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard let window else { return }
        if initializedWindow !== window {
            if window.isKeyWindow {
                clearInitialToolbarFocus()
            } else {
                NotificationCenter.default.addObserver(self, selector: #selector(clearInitialToolbarFocus),
                                                       name: NSWindow.didBecomeKeyNotification, object: window)
            }
        }
        configureSidebarBounds()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, self.resetWidth(for: event) else { return event }
            return nil
        }
    }

    // AppKit picks the first toolbar control when the window becomes key.
    // Only clear that initial choice, never a field or a later keyboard selection.
    @objc private func clearInitialToolbarFocus() {
        guard let window, initializedWindow !== window else { return }
        initializedWindow = window
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.isKeyWindow,
                  !(window.firstResponder is NSTextView) else { return }
            window.makeFirstResponder(self)
        }
    }

    override func layout() {
        super.layout()
        configureSidebarBounds()
    }

    func configureSidebarBounds() {
        var child: NSView = self
        while let parent = child.superview {
            if let splitView = parent as? NSSplitView,
               let controller = splitView.delegate as? NSSplitViewController,
               let sidebar = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) {
                if sidebar.minimumThickness != minSidebarWidth {
                    sidebar.minimumThickness = minSidebarWidth
                }
                if sidebar.maximumThickness != maxSidebarWidth {
                    sidebar.maximumThickness = maxSidebarWidth
                }
                sidebar.canCollapse = false
                clipToolbarDivider(in: splitView, column: child)
                return
            }
            child = parent
        }
    }

    private func clipToolbarDivider(in splitView: NSSplitView, column: NSView) {
        guard let window, splitView.isVertical,
              let index = splitView.arrangedSubviews.firstIndex(of: column),
              index < splitView.arrangedSubviews.count - 1 else { return }
        let dividerRect = NSRect(x: column.frame.maxX, y: splitView.bounds.minY,
                                 width: splitView.dividerThickness, height: splitView.bounds.height)
        // Full-height split dividers can draw behind the toolbar on macOS 26.
        for divider in splitView.subviews where !splitView.arrangedSubviews.contains(divider)
            && divider.frame.width <= splitView.dividerThickness + 4
            && divider.frame.intersects(dividerRect) {
            let contentRect = divider.convert(window.contentLayoutRect, from: nil).intersection(divider.bounds)
            divider.wantsLayer = true
            let mask = CAShapeLayer()
            mask.frame = divider.bounds
            mask.path = CGPath(rect: contentRect, transform: nil)
            divider.layer?.mask = mask
        }
    }

    func stopMonitoring() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    private func resetWidth(for event: NSEvent) -> Bool {
        guard event.clickCount == 2, let window, event.window === window else { return false }
        var child: NSView = self
        while let parent = child.superview {
            if let splitView = parent as? NSSplitView, splitView.isVertical {
                let location = splitView.convert(event.locationInWindow, from: nil)
                if splitView.arrangedSubviews.count >= 2 {
                    let sidebarView = splitView.arrangedSubviews[0]
                    if !splitView.isSubviewCollapsed(sidebarView) {
                        let sidebarDivider = NSRect(x: sidebarView.frame.maxX, y: splitView.bounds.minY,
                                                    width: splitView.dividerThickness, height: splitView.bounds.height)
                        if sidebarDivider.insetBy(dx: -3, dy: 0).contains(location) {
                            let minimum = splitView.minPossiblePositionOfDivider(at: 0)
                            let maximum = splitView.maxPossiblePositionOfDivider(at: 0)
                            splitView.setPosition(min(max(defaultSidebarWidth, minimum), maximum), ofDividerAt: 0)
                            return true
                        }
                    }
                }
                if let index = splitView.arrangedSubviews.firstIndex(of: child),
                   index < splitView.arrangedSubviews.count - 1,
                   !splitView.isSubviewCollapsed(child) {
                    let divider = NSRect(x: child.frame.maxX, y: splitView.bounds.minY,
                                         width: splitView.dividerThickness, height: splitView.bounds.height)
                    if divider.insetBy(dx: -3, dy: 0).contains(location) {
                        // The pane wrapper can extend under the sidebar; measure the visible column.
                        let position = convert(bounds, to: splitView).minX + defaultWidth
                        let minimum = splitView.minPossiblePositionOfDivider(at: index)
                        let maximum = splitView.maxPossiblePositionOfDivider(at: index)
                        splitView.setPosition(min(max(position, minimum), maximum), ofDividerAt: index)
                        return true
                    }
                }
            }
            child = parent
        }
        return false
    }
}
