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
