import SwiftUI

enum RecordingStatus: String {
    case recording
    case idle
    case transcribing
    case transcribed
    case summarizing
    case summarized
    case error

    var label: String {
        switch self {
        case .recording:   return "録音中"
        case .idle:        return "未処理"
        case .transcribing:return "文字起こし中"
        case .transcribed: return "文字起こし済み"
        case .summarizing: return "要約中"
        case .summarized:  return "要約済み"
        case .error:       return "エラー"
        }
    }

    var color: Color {
        switch self {
        case .recording:    return MPMMTheme.danger
        case .idle:         return MPMMTheme.idle
        case .transcribing: return MPMMTheme.accent
        case .transcribed:  return MPMMTheme.success
        case .summarizing:  return MPMMTheme.accent
        case .summarized:   return MPMMTheme.summarizedColor
        case .error:        return MPMMTheme.errorColor
        }
    }
}
