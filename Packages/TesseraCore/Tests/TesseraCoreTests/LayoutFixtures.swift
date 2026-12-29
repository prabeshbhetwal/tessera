import CoreGraphics
import Foundation
import TesseraCore

/// Two displays and a few windows for the named layout and Restore My Desk tests.
enum LayoutFixtures {
    static let main = display(1, CGRect(x: 0, y: 0, width: 1600, height: 1000))
    static let side = display(2, CGRect(x: 1600, y: 0, width: 1200, height: 900))
    static let running: Set<String> = ["editor", "browser", "mail", "notes"]

    /// Every test process started at 100 unless a test says otherwise.
    static let starts: [Int32: Double] = [10: 100, 50: 100, 51: 100]

    static func display(_ serial: UInt32, _ frame: CGRect, gap: Double = 8, padding: Double = 8,
                        dock: CGFloat = 0) -> DisplayContext {
        let visible = CGRect(x: frame.minX, y: frame.minY + dock, width: frame.width, height: frame.height - dock)
        return DisplayContext(id: DisplayID(vendor: 1, model: 2, serial: serial, uuid: nil), frame: frame,
                              visibleFrame: visible,
                              range: ColumnRange(minCols: 1, maxCols: 4, defaultCols: 2, maxRows: 2, isPortrait: false),
                              profile: DisplayProfile(columns: 2, gap: gap, padding: padding))
    }

    static func half(_ action: WindowAction, _ display: DisplayContext) -> CGRect {
        GridGeometry.frame(for: action, display: display, current: .zero)
    }

    static func window(_ app: String, _ id: UInt32, _ frame: CGRect, pid: Int32 = 10) -> OpenWindow {
        OpenWindow(bundleID: app, identity: OpenWindow.Identity(pid: pid, windowID: id), frame: frame)
    }

    static func place(_ app: String, _ frame: CGRect, _ display: DisplayContext) -> WindowPlace {
        WindowPlace(bundleID: app, frame: frame, on: display)!
    }

    static func saved(_ app: String, _ id: UInt32?, _ frame: CGRect, _ display: DisplayContext,
                      pid: Int32 = 10, started: Double = 100) -> SavedDesk.Window {
        SavedDesk.Window(place: place(app, frame, display), identity: id.map { OpenWindow.Identity(pid: pid, windowID: $0) },
                         started: started)
    }
}
