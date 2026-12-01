import AppKit
import SwiftUI

/// Every preference in one window (⌘,): language, updates, background behaviour,
/// reminders and the ignore list. Nothing here starts a scan or touches a file.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject private var updates = UpdateChecker.shared
    @ObservedObject private var alerts = SpaceAlertCenter.shared
    @ObservedObject private var login = LoginItemSettings.shared
    @AppStorage(AppModel.dailyStorageUpdateKey) private var dailyUpdate = false
    @SweepViewState private var showingIgnored = false
    /// The interface language cannot change while a review or file operation is on screen.
    private var operating: Bool { model.mutating || model.workbench.busy || model.showingReview || model.workbench.showingManagedReview }
    private var menuBar: Binding<Bool> {
        Binding(get: { model.workbench.menuEnabled }, set: { enabled in
            model.workbench.menuEnabled = enabled
            // Launching at login only makes sense while the menu bar item is there to show for it.
            if !enabled && login.enabled { login.set(false) }
        })
    }
    var body: some View {
        Form {
            Section(L("通用")) {
                Picker(L("语言"), selection: $language.choice) {
                    ForEach(InterfaceLanguage.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }.disabled(operating)
                Toggle(L("每天自动检查更新"), isOn: $updates.automatic)
                note("只向 GitHub 查询公开的发布列表，不发送本机或文件信息；不会自动下载或安装。")
            }
            Section(L("后台与提醒")) {
                Toggle(L("菜单栏显示可用空间与内存压力"), isOn: menuBar)
                note("开启后，关闭窗口不会退出轻扫：只留下菜单栏图标，Dock 图标会隐藏，从菜单栏可以重新打开窗口。")
                Toggle(L("登录时自动启动"), isOn: Binding(get: { login.enabled }, set: { login.set($0) }))
                    .disabled(!model.workbench.menuEnabled || !LoginItemSettings.canManage)
                note(model.workbench.menuEnabled ? "登录后只显示菜单栏图标，不打开窗口。可以随时在「系统设置 → 通用 → 登录项」中关闭。" : "需要先开启菜单栏显示。")
                if login.needsApproval {
                    HStack {
                        Text(L("登录项还需要在系统设置中允许。")).font(.caption).foregroundStyle(SweepStyle.warning)
                        Spacer()
                        Button(L("打开登录项设置"), action: model.workbench.openLoginItems)
                    }
                }
                if let failure = login.failure { Text(Localization.error(failure)).font(.caption).foregroundStyle(SweepStyle.warning) }
                Toggle(L("可用空间较少时提醒"), isOn: $alerts.enabled)
                Picker(L("低于此数值时提醒"), selection: $alerts.thresholdGB) {
                    ForEach(SpaceAlerts.thresholdChoices, id: \.self) { Text(verbatim: "\($0) GB").tag($0) }
                }.disabled(!alerts.enabled)
                note("轻扫运行时每天最多提醒一次；关闭窗口后需开启菜单栏显示才会继续检查。")
                Toggle(L("每天更新一次空间分析"), isOn: $dailyUpdate)
                note("只重新读取有变化的文件夹，让「工具 → 空间增长」每天有一条记录。需要先完成一次空间分析，并保持轻扫在运行。")
            }
            Section(L("扫描")) {
                LabeledContent(L("忽略列表")) {
                    HStack(spacing: 12) {
                        Text(L("\(model.preferences.ignoredPaths.count) 个位置 · \(model.preferences.ignoredRules.count) 类规则")).foregroundStyle(.secondary)
                        Button(L("管理…")) { showingIgnored = true }
                    }
                }
            }
        }
        .formStyle(.grouped).frame(width: 540).fixedSize(horizontal: false, vertical: true)
        .id(language.choice).environment(\.locale, language.locale)
        .onAppear { login.refresh() }
        .sheet(isPresented: $showingIgnored) { IgnoredView().environmentObject(model) }
    }
    private func note(_ text: String) -> some View {
        Text(L(text)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
