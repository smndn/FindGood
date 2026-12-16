import Foundation

public enum PowerConditions {
    public static var deferPrefetch: Bool {
        let process = ProcessInfo.processInfo
        return deferPrefetch(thermal: process.thermalState, lowPower: process.isLowPowerModeEnabled)
    }

    static func deferPrefetch(thermal: ProcessInfo.ThermalState, lowPower: Bool) -> Bool {
        lowPower || thermal == .serious || thermal == .critical
    }

    #if os(macOS)
    public static func beginExport() -> NSObjectProtocol {
        ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Exporting a CutGood video")
    }
    #endif
}
