import Foundation
import Observation
import SwiftUI

@MainActor
@Observable final class DiffReviewStore {
    static let shared = DiffReviewStore()

    @ObservationIgnored private let maxScopes: Int
    private var viewedByScope: [String: Set<String>] = [:]
    @ObservationIgnored private var scopeOrder: [String] = []

    init(maxScopes: Int = 64) {
        self.maxScopes = max(1, maxScopes)
    }

    func isViewed(_ path: String, scope: String) -> Bool {
        viewedByScope[scope]?.contains(path) == true
    }

    func setViewed(_ viewed: Bool, path: String, scope: String) {
        var paths = viewedByScope[scope] ?? []
        if viewed {
            paths.insert(path)
        } else {
            paths.remove(path)
        }
        if paths.isEmpty {
            viewedByScope.removeValue(forKey: scope)
            scopeOrder.removeAll { $0 == scope }
            return
        }
        viewedByScope[scope] = paths
        touchScope(scope)
    }

    func viewedCount(for paths: [String], scope: String) -> Int {
        guard let viewed = viewedByScope[scope], !viewed.isEmpty else { return 0 }
        return paths.reduce(into: 0) { count, path in
            if viewed.contains(path) { count += 1 }
        }
    }

    func clear(scope: String) {
        viewedByScope.removeValue(forKey: scope)
        scopeOrder.removeAll { $0 == scope }
    }

    private func touchScope(_ scope: String) {
        scopeOrder.removeAll { $0 == scope }
        scopeOrder.append(scope)
        while scopeOrder.count > maxScopes {
            let evicted = scopeOrder.removeFirst()
            viewedByScope.removeValue(forKey: evicted)
        }
    }
}

extension EnvironmentValues {
    @Entry var diffReviewScope: String? = nil
}
