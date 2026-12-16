import Foundation

enum PasteFallbackModel {
    static func shouldBlindPaste(focusFound: Bool, startFrontPid: Int32?, nowFrontPid: Int32?,
                                 secureInputActive: Bool, bullseyeTarget: Bool) -> Bool {
        !focusFound && startFrontPid != nil && startFrontPid == nowFrontPid
            && !secureInputActive && !bullseyeTarget
    }
}
