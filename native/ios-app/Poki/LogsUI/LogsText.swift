import Foundation

/// Words for the log center in the app's three languages. Kept inside the LogsUI module so the
/// shared String Catalog is not touched while other modules change in parallel.
enum LogsText {
    static func t(_ key: String) -> String {
        let language = AppLocalization.shared.language
        let code: String
        if language.hasPrefix("zh-Hant") || language.hasPrefix("zh-TW") || language.hasPrefix("zh-HK") {
            code = "zh-Hant"
        } else if language.hasPrefix("zh") {
            code = "zh-Hans"
        } else {
            code = "en"
        }
        return tables[code]?[key] ?? tables["en"]?[key] ?? key
    }

    private static let rowTime = dateFormatter("HH:mm:ss")
    private static let rowDateTime = dateFormatter("MM-dd HH:mm:ss")
    private static let dayFormatter = dateFormatter("yyyy-MM-dd")
    private static let fullFormatter = dateFormatter("yyyy-MM-dd HH:mm:ss.SSS")

    private static func dateFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter
    }

    /// `10:21:48` today, `12-19 10:21:48` on another day.
    static func timestamp(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return rowTime.string(from: date) }
        return rowDateTime.string(from: date)
    }

    static func day(_ date: Date) -> String { dayFormatter.string(from: date) }
    static func fullTimestamp(_ date: Date) -> String { fullFormatter.string(from: date) }

    static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    private static let tables: [String: [String: String]] = [
        "en": [:],
        "zh-Hans": [
            "Logs": "日志",
            "Search logs": "搜索日志",
            "All": "全部",
            "Debug": "调试",
            "Info": "信息",
            "Warning": "警告",
            "Error": "错误",
            "All Sources": "全部来源",
            "All Dates": "全部日期",
            "Message": "内容",
            "Details": "详情",
            "Time": "时间",
            "Level": "级别",
            "Source": "来源",
            "File": "文件",
            "Raw Line": "原始行",
            "Log Entry": "日志详情",
            "Copy": "复制",
            "Copied": "已复制",
            "Reset": "重置",
            "More": "更多",
            "Clear": "清除",
            "Cancel": "取消",
            "OK": "好",
            "Done": "完成",
            "Export Logs": "导出日志",
            "Clear Logs": "清除日志",
            "Log Settings": "日志设置",
            "Clear all logs?": "清除全部日志？",
            "This deletes the active log, every rotated archive and the audit log on this iPhone.": "将删除此 iPhone 上的当前日志、所有轮转归档和审计日志。",
            "No Logs": "暂无日志",
            "Logs that Poki writes appear here.": "Poki 写入的日志会显示在这里。",
            "No Matches": "无匹配结果",
            "No log entries match these filters.": "没有符合筛选条件的日志。",
            "Showing %d of %d entries": "显示 %d / %d 条",
            "Rotation": "轮转",
            "Max File Size": "单文件上限",
            "Retained Files": "保留份数",
            "Poki keeps the active log and up to %d recent rotated archives. It rotates automatically when the active file reaches its size limit. Audit events are kept in a separate audit log and are never dropped by rotation.": "保留当前活动日志和最近 %d 份轮转归档；活动文件达到上限时自动轮转。安全审计事件另行保存在审计日志中，不会因轮转丢失。",
            "Storage": "存储",
            "Active File": "当前文件",
            "Archives": "轮转归档",
            "Audit Log": "审计日志",
            "Secrets such as keys, tokens, passwords, cookies and Authorization headers are masked as [REDACTED]. Exports are masked again before sharing.": "密钥、令牌、密码、Cookie、Authorization 等敏感信息会脱敏为 [REDACTED]；导出前会再次脱敏。",
            "Audit": "审计",
            "Export Failed": "导出失败",
            "Audit events are kept in the audit log and survive rotation.": "审计事件保存在审计日志中，轮转不会丢失。",
        ],
        "zh-Hant": [
            "Logs": "日誌",
            "Search logs": "搜尋日誌",
            "All": "全部",
            "Debug": "偵錯",
            "Info": "資訊",
            "Warning": "警告",
            "Error": "錯誤",
            "All Sources": "全部來源",
            "All Dates": "全部日期",
            "Message": "內容",
            "Details": "詳情",
            "Time": "時間",
            "Level": "級別",
            "Source": "來源",
            "File": "檔案",
            "Raw Line": "原始行",
            "Log Entry": "日誌詳情",
            "Copy": "複製",
            "Copied": "已複製",
            "Reset": "重設",
            "More": "更多",
            "Clear": "清除",
            "Cancel": "取消",
            "OK": "好",
            "Done": "完成",
            "Export Logs": "匯出日誌",
            "Clear Logs": "清除日誌",
            "Log Settings": "日誌設定",
            "Clear all logs?": "清除全部日誌？",
            "This deletes the active log, every rotated archive and the audit log on this iPhone.": "將刪除此 iPhone 上的目前日誌、所有輪轉封存和稽核日誌。",
            "No Logs": "暫無日誌",
            "Logs that Poki writes appear here.": "Poki 寫入的日誌會顯示在這裡。",
            "No Matches": "無符合結果",
            "No log entries match these filters.": "沒有符合篩選條件的日誌。",
            "Showing %d of %d entries": "顯示 %d / %d 筆",
            "Rotation": "輪轉",
            "Max File Size": "單檔上限",
            "Retained Files": "保留份數",
            "Poki keeps the active log and up to %d recent rotated archives. It rotates automatically when the active file reaches its size limit. Audit events are kept in a separate audit log and are never dropped by rotation.": "保留目前日誌和最近 %d 份輪轉封存；目前檔案達到上限時自動輪轉。安全稽核事件另行保存在稽核日誌中，不會因輪轉遺失。",
            "Storage": "儲存",
            "Active File": "目前檔案",
            "Archives": "輪轉封存",
            "Audit Log": "稽核日誌",
            "Secrets such as keys, tokens, passwords, cookies and Authorization headers are masked as [REDACTED]. Exports are masked again before sharing.": "金鑰、權杖、密碼、Cookie、Authorization 等敏感資訊會遮罩為 [REDACTED]；匯出前會再次遮罩。",
            "Audit": "稽核",
            "Export Failed": "匯出失敗",
            "Audit events are kept in the audit log and survive rotation.": "稽核事件保存在稽核日誌中，輪轉不會遺失。",
        ],
    ]
}
