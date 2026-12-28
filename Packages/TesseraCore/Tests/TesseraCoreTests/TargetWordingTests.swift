import Testing
@testable import TesseraCore

/// PRO-28: Cycles Live Preview names right-relative columns the way the editor's steppers do.
@Suite struct TargetWordingTests {
    @Test(arguments: [
        (Target.span(columns: -1...(-1), band: .full), "Column 1 from the right"),
        (.span(columns: -2...(-1), band: .full), "Columns 2 from the right to 1 from the right"),
        (.span(columns: -3...2, band: .top), "Columns 3 from the right to 2, top"),
        (.span(columns: 1...1, band: .full), "Column 1"),
        (.span(columns: 1...2, band: .bottom), "Columns 1…2, bottom"),
        (.action(.rightHalf), "Right half"),
    ])
    func previewSummaryReadsRightRelativeColumns(target: Target, expected: String) {
        #expect(target.previewSummary == expected)
    }

    /// The default right cycle: wording changes, geometry and the stored steps do not.
    @Test func defaultRightCycleKeepsItsSteps() throws {
        let right = try #require(TesseraSettings.defaults.cycles.first { $0.name == "right" })
        #expect(right.steps.map(\.previewSummary) == ["Right half", "Column 1 from the right",
                                                       "Columns 2 from the right to 1 from the right"])
        #expect(right.steps == [.action(.rightHalf), .span(columns: -1...(-1), band: .full),
                                .span(columns: -2...(-1), band: .full)])
    }

    @Test func portraitSpansReadAsRows() {
        #expect(ColumnSpan(columns: 0...0, band: .top).rowSummary == "Row 1")
        #expect(ColumnSpan(columns: 1...2, band: .full).rowSummary == "Rows 2…3")
    }
}
