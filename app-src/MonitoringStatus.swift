import SwiftUI

enum MonitoringStatus: Equatable {
    case waitingForAuthorization
    case paused
    case waitingForGemini
    case waitingForWindow
    case monitoring

    init(trusted: Bool, running: Bool, availability: ApprovalAvailability) {
        if !trusted {
            self = .waitingForAuthorization
        } else if !running {
            self = .paused
        } else {
            switch availability {
            case .geminiNotRunning: self = .waitingForGemini
            case .waitingForWindow: self = .waitingForWindow
            case .windowAvailable: self = .monitoring
            }
        }
    }

    var title: String {
        switch self {
        case .waitingForAuthorization: return "等待授权"
        case .paused: return "已暂停"
        case .waitingForGemini: return "等待Gemini启动"
        case .waitingForWindow: return "等待Gemini窗口"
        case .monitoring: return "正在监视"
        }
    }

    var detail: String {
        switch self {
        case .waitingForAuthorization: return "在「辅助功能」中启用GeminiApprover，返回后即可开始。"
        case .paused: return "开始后会自动检查Gemini的审批请求。"
        case .waitingForGemini: return "打开Gemini后，监视会自动继续。"
        case .waitingForWindow: return "在Gemini中打开或恢复一个对话窗口，监视会自动继续。"
        case .monitoring: return "正在检查Gemini中的审批请求。"
        }
    }

    var tint: Color {
        switch self {
        case .waitingForAuthorization, .waitingForGemini, .waitingForWindow: return .orange
        case .paused: return .gray
        case .monitoring: return .green
        }
    }

    var actionTitle: String {
        switch self {
        case .waitingForAuthorization: return "打开授权设置"
        case .paused: return "开始监视"
        case .waitingForGemini, .waitingForWindow, .monitoring: return "暂停监视"
        }
    }

    var actionSymbol: String {
        switch self {
        case .waitingForAuthorization: return "lock.open"
        case .paused: return "play.fill"
        case .waitingForGemini, .waitingForWindow, .monitoring: return "pause.fill"
        }
    }

    var actionIsPrimary: Bool {
        self == .waitingForAuthorization || self == .paused
    }
}

enum ProtocolCopyFeedback {
    case copied
    case failed

    var title: String {
        switch self {
        case .copied: return "已复制"
        case .failed: return "复制失败"
        }
    }
}
