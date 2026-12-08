import AppKit
import CoreAudio
import IOKit.pwr_mgt
import Foundation

enum BreakDeferralReason: Hashable {
    case meetingOrCall
    case screenRecording
    case mediaPlayback
    case fullscreenPresentation

    var title: String {
        switch self {
        case .meetingOrCall: return "会议或通话"
        case .screenRecording: return "正在录屏"
        case .mediaPlayback: return "正在播放媒体"
        case .fullscreenPresentation: return "正在全屏演示"
        }
    }
}

protocol SmartContextProviding {
    func breakDeferralReason(meetingEnabled: Bool, mediaEnabled: Bool) -> BreakDeferralReason?
    func isHeadphonesOutputConnected() -> Bool
}

struct SystemSmartContextProvider: SmartContextProviding {
    private static let presentationBundles: Set<String> = [
        "com.apple.iwork.keynote",
        "com.microsoft.powerpoint",
        "com.kingsoft.wpsoffice.mac"
    ]

    private static let callingApps: Set<String> = [
        "us.zoom.xos", "com.microsoft.teams", "com.microsoft.teams2", "com.tencent.meeting",
        "com.tencent.xinwechat", "com.tencent.qq", "com.tencent.voovmeeting",
        "com.ss.android.lark", "com.electron.lark", "com.laiwang.dingtalk",
        "com.apple.facetime", "com.apple.telephonyutilities",
        "com.cisco.webexmeetingsapp", "com.cisco.webexmeetings",
        "com.hnc.discord", "com.tinyspeck.slackmacgap", "ru.keepcoder.telegram",
        "com.google.chrome", "com.apple.safari", "com.apple.webkit",
        "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.browser",
        "com.citrolabs.ego.lite"
    ]

    func breakDeferralReason(meetingEnabled: Bool, mediaEnabled: Bool) -> BreakDeferralReason? {
        guard meetingEnabled || mediaEnabled,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return nil }

        let activity = activePowerActivities()
        if meetingEnabled {
            if activity.contains(.screenRecording) { return .screenRecording }
            if CoreAudioProcessScanner.activeUserProcessBundleIDs(direction: .input)
                .contains(where: Self.isCallingApp) {
                return .meetingOrCall
            }
        }

        guard mediaEnabled else { return nil }
        if activity.contains(.mediaPlayback) { return .mediaPlayback }
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           let bundle = frontApp.bundleIdentifier?.lowercased(),
           Self.presentationBundles.contains(bundle),
           isApplicationCoveringScreen(pid: frontApp.processIdentifier) {
            return .fullscreenPresentation
        }
        return nil
    }

    static func isCallingApp(_ bundleID: String) -> Bool {
        let bundle = bundleID.lowercased()
        return callingApps.contains(bundle) || callingApps.contains { bundle.hasPrefix($0 + ".") }
    }

    static func powerActivity(named name: String, bundleID: String?) -> BreakDeferralReason? {
        switch (name, bundleID?.lowercased()) {
        case ("正在录制屏幕，需要稳定的帧交付", "cn.laogou.macflow"):
            return .screenRecording
        case ("Playing audio", _), ("Video Wake Lock", _),
             ("IINA playback is in progress", "com.colliderli.iina"):
            return .mediaPlayback
        default:
            return nil
        }
    }

    private func activePowerActivities() -> Set<BreakDeferralReason> {
        // Chromium 在媒体暂停后可能继续开着 CoreAudio 输出流，播放活动由应用独立维护。
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let assertions = result?.takeRetainedValue() as? [pid_t: [[String: Any]]] else { return [] }

        var activity: Set<BreakDeferralReason> = []
        for (pid, entries) in assertions {
            for entry in entries {
                guard let level = entry["AssertLevel"] as? Int, level != 0,
                      let name = entry["AssertName"] as? String else { continue }
                let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                if let reason = Self.powerActivity(named: name, bundleID: owner) {
                    activity.insert(reason)
                }
            }
        }
        return activity
    }

    func isHeadphonesOutputConnected() -> Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return false
        }
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else {
            return false
        }

        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &tAddr, 0, nil, &tSize, &transport) == noErr else {
            return false
        }

        // 蓝牙耳机 / BLE 耳机 / USB 耳机直接判定为耳机在位
        if transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
            || transport == kAudioDeviceTransportTypeUSB {
            return true
        }

        // 内置音频通道：仅 3.5mm 有线耳机 ('hdpn' = 0x6864706e) 判定为在位，内置扬声器 ('ispk') 返回 false
        if transport == kAudioDeviceTransportTypeBuiltIn {
            var dataSource: UInt32 = 0
            var dsSize = UInt32(MemoryLayout<UInt32>.size)
            var dsAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDataSource,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectGetPropertyData(deviceID, &dsAddr, 0, nil, &dsSize, &dataSource) == noErr {
                return dataSource == 0x6864706E // 'hdpn'
            }
        }
        return false
    }

    private func isApplicationCoveringScreen(pid: pid_t) -> Bool {
        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let screenSizes = NSScreen.screens.map { $0.frame.size }
        for info in windowList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let width = boundsDict["Width"],
                  let height = boundsDict["Height"] else {
                continue
            }
            for screenSize in screenSizes {
                if abs(width - screenSize.width) <= 4 && abs(height - screenSize.height) <= 4 {
                    return true
                }
            }
        }
        return false
    }
}

