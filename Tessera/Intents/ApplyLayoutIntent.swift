import AppIntents
import TesseraCore

struct ApplyLayoutIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply Layout"
    static let description = IntentDescription("Moves open windows to their places in a layout you saved. It doesn’t open or close anything.")
    static let openAppWhenRun = false

    @Parameter(title: "Layout", optionsProvider: LayoutNameOptionsProvider()) var name: String

    static var parameterSummary: some ParameterSummary { Summary("Apply the \(\.$name) layout") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let command = Command.applyLayout(name: name)
        let result = try await IntentRunner.run(command)
        return .result(dialog: "\(result.message ?? command.summary)")
    }
}
