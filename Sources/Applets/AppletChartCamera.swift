import Charts
import LuaSandbox
import Spatial

nonisolated struct AppletChartCamera {
    let poseID: String?
    let isInteractive: Bool
    let initial: AppletValue

    init(_ chart: AppletNode) {
        poseID = Self.bindingID(of: chart)
        isInteractive = chart.props["camera_interactive"]?.bool ?? (poseID != nil)

        var azimuth = chart.number("camera_azimuth")
        var inclination = chart.number("camera_inclination")
        if #available(macOS 26, *) {
            let preset: Chart3DPose = switch chart.string("camera_pose") {
            case "front": .front
            case "back": .back
            case "top": .top
            case "bottom": .bottom
            case "left": .left
            case "right": .right
            default: .default
            }
            azimuth = azimuth ?? preset.azimuth.degrees
            inclination = inclination ?? preset.inclination.degrees
        }
        initial = .chartPose(azimuth: azimuth ?? 0, inclination: inclination ?? 0)
    }

    static func bindingID(of chart: AppletNode) -> String? {
        guard chart.kind == .chart, chart.number("dimension") == 3 else { return nil }
        return chart.string("camera_pose_id")
    }

    static func value(_ table: LuaTable) -> AppletValue? {
        guard let azimuth = table.fields["azimuth"]?.doubleValue, azimuth.isFinite,
              let inclination = table.fields["inclination"]?.doubleValue, inclination.isFinite else { return nil }
        return .chartPose(azimuth: azimuth, inclination: inclination)
    }

    @available(macOS 26, *)
    static func nativePose(_ value: AppletValue) -> Chart3DPose? {
        guard case .chartPose(let azimuth, let inclination) = value else { return nil }
        return .init(azimuth: .degrees(azimuth), inclination: .degrees(inclination))
    }

    static func validate(_ chart: AppletNode) throws {
        func fail(_ message: String) throws {
            throw AppletChart.Failure(message: "chart '\(chart.id)': \(message)")
        }

        if chart.props["camera_pose_id"] != nil, chart.string("camera_pose_id")?.isEmpty != false {
            try fail("camera_pose_id must be nonempty text")
        }
        if chart.props["camera_pose"] != nil,
           !["default", "front", "back", "top", "bottom", "left", "right"].contains(chart.string("camera_pose") ?? "") {
            try fail("camera_pose must be default, front, back, top, bottom, left or right")
        }
        if chart.props["camera_projection"] != nil,
           !["automatic", "orthographic", "perspective"].contains(chart.string("camera_projection") ?? "") {
            try fail("camera_projection must be automatic, orthographic or perspective")
        }
        if chart.props["camera_interactive"] != nil, chart.props["camera_interactive"]?.bool == nil {
            try fail("camera_interactive must be true or false")
        }
        for name in ["camera_azimuth", "camera_inclination"]
            where chart.props[name] != nil && chart.number(name)?.isFinite != true {
            try fail("\(name) must be a finite number of degrees")
        }
    }
}