/// 单次休息/跳过事件记录（纯本地轻量持久化，自动滚动保留近 140 天）
struct BreakEventRecord: Codable, Equatable, Identifiable {
    let id: UUID
    let timestamp: TimeInterval
    let breakSeconds: Int
    let focusSeconds: Int
    let wasSkipped: Bool

    init(
        id: UUID = UUID(),
        timestamp: TimeInterval,
        breakSeconds: Int,
        focusSeconds: Int,
        wasSkipped: Bool
    ) {
        self.id = id
        self.timestamp = timestamp
        self.breakSeconds = breakSeconds
        self.focusSeconds = focusSeconds
        self.wasSkipped = wasSkipped
    }

    static func rawTimelineRatio(for date: Date) -> CGFloat {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        let mins = Double((comps.hour ?? 0) * 60 + (comps.minute ?? 0))
        return CGFloat((mins - 480.0) / 900.0)
    }

    static func xPosition(for timestamp: TimeInterval, width: CGFloat) -> CGFloat {
        let ratio = min(1.0, max(0.0, rawTimelineRatio(for: Date(timeIntervalSince1970: timestamp))))
        return max(6, min(width - 6, ratio * width))
    }

    /// 根据鼠标水平坐标就近吸附休息事件，避免多段竖条叠加时只有最后一条响应悬停
    static func nearestEvent(
        atX x: CGFloat,
        width: CGFloat,
        events: [BreakEventRecord],
        maxDistance: CGFloat = 14.0
    ) -> BreakEventRecord? {
        var best: (event: BreakEventRecord, distance: CGFloat)?
        for event in events {
            let posX = xPosition(for: event.timestamp, width: width)
            let distance = abs(x - posX)
            if distance <= maxDistance, best == nil || distance < best!.distance {
                best = (event, distance)
            }
        }
        return best?.event
    }
}

/// 单日汇总桶（供近 7 日柱图与近 16 周热力图复用）
struct DailyStatsBucket: Equatable, Identifiable {
    let dayKey: String
    let date: Date
    let weekdayShort: String
    let completedCount: Int
    let skippedCount: Int
    let totalBreakSeconds: Int
    let totalFocusSeconds: Int
    let longestSitSeconds: Int

    var id: String { dayKey }
}

/// 今日休息极简轻统计模型（菜单栏与统计页共用）
struct DailyBreakStats: Codable, Equatable {
    var dayKey: String
    var completedCount: Int
    var totalBreakSeconds: Int

    var menuSummary: String {
        guard completedCount > 0 else { return "今日尚未休息" }
        if totalBreakSeconds >= 60 {
            return "今日已休 \(completedCount) 次 · \(totalBreakSeconds / 60) 分钟"
        }
        return "今日已休 \(completedCount) 次 · \(totalBreakSeconds) 秒"
    }
}

/// 休息历史与统计存储器（兼容旧日统计，提供今日节律、近 7 日趋势与近 16 周热力聚合）
final class DailyBreakStatsStore {
    private let userDefaults: UserDefaults
    private let historyKey: String
    private let retentionDays: Int = 140

    init(
        userDefaults: UserDefaults = .standard,
        storageKey: String? = nil,
        historyKey: String = "BreakEventHistory_v1"
    ) {
        self.userDefaults = userDefaults
        self.historyKey = historyKey
    }

    func loadHistory(now: Date = Date()) -> [BreakEventRecord] {
        guard let data = userDefaults.data(forKey: historyKey),
              let decoded = try? JSONDecoder().decode([BreakEventRecord].self, from: data) else {
            return []
        }
        let cutoff = now.timeIntervalSince1970 - TimeInterval(retentionDays * 86_400)
        return decoded.filter { $0.timestamp >= cutoff }
    }

