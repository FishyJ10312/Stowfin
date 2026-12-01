import Foundation

/// Read-only explanations for chat, office and music apps whose data folders grow large.
/// Their caches sit next to chat history inside the same folders and the layout changes
/// between versions, so Stowfin measures them and points to each app's own storage
/// manager instead of offering to clean them. Nothing here moves or deletes anything.
enum AppDataExplainers {
    struct App {
        let id, title: String
        /// Every folder the app is known to use, relative to the home folder. Missing ones are skipped.
        let paths: [String]
        let detail: String
        let guidance: String
    }
    private static let chatDetail = "聊天记录、图片、视频和收到的文件都在这里。在访达里直接删除会丢失聊天记录。"
    static let apps: [App] = [
        App(id: "app-wechat", title: "微信", paths: ["Library/Containers/com.tencent.xinWeChat"], detail: chatDetail,
            guidance: "在微信的「设置 → 通用 → 存储空间」中管理，可以只清理缓存，或按聊天删除图片、视频和文件。"),
        App(id: "app-qq", title: "QQ", paths: ["Library/Containers/com.tencent.qq"], detail: chatDetail,
            guidance: "在 QQ 的「设置 → 存储管理」中清理缓存和聊天文件。"),
        App(id: "app-wecom", title: "企业微信", paths: ["Library/Containers/com.tencent.WeWorkMac"], detail: chatDetail,
            guidance: "在企业微信的设置中打开存储空间管理，清理缓存和不再需要的聊天文件。"),
        App(id: "app-feishu", title: "飞书", paths: ["Library/Application Support/LarkShell", "Library/Caches/LarkShell"], detail: "消息缓存、图片、视频和下载的文件。",
            guidance: "在飞书的「设置 → 通用」中找到缓存管理并清理；云端的消息和文档不受影响。"),
        App(id: "app-dingtalk", title: "钉钉", paths: ["Library/Application Support/DingTalkMac"], detail: "消息缓存、图片、视频和收到的文件。",
            guidance: "在钉钉的「设置 → 通用」中清理缓存。"),
        App(id: "app-netease-music", title: "网易云音乐", paths: ["Library/Containers/com.netease.163music", "Library/Application Support/com.netease.163music", "Library/Caches/com.netease.163music"],
            detail: "播放缓存和已下载的歌曲。",
            guidance: "在网易云音乐的设置中清除缓存，或调小缓存上限；已下载的歌曲在「下载管理」中删除。"),
        App(id: "app-telegram", title: "Telegram", paths: ["Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram", "Library/Application Support/Telegram Desktop"],
            detail: "已下载的图片、视频和文件缓存。消息保存在云端，清理缓存后可以重新下载。",
            guidance: "在 Telegram 的「设置 → 数据与存储 → 存储用量」中清理缓存并设置自动清理期限。"),
    ]

    /// Sizes of the folders that exist, largest first. Each app gets its own time budget so
    /// one very large chat folder does not hide the others.
    static func collect(home: URL, perApp: TimeInterval = 8, cancellation: ScanCancellation? = nil) -> [SystemDataEntry] {
        var entries: [SystemDataEntry] = []
        for app in apps {
            if cancellation?.isCancelled == true { break }
            let deadline = Date().addingTimeInterval(perApp)
            var bytes: Int64 = 0, complete = true, largest: (URL, Int64)?
            for path in app.paths {
                let url = home.appendingPathComponent(path)
                guard let size = FolderSize.measure(url, deadline: deadline, cancellation: cancellation) else { continue }
                bytes = boundedBytes(bytes, size.bytes); complete = complete && size.complete
                if size.bytes > (largest?.1 ?? -1) { largest = (url, size.bytes) }
            }
            guard bytes > 0, let location = largest?.0 else { continue }
            entries.append(SystemDataEntry(id: app.id, title: app.title, bytes: bytes, complete: complete,
                detail: app.detail, guidance: app.guidance, location: location))
        }
        return entries.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
    }
}
