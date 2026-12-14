import SwiftUI

extension View {
    func errorSheet(_ error: Binding<Error?>, operation: LocalizedStringResource) -> some View {
        sheet(isPresented: Binding(
            get: { error.wrappedValue != nil },
            set: { if !$0 { error.wrappedValue = nil } }
        )) {
            ErrorTextSheet(error: error, operation: operation)
        }
    }
}

/// Reserve the indicator's space without flashing a spinner for a fast operation.
/// The enclosing conditional removes this view and cancels the delay on completion.
struct DelayedProgressView: View {
    @State private var visible = false

    var body: some View {
        Color.clear
            .frame(width: 16, height: 16)
            .overlay {
                if visible { ProgressView().controlSize(.small) }
            }
            .allowsHitTesting(false)
            .task {
                try? await Task.sleep(for: .milliseconds(150))
                if !Task.isCancelled { visible = true }
            }
    }
}