    func todayStats(now: Date = Date()) -> DailyBreakStats {
        let today = Self.dayKey(for: now)
        let events = loadHistory(now: now).filter {
            !$0.wasSkipped && Self.dayKey(for: Date(timeIntervalSince1970: $0.timestamp)) == today
        }
        if !events.isEmpty {
            return DailyBreakStats(
                dayKey: today,
                completedCount: events.count,
                totalBreakSeconds: events.reduce(0) { $0 + $1.breakSeconds }
            )
        }
        return DailyBreakStats(dayKey: today, completedCount: 0, totalBreakSeconds: 0)
    }

    @discardableResult
    func recordCompletedBreak(seconds: Int, focusSeconds: Int = 0, now: Date = Date()) -> DailyBreakStats {
        let event = BreakEventRecord(
            timestamp: now.timeIntervalSince1970,
            breakSeconds: max(1, seconds),
            focusSeconds: max(0, focusSeconds),
            wasSkipped: false
        )
        appendEvent(event, now: now)
        return todayStats(now: now)
    }

    func recordSkippedBreak(focusSeconds: Int = 0, now: Date = Date()) {
        let event = BreakEventRecord(
            timestamp: now.timeIntervalSince1970,
            breakSeconds: 0,
            focusSeconds: max(0, focusSeconds),
            wasSkipped: true
        )
        appendEvent(event, now: now)
    }

    /// 一次性聚合全部快照数据（单次 JSON 反序列化与分组，单次计算供今日/本周/112天复用）
    func makeFullSnapshot(now: Date = Date()) -> (
        todayEvents: [BreakEventRecord],
        weeklyBuckets: [DailyStatsBucket],
        heatmapBuckets: [DailyStatsBucket]
    ) {
        let history = loadHistory(now: now)
        let today = Self.dayKey(for: now)
        let todayEvents = history
            .filter { Self.dayKey(for: Date(timeIntervalSince1970: $0.timestamp)) == today }
            .sorted { $0.timestamp < $1.timestamp }

        let heatmap = dailyBuckets(days: 112, now: now, preloadedHistory: history)
        let weekly = Array(heatmap.suffix(7))
        return (todayEvents, weekly, heatmap)
    }

    /// 聚合近 N 天的每日汇总桶（从早到晚，最后一项为今日）
    func dailyBuckets(days: Int, now: Date = Date(), preloadedHistory: [BreakEventRecord]? = nil) -> [DailyStatsBucket] {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: now)
        let history = preloadedHistory ?? loadHistory(now: now)

        var grouped: [String: [BreakEventRecord]] = [:]
        for record in history {
            let key = Self.dayKey(for: Date(timeIntervalSince1970: record.timestamp))
            grouped[key, default: []].append(record)
        }

        let weekdaySymbols = ["日", "一", "二", "三", "四", "五", "六"]
        var result: [DailyStatsBucket] = []
        result.reserveCapacity(days)
        for offset in stride(from: days - 1, through: 0, by: -1) {
            guard let dayDate = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
            let key = Self.dayKey(for: dayDate)
            let dayEvents = grouped[key] ?? []
            let completed = dayEvents.filter { !$0.wasSkipped }
            let skipped = dayEvents.filter { $0.wasSkipped }
            let weekdayIdx = max(0, min(6, calendar.component(.weekday, from: dayDate) - 1))
            let label = offset == 0 ? "今" : weekdaySymbols[weekdayIdx]

            result.append(
                DailyStatsBucket(
                    dayKey: key,
                    date: dayDate,
                    weekdayShort: label,
                    completedCount: completed.count,
                    skippedCount: skipped.count,
                    totalBreakSeconds: completed.reduce(0) { $0 + $1.breakSeconds },
                    totalFocusSeconds: dayEvents.reduce(0) { $0 + $1.focusSeconds },
                    longestSitSeconds: dayEvents.map(\.focusSeconds).max() ?? 0
                )
            )
        }
        return result
    }

    /// 获取指定日期当天的全部事件（按时间升序，供今日呼吸节律轴绘制）
    func eventsForDay(now: Date = Date()) -> [BreakEventRecord] {
        let today = Self.dayKey(for: now)
        return loadHistory(now: now)
            .filter { Self.dayKey(for: Date(timeIntervalSince1970: $0.timestamp)) == today }
            .sorted { $0.timestamp < $1.timestamp }
    }

    private func appendEvent(_ event: BreakEventRecord, now: Date) {
        var list = loadHistory(now: now)
        list.append(event)
        if let encoded = try? JSONEncoder().encode(list) {
            userDefaults.set(encoded, forKey: historyKey)
        }
    }

    private static let dayKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func dayKey(for date: Date) -> String {
        dayKeyFormatter.string(from: date)
    }
}
