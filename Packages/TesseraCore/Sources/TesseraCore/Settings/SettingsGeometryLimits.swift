/// Point limits shared by the Settings controls, validation and repair of older settings.
public enum SettingsGeometryLimits {
    public static let ringRadius = 20.0...150.0
    public static let ringThickness = 4.0...80.0
    public static let maxPointThreshold = 400.0
    public static let maxColumnWidth = 3000.0
    public static let maxRowHeight = 1200.0
    public static let maxBorderWidth = 10.0
    public static let maxCornerRadius = 30.0
    public static let maxSpringResponse = 0.4
}
