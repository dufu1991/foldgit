import AppKit
import FoldGitCore
import SwiftUI

struct ErrorTextSheet: View {
    @Binding var error: Error?
    var operation: LocalizedStringResource = "Error"
    @Environment(\.folder) private var directory
    @Environment(\.openCommandLog) private var openCommandLog

    private var reasonText: String {
        (error as? OperationFailure)?.reason ?? error?.localizedDescription ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: (error as? OperationFailure)?.operation ?? String(localized: operation))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .center)
            if let directory = (error as? OperationFailure)?.directory {
                Text(verbatim: directory.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            Text("Failure Reason")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
            ScrollView {
                Text(verbatim: reasonText)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(reasonText, forType: .string)
                }
                .disabled(reasonText.isEmpty)
                .accessibilityIdentifier("copyErrorReasonButton")
                if let failure = (error as? OperationFailure)?.gitFailure ?? error as? GitExecutionError, let id = failure.commandLogID,
                   let source = failure.directory, let directory, let openCommandLog,
                   RepositoryLocation.canonical(source) == RepositoryLocation.canonical(directory) {
                    Button("View Log") {
                        error = nil
                        openCommandLog(id)
                    }
                }
                Spacer()
                Button("OK") {
                    error = nil
                }
                .keyboardShortcut(.defaultAction)
                .background {
                    // Escape dismisses through this invisible cancel button, without taking layout space.
                    Button("Cancel") { error = nil }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding()
        .frame(minWidth: 480, idealWidth: 600, maxWidth: 960, minHeight: 240, idealHeight: 360, maxHeight: 720)
        .presentationSizing(.fitted)
        .background(Color(NSColor.textBackgroundColor))
    }
}

#Preview {
    @Previewable @State var error: Error? = GitExecutionError(description: "Hello")

    ErrorTextSheet(error: $error)
}

#Preview {
    @Previewable @State var error: Error? = GitExecutionError(description: """
Swift’s enumerations are well suited to represent simple errors. Create an enumeration that conforms to the Error protocol with a case for each possible error. If there are additional details about the error that could be helpful for recovery, use associated values to include that information.
The following example shows an IntParsingError enumeration that captures two different kinds of errors that can occur when parsing an integer from a string: overflow, where the value represented by the string is too large for the integer data type, and invalid input, where nonnumeric characters are found within the input.
""")

    ErrorTextSheet(error: $error)
}
