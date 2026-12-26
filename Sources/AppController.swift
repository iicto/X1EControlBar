import AppKit
import Foundation
import ServiceManagement
import SwiftUI

/// 支持成为键窗口的无边框深空暗黑圆角悬浮窗（无灰色标题栏遮挡，支持全背景拖拽）
private final class FloatingDashboardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 菜单栏应用核心控制器：管理状态栏、深空暗黑独立悬浮窗、右键快捷菜单、策略调度与 CSV 功耗录制
final class AppController: NSObject, NSPopoverDelegate, NSWindowDelegate, NSMenuDelegate, DashboardActionDelegate {
    private enum PrefKeys {
        static let strategy = "controlStrategy"
        static let legacyYogaMode = "yogaMode"
        static let displayStyle = "displayStyle"
        static let showNetSpeedInMenuBar = "showNetSpeedInMenuBar"
        static let autoRestoreOnLaunch = "autoRestoreOnLaunch"
        static let savedBatteryLimit = "savedBatteryLimit"
        static let savedThermalProfile = "savedThermalProfile"
        static let savedEcFanMode = "savedEcFanMode"
        static let autoEcThermalAssist = "autoEcThermalAssist"
    }

    /// 菜单栏渲染状态指纹：用于跳过完全一致的帧重绘，减少静止桌面触发 GPU Slumber 唤醒
    private struct StatusBarRenderKey: Equatable {
        let symbolName: String
        let titleText: String
        let showNetSpeed: Bool
        let isDarkBar: Bool
        let txText: String
        let rxText: String
        let txActive: Bool
        let rxActive: Bool
    }

    private let bridge = SystemBridge.shared
    private let defaults = UserDefaults.standard
    private let cpuSampler = CpuLoadSampler()
    private let autoGovernor = AutoGovernor()
    private let powerEstimator = CpuPowerEstimator()
    private let store = TelemetryStore()

    private var statusItem: NSStatusItem!
    private var statusAppearanceObservation: NSKeyValueObservation?
    private var lastObservedIsDarkBar: Bool?
    private var isUpdatingStatusBar: Bool = false
    private var popover: NSPopover!
    private var detachedPanel: NSPanel?
    private var isAlwaysOnTop: Bool = true
    private var hasPositionedPanelOnce: Bool = false
    private let contextMenu = NSMenu()
    private var tickTimer: Timer?
    private var tickCounter: Int = 0
    private var wakeVerifyWorkItems: [DispatchWorkItem] = []

    // EC 临时增风协同状态（手动一键速冷 / 高温自动借调 0x15，统一收口防冲突）
    private var ecBoostOverlay: EcBoostOverlayKind = .none
    private var ecBoostRestoreMode: EcFanMode = .quiet
    private var ecBoostElapsedSec: Int = 0
    private var ecBoostS0CoolSec: Int = 0
    private var autoEcHotStreak: Int = 0
    private var autoEcCooldownSec: Int = 0
    private let manualQuickCoolMinSec: Int = 6
    private let manualQuickCoolMaxSec: Int = 60
    private let autoEcAssistS0CoolMaxSec: Int = 45

    // 统一策略与 CSV 录制状态
    private var strategy: ControlStrategy = .nativeSmart
    private var policyStatus: String = ""
    private var lastOnBatteryState: Bool?
    private var capture: PowerCapture?
    private var captureURL: URL?

    // 实时遥测缓存
    private var battery = BatteryTelemetry()
    private var thermal = ThermalTelemetry()
    private var audio = AudioDspTelemetry()
    private var network = NetworkTelemetry()
    private var lastStatusRenderKey: StatusBarRenderKey?
    private var audioSaveWorkItem: DispatchWorkItem?
    private var lastAudioWriteAt: Date = .distantPast
    private var cpuSnapshot = CpuLoadSnapshot()
    private var cpuPower = CpuPowerSnapshot()
    private var isAutoQuietActive = false
    private var lastErrorMessage: String?

    private var showNetSpeedInMenuBar: Bool {
        get {
            if defaults.object(forKey: PrefKeys.showNetSpeedInMenuBar) == nil { return true }
            return defaults.bool(forKey: PrefKeys.showNetSpeedInMenuBar)
        }
        set { defaults.set(newValue, forKey: PrefKeys.showNetSpeedInMenuBar) }
    }

    private var autoEcThermalAssistEnabled: Bool {
        get {
            if defaults.object(forKey: PrefKeys.autoEcThermalAssist) == nil { return true }
            return defaults.bool(forKey: PrefKeys.autoEcThermalAssist)
        }
        set { defaults.set(newValue, forKey: PrefKeys.autoEcThermalAssist) }
    }

    private var currentDisplayStyle: StatusBarDisplayStyle {
        get {
            let raw = defaults.string(forKey: PrefKeys.displayStyle) ?? ""
            return StatusBarDisplayStyle(rawValue: raw) ?? .withCpuPower
        }
        set { defaults.set(newValue.rawValue, forKey: PrefKeys.displayStyle) }
    }

    private var autoRestoreOnLaunch: Bool {
        get {
            if defaults.object(forKey: PrefKeys.autoRestoreOnLaunch) == nil { return true }
            return defaults.bool(forKey: PrefKeys.autoRestoreOnLaunch)
        }
        set { defaults.set(newValue, forKey: PrefKeys.autoRestoreOnLaunch) }
    }

    // MARK: - 生命周期

    func start() {
        store.actionDelegate = self
        store.isDemoMode = bridge.isDemoMode
        store.historyProvider = { [weak self] window in
            guard let self = self else { return ([], PowerWindowStats()) }
            return (self.powerEstimator.samples(for: window), self.powerEstimator.stats(for: window))
        }

        setupStatusItem()
        setupPopover()
        cpuSnapshot = bridge.isDemoMode ? bridge.makeDemoCpuLoadSnapshot() : cpuSampler.sample()

        // 迁移并确定初始策略（优先新键 -> 兼容 Kanepan 旧键 -> 兼容 v1.4.0 savedThermalProfile -> 默认原生节能）
        if let saved = ControlStrategy.fromStored(defaults.string(forKey: PrefKeys.strategy)) {
            strategy = saved
        } else if let legacy = ControlStrategy.fromStored(defaults.string(forKey: PrefKeys.legacyYogaMode)) {
            strategy = legacy
        } else if defaults.string(forKey: PrefKeys.savedThermalProfile) == ThermalProfilePreset.autoQuiet.rawValue {
            strategy = .autoQuiet
        } else {
            strategy = .nativeSmart
        }

        applySavedConfigIfNeededOnLaunch()

        // 演示模式下预填充 28 秒历史点，打开界面立即可见流畅实时曲线
        if bridge.isDemoMode {
            seedDemoPowerHistory()
        }
        startTickTimer()
        registerSleepWakeObservers()

        if ProcessInfo.processInfo.arguments.contains("--open-window") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.openDetachedWindow()
            }
        }
    }

    /// 应用退出前清理临时 GPU 策略、保存进行中的 CSV 录制并还原临时 EC 增风
    func prepareForTermination() {
        cancelPendingWakeVerify()
        _ = bridge.applyBatteryGPU(false)
        lastOnBatteryState = nil
        finishCapture()
        cancelEcBoostOverlay(restoreHardware: true)
    }

    private static func isDarkAppearance(_ appearance: NSAppearance) -> Bool {
        let best = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        return best == .darkAqua || best == .vibrantDark
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            lastObservedIsDarkBar = Self.isDarkAppearance(button.effectiveAppearance)
            statusAppearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] observedButton, _ in
                guard let self, !self.isUpdatingStatusBar else { return }
                let newIsDark = Self.isDarkAppearance(observedButton.effectiveAppearance)
                guard newIsDark != self.lastObservedIsDarkBar else { return }
                self.lastObservedIsDarkBar = newIsDark
                DispatchQueue.main.async { [weak self] in
                    self?.updateStatusBarAppearance()
                }
            }
        }
        contextMenu.autoenablesItems = false
        contextMenu.delegate = self
    }

    private func setupPopover() {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        let hosting = NSHostingController(rootView: DashboardView(store: store))
        pop.contentViewController = hosting
        popover = pop
    }

    private func startTickTimer() {
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.handleOneSecondTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func registerSleepWakeObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            self,
            selector: #selector(handleSystemWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handleSystemWillSleep() {
        cancelPendingWakeVerify()
        _ = bridge.applyBatteryGPU(false)
        lastOnBatteryState = nil
        finishCapture()
        cancelEcBoostOverlay(restoreHardware: true)
        cpuSampler.reset()
        autoGovernor.resetToQuiet()
        powerEstimator.resetSmoothing()
        bridge.resetNetworkMonitor()
        network.rxBytesPerSec = 0
        network.txBytesPerSec = 0
    }

    @objc private func handleSystemWake() {
        cancelPendingWakeVerify()
        cpuSampler.reset()
        autoGovernor.resetToQuiet()
        powerEstimator.resetSmoothing()
        bridge.resetPLD()
        bridge.resetNetworkMonitor()
        network.rxBytesPerSec = 0
        network.txBytesPerSec = 0
        lastOnBatteryState = nil

        if autoRestoreOnLaunch && strategy != .monitorOnly {
            if strategy == .autoQuiet || strategy == .manual {
                restoreSavedThermalAndEc(verifyBatteryLimit: false)
            }
            for (idx, delay) in [1.5, 4.0].enumerated() {
                let verifyBattery = (idx == 0)
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.autoRestoreOnLaunch, self.strategy != .monitorOnly else { return }
                    self.verifyAndHealAfterWake(verifyBatteryLimit: verifyBattery)
                }
                wakeVerifyWorkItems.append(work)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
        refreshAllTelemetry(recordPowerPoint: true)
    }

    private func cancelPendingWakeVerify() {
        wakeVerifyWorkItems.forEach { $0.cancel() }
        wakeVerifyWorkItems.removeAll()
    }

    private func applySavedConfigIfNeededOnLaunch() {
        battery = bridge.readBatteryTelemetry()
        isAutoQuietActive = (strategy == .autoQuiet)

        if autoRestoreOnLaunch && strategy != .monitorOnly {
            if strategy == .autoQuiet || strategy == .manual {
                restoreSavedThermalAndEc(verifyBatteryLimit: true)
            } else {
                // 原生节能策略：保留内核 gov=3，仅护航电池限充与用户保存的 EC 静音档
                restoreSavedEcAndBatteryLimitOnly()
            }
        }
        refreshAllTelemetry(recordPowerPoint: true)
    }

    private func seedDemoPowerHistory() {
        let now = Date()
        for offset in stride(from: 27, through: 1, by: -1) {
            var t = bridge.readThermalTelemetry()
            let b = bridge.readBatteryTelemetry()
            let c = bridge.makeDemoCpuLoadSnapshot()
            t.pld = bridge.nextPLD()
            _ = powerEstimator.recordSample(
                thermal: t,
                battery: b,
                cpuSnapshot: c,
                isDemoMode: true,
                timestamp: now.addingTimeInterval(Double(-offset))
            )
        }
        refreshAllTelemetry(recordPowerPoint: true)
    }

    private func restoreSavedEcAndBatteryLimitOnly() {
        let savedEcRaw = Int32(defaults.integer(forKey: PrefKeys.savedEcFanMode))
        if let ecMode = EcFanMode(rawValue: savedEcRaw) {
            _ = bridge.setEcFanMode(ecMode)
        }
        scheduleSilentBatteryLimitRestoreIfNeeded()
    }

    private func restoreSavedThermalAndEc(verifyBatteryLimit: Bool) {
        if strategy == .autoQuiet {
            isAutoQuietActive = true
            autoGovernor.resetToQuiet()
            _ = bridge.applyThermalProfile(.autoQuiet)
        } else {
            isAutoQuietActive = false
            let savedRaw = defaults.string(forKey: PrefKeys.savedThermalProfile)
            if let savedRaw = savedRaw, let profile = ThermalProfilePreset(rawValue: savedRaw), profile != .autoQuiet {
                _ = bridge.applyThermalProfile(profile)
            }
        }

        let savedEcRaw = Int32(defaults.integer(forKey: PrefKeys.savedEcFanMode))
        if let ecMode = EcFanMode(rawValue: savedEcRaw) {
            _ = bridge.setEcFanMode(ecMode)
        }

        if verifyBatteryLimit {
            scheduleSilentBatteryLimitRestoreIfNeeded()
        }
    }

    private func scheduleSilentBatteryLimitRestoreIfNeeded() {
        let savedLimitRaw = defaults.integer(forKey: PrefKeys.savedBatteryLimit)
        if let preset = BatteryLimitPreset(rawValue: savedLimitRaw),
           preset != .limit100,
           battery.limitStopSoc != preset.rawValue {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self, self.strategy != .monitorOnly else { return }
                self.bridge.applyBatteryLimitSilentlyIfPermitted(preset) {
                    self.refreshAllTelemetry(recordPowerPoint: false)
                }
            }
        }
    }

    /// 唤醒后核查：修复 PreSleep 遗留压频、EC 档位漂移与电池限充状态
    private func verifyAndHealAfterWake(verifyBatteryLimit: Bool) {
        let t = bridge.readThermalTelemetry()
        if strategy == .autoQuiet {
            if !autoGovernor.stage.matches(telemetry: t) {
                _ = bridge.applyAutoStage(autoGovernor.stage)
            }
        } else if strategy == .manual {
            let savedRaw = defaults.string(forKey: PrefKeys.savedThermalProfile)
            if let savedRaw = savedRaw, let profile = ThermalProfilePreset(rawValue: savedRaw),
               profile != .autoQuiet,
               ThermalProfilePreset.match(telemetry: t) != profile {
                _ = bridge.applyThermalProfile(profile)
            }
        }
        if ecBoostOverlay == .none {
            let savedEcRaw = Int32(defaults.integer(forKey: PrefKeys.savedEcFanMode))
            if let ecMode = EcFanMode(rawValue: savedEcRaw), t.ecModeRaw >= 0, t.ecModeRaw != Int(ecMode.rawValue) {
                _ = bridge.setEcFanMode(ecMode)
            }
        }
        if verifyBatteryLimit {
            let savedLimitRaw = defaults.integer(forKey: PrefKeys.savedBatteryLimit)
            if let preset = BatteryLimitPreset(rawValue: savedLimitRaw), preset != .limit100 {
                battery = bridge.readBatteryTelemetry()
                if battery.limitStopSoc != preset.rawValue {
                    bridge.applyBatteryLimitSilentlyIfPermitted(preset) { [weak self] in
                        self?.refreshAllTelemetry(recordPowerPoint: false)
                    }
                }
            }
        }
        refreshAllTelemetry(recordPowerPoint: false)
    }

    // MARK: - 菜单栏点击、Popover 与独立悬浮窗管理

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            toggleDetachedWindow(relativeTo: sender)
            return
        }
        let isRightClick = (event.type == .rightMouseUp) || event.modifierFlags.contains(.option)
        if isRightClick {
            if popover.isShown {
                popover.performClose(nil)
            }
            rebuildContextMenu()
            statusItem.menu = contextMenu
            sender.performClick(nil)
        } else {
            // 左键点击菜单栏默认直接打开/收起深空暗黑圆角独立悬浮窗（完整展开卡片）
            toggleDetachedWindow(relativeTo: sender)
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === contextMenu {
            statusItem.menu = nil
        }
    }

    private func togglePopover(relativeTo button: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
            updateUIVisibilityFlag()
        } else {
            store.isUIVisible = true
            pushStateToStore()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        updateUIVisibilityFlag()
    }

    private func toggleDetachedWindow(relativeTo button: NSStatusBarButton?) {
        if let panel = detachedPanel, panel.isVisible {
            closeDetachedWindow()
        } else {
            openDetachedWindow(relativeTo: button)
        }
    }

    private func openDetachedWindow(relativeTo button: NSStatusBarButton? = nil) {
        if popover.isShown {
            popover.performClose(nil)
        }

        let screen = button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // 按屏幕可见高度自适应最大展开高度（保留上下余量，尽量一屏全展开所有卡片，高分屏直出全卡片零滚动）
        let targetPanelHeight = min(1130.0, max(640.0, visibleFrame.height - 20.0))
        let maxScrollHeight = max(520.0, targetPanelHeight - 96.0)

        if let panel = detachedPanel {
            panel.level = isAlwaysOnTop ? .floating : .normal
            if !hasPositionedPanelOnce {
                positionPanel(panel, relativeTo: button, in: visibleFrame)
                hasPositionedPanelOnce = true
            }
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            store.isDetachedWindowOpen = true
            store.isAlwaysOnTop = isAlwaysOnTop
            updateUIVisibilityFlag()
            pushStateToStore()
            return
        }

        let rootView = DashboardView(
            store: store,
            useScrollView: true,
            defaultExpandDiagnostics: true,
            useDarkCardStyle: true,
            maxScrollHeight: maxScrollHeight
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

        let panel = FloatingDashboardPanel(
            contentRect: NSRect(x: 0, y: 0, width: 404, height: targetPanelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = isAlwaysOnTop ? .floating : .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentViewController = hosting

        let fittedHeight = min(targetPanelHeight, max(640.0, hosting.view.fittingSize.height))
        panel.setContentSize(NSSize(width: 404, height: fittedHeight))
        positionPanel(panel, relativeTo: button, in: visibleFrame)
        hasPositionedPanelOnce = true

        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        detachedPanel = panel
        store.isDetachedWindowOpen = true
        store.isAlwaysOnTop = isAlwaysOnTop
        updateUIVisibilityFlag()
        pushStateToStore()
    }

    /// 首次打开悬浮窗时精准停靠在菜单栏图标正下方偏右（确保不超出屏幕边界）
    private func positionPanel(_ panel: NSPanel, relativeTo button: NSStatusBarButton?, in visibleFrame: NSRect) {
        let size = panel.frame.size
        var originX = visibleFrame.maxX - size.width - 12
        var originY = visibleFrame.maxY - size.height - 8

        if let btn = button, let btnWin = btn.window {
            let btnRect = btnWin.convertToScreen(btn.convert(btn.bounds, to: nil))
            let centeredX = btnRect.midX - size.width * 0.5
            originX = min(visibleFrame.maxX - size.width - 12, max(visibleFrame.minX + 12, centeredX))
            originY = max(visibleFrame.minY + 10, min(visibleFrame.maxY - size.height - 8, btnRect.minY - size.height - 8))
        }
        panel.setFrameOrigin(NSPoint(x: originX.rounded(), y: originY.rounded()))
    }

    private func closeDetachedWindow() {
        detachedPanel?.orderOut(nil)
        store.isDetachedWindowOpen = false
        updateUIVisibilityFlag()
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSPanel) === detachedPanel {
            store.isDetachedWindowOpen = false
            updateUIVisibilityFlag()
        }
    }

    private func updateUIVisibilityFlag() {
        let panelVisible = detachedPanel?.isVisible ?? false
        store.isUIVisible = popover.isShown || panelVisible
    }

    // MARK: - 右键精简快捷菜单（全策略下均提供速冷与电池限充）

    private func rebuildContextMenu() {
        contextMenu.removeAllItems()

        let sysPart = cpuPower.displayPld.map { String(format: "SYS %.1fW · ", $0.systemW) } ?? ""
        let netPart = network.isConnected ? " · ↓\(network.compactRxText) ↑\(network.compactTxText)" : ""
        let header = NSMenuItem(
            title: String(
                format: "Yoga Slim 7x v1.8 · %@CPU %.1fW · %d%% · %d RPM%@",
                sysPart, cpuPower.totalWatts, battery.percent, max(0, thermal.ecFanRpm), netPart
            ),
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        contextMenu.addItem(header)
        contextMenu.addItem(.separator())

        let winTitle = store.isDetachedWindowOpen ? "收回独立悬浮窗" : "打开独立悬浮窗（实时盯盘）"
        contextMenu.addItem(makeContextItem(title: winTitle, action: #selector(ctxToggleDetachedWindow)))

        let netToggleItem = makeContextItem(
            title: "📶 菜单栏显示实时网速（双行样式 A）",
            action: #selector(ctxToggleShowNetSpeed)
        )
        netToggleItem.state = showNetSpeedInMenuBar ? .on : .off
        contextMenu.addItem(netToggleItem)

        // 仿 SoundSource 音效预设右键快捷子菜单（0.15 秒免密盲切）
        let audioSub = NSMenu()
        let audioToggleTitle = audio.config.bypass ? "🔊 开启音效处理" : "🔇 切换为原始直通 (Bypass)"
        audioSub.addItem(makeContextItem(title: audioToggleTitle, action: #selector(ctxToggleAudioBypass)))
        audioSub.addItem(.separator())
        for (idx, preset) in AudioDspPreset.allCases.enumerated() where preset != .bypass {
            let pItem = makeContextItem(title: "\(preset.title) · \(preset.subtitle)", action: #selector(ctxSelectAudioPreset(_:)), tag: idx)
            pItem.state = (!audio.config.bypass && audio.config.activePreset == preset) ? .on : .off
            audioSub.addItem(pItem)
        }
        let audioMenuTitle = audio.config.bypass ? "🎛 音效：原始直通" : "🎛 音效：\(audio.config.activePreset.title)"
        let audioRoot = NSMenuItem(title: audioMenuTitle, action: nil, keyEquivalent: "")
        audioRoot.submenu = audioSub
        contextMenu.addItem(audioRoot)

        // AI 降噪麦克风右键快捷子菜单（一键切默认麦 + 全局闭麦 + 三档强度快选）
        let micSub = NSMenu()
        let muteTitle = audio.config.micMute ? "🔊 解除全局闭麦" : "🔇 一键全局闭麦 (Mute)"
        micSub.addItem(makeContextItem(title: muteTitle, action: #selector(ctxToggleMicMute)))
        micSub.addItem(.separator())
        let nsDevItem = makeContextItem(title: "AI 降噪麦（RNNoise 推荐）", action: #selector(ctxSelectMicNoiseReduced))
        nsDevItem.state = audio.micDevice.isNoiseReducedSelected ? .on : .off
        nsDevItem.isEnabled = audio.micDevice.hasNoiseReducedDevice
        micSub.addItem(nsDevItem)
        let rawDevItem = makeContextItem(title: "原始双麦（Yoga Slim 7x Audio）", action: #selector(ctxSelectMicRaw))
        rawDevItem.state = audio.micDevice.isRawSelected ? .on : .off
        rawDevItem.isEnabled = audio.micDevice.hasRawDevice
        micSub.addItem(rawDevItem)
        micSub.addItem(.separator())
        for (idx, mp) in MicNoisePreset.allCases.enumerated() {
            let item = makeContextItem(title: "强度：\(mp.title) (\(mp.subtitle))", action: #selector(ctxSelectMicPreset(_:)), tag: idx)
            item.state = (audio.config.micNsEnable && abs(audio.config.micNsStrength - mp.strength) < 0.03) ? .on : .off
            micSub.addItem(item)
        }
        let micStateText: String
        if audio.config.micMute {
            micStateText = "已闭麦"
        } else if audio.micDevice.isNoiseReducedSelected {
            micStateText = audio.config.micNsEnable ? "AI 降噪 \(Int((audio.config.micNsStrength * 100).rounded()))%" : "降噪麦(直通)"
        } else if audio.micDevice.isRawSelected {
            micStateText = "原始双麦"
        } else {
            micStateText = audio.micDevice.defaultDeviceName
        }
        let micRoot = NSMenuItem(title: "🎙 麦克风：\(micStateText)", action: nil, keyEquivalent: "")
        micRoot.submenu = micSub
        contextMenu.addItem(micRoot)

        let coolTitle = ecBoostOverlay == .manualQuickCool ? "⏹ 停止一键速冷" : "❄️ 一键速冷至静音停转"
        let coolItem = makeContextItem(title: coolTitle, action: #selector(ctxToggleQuickCool))
        coolItem.isEnabled = (thermal.ecModeRaw >= 0)
        contextMenu.addItem(coolItem)

        contextMenu.addItem(.separator())

        for (idx, strat) in ControlStrategy.allCases.enumerated() {
            let item = makeContextItem(title: "策略：\(strat.shortTitle)", action: #selector(ctxSelectStrategy(_:)), tag: idx)
            item.state = (strategy == strat) ? .on : .off
            contextMenu.addItem(item)
        }

        contextMenu.addItem(.separator())

        for preset in BatteryLimitPreset.allCases {
            let item = makeContextItem(title: "限充：\(preset.shortTitle)（\(preset.subtitle)）", action: #selector(ctxSelectBatteryPreset(_:)), tag: preset.rawValue)
            item.state = (battery.limitStopSoc == preset.rawValue) ? .on : .off
            contextMenu.addItem(item)
        }

        contextMenu.addItem(.separator())
        contextMenu.addItem(makeContextItem(title: "复制诊断快照", action: #selector(ctxCopySnapshot)))
        contextMenu.addItem(makeContextItem(title: "退出控制台", action: #selector(ctxQuitApp), keyEquivalent: "q"))
    }

    private func makeContextItem(title: String, action: Selector, keyEquivalent: String = "", tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        item.tag = tag
        return item
    }

    @objc private func ctxToggleDetachedWindow() { handleToggleDetachedWindow() }
    @objc private func ctxToggleShowNetSpeed() { handleToggleShowNetSpeedInMenuBar() }
    @objc private func ctxToggleQuickCool() { handleToggleQuickCool() }
    @objc private func ctxCopySnapshot() { handleCopyDiagnosticSnapshot() }
    @objc private func ctxQuitApp() { handleQuitApp() }

    @objc private func ctxSelectStrategy(_ sender: NSMenuItem) {
        let all = ControlStrategy.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        handleSelectStrategy(all[sender.tag])
    }

    @objc private func ctxSelectBatteryPreset(_ sender: NSMenuItem) {
        guard let preset = BatteryLimitPreset(rawValue: sender.tag) else { return }
        handleSelectBatteryPreset(preset)
    }

    @objc private func ctxToggleAudioBypass() {
        handleToggleAudioBypass(enabled: audio.config.bypass)
    }

    @objc private func ctxSelectAudioPreset(_ sender: NSMenuItem) {
        let all = AudioDspPreset.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        handleSelectAudioPreset(all[sender.tag])
    }

    @objc private func ctxToggleMicMute() { handleToggleMicMute() }
    @objc private func ctxSelectMicNoiseReduced() { handleSelectDefaultMic(useNoiseReduced: true) }
    @objc private func ctxSelectMicRaw() { handleSelectDefaultMic(useNoiseReduced: false) }
    @objc private func ctxSelectMicPreset(_ sender: NSMenuItem) {
        let all = MicNoisePreset.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        handleSelectMicPreset(all[sender.tag])
    }

    // MARK: - 1 秒节拍遥测采集、策略推进与曲线记录

    private func handleOneSecondTick() {
        tickCounter += 1
        let snap = bridge.isDemoMode ? bridge.makeDemoCpuLoadSnapshot() : cpuSampler.sample()
        cpuSnapshot = snap

        var latestThermal = bridge.readThermalTelemetry()
        thermal = latestThermal
        network = bridge.readNetworkTelemetry()

        var didChangeControl = false
        if strategy == .autoQuiet && isAutoQuietActive {
            if let nextStage = autoGovernor.evaluate(
                cpu: snap,
                maxTempC: latestThermal.maxTempC,
                tsensValid: latestThermal.tsensValid
            ) {
                let errs = bridge.applyAutoStage(nextStage)
                lastErrorMessage = errs.isEmpty ? nil : "自适应切换异常: \(errs.joined(separator: ", "))"
                didChangeControl = true
            }
        }

        // 手动一键速冷全策略下均可推进倒计时与自动回切；高温自动联动仅在静音自适应下触发
        if evaluateEcBoostOverlayOneSecond(latestThermal: latestThermal) {
            didChangeControl = true
        }

        if didChangeControl || tickCounter % 2 == 0 || bridge.isDemoMode {
            battery = bridge.readBatteryTelemetry()
            let preserveCfg = (Date().timeIntervalSince(lastAudioWriteAt) < 1.2) ? audio.config : nil
            audio = bridge.readAudioDspTelemetry(preserveConfig: preserveCfg)
            if didChangeControl {
                latestThermal = bridge.readThermalTelemetry()
                thermal = latestThermal
            }
            healCpuFreqIfNeeded()
        }

        updateNativeBatteryGpuPolicy()

        thermal.pld = bridge.nextPLD()
        cpuPower = powerEstimator.recordSample(
            thermal: thermal,
            battery: battery,
            cpuSnapshot: cpuSnapshot,
            isDemoMode: bridge.isDemoMode
        )

        if capture != nil {
            thermal.counters = bridge.captureCounters()
            capture?.append(strategy: strategy, battery: battery, thermal: thermal, power: cpuPower)
            if capture?.remaining == 0 {
                finishCapture()
            }
        }

        updateStatusBarAppearance()
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    /// 兜底纠偏：静音自适应校核挡位一致；手动极静模式避免醒后被 PreSleep 卡死在 710MHz
    private func healCpuFreqIfNeeded() {
        if strategy == .autoQuiet && isAutoQuietActive {
            if !autoGovernor.stage.matches(telemetry: thermal) {
                _ = bridge.applyAutoStage(autoGovernor.stage)
                thermal = bridge.readThermalTelemetry()
            }
        } else if strategy == .manual,
                  defaults.string(forKey: PrefKeys.savedThermalProfile) == ThermalProfilePreset.quiet.rawValue,
                  thermal.cpufreqGov == 0 && thermal.cpufreqKhz <= 850000 {
            _ = bridge.setFixedCpuFreq(khz: 1670400)
            thermal = bridge.readThermalTelemetry()
        }
    }

    private func updateNativeBatteryGpuPolicy() {
        guard strategy == .nativeSmart else {
            switch strategy {
            case .autoQuiet: policyStatus = autoGovernor.stage.rawValue
            case .monitorOnly: policyStatus = "不主动写入调频"
            case .manual: policyStatus = "手动参数生效中"
            case .nativeSmart: break
            }
            return
        }
        let onBattery = battery.powerSourceKnown && !battery.externalConnected
        guard lastOnBatteryState != onBattery || (!onBattery && bridge.gpuNeedsRestore && tickCounter % 10 == 0) else {
            return
        }
        lastOnBatteryState = onBattery
        policyStatus = bridge.applyBatteryGPU(onBattery)
    }

    private func savedPolicyEcMode() -> EcFanMode {
        let raw = Int32(defaults.integer(forKey: PrefKeys.savedEcFanMode))
        return EcFanMode(rawValue: raw) ?? .quiet
    }

    private func cancelEcBoostOverlay(restoreHardware: Bool) {
        let wasActive = (ecBoostOverlay != .none)
        let targetMode = ecBoostRestoreMode
        ecBoostOverlay = .none
        ecBoostElapsedSec = 0
        ecBoostS0CoolSec = 0
        autoEcHotStreak = 0
        if wasActive && restoreHardware {
            _ = bridge.setEcFanMode(targetMode)
        }
    }

    private func evaluateEcBoostOverlayOneSecond(latestThermal t: ThermalTelemetry) -> Bool {
        if autoEcCooldownSec > 0 {
            autoEcCooldownSec -= 1
        }

        switch ecBoostOverlay {
        case .manualQuickCool:
            ecBoostElapsedSec += 1
            let reachedCoolTarget = (t.ecTempC >= 0 && t.ecTempC <= 45)
            let alreadyStopped = (t.ecFanRpm == 0)
            let timedOut = (ecBoostElapsedSec >= manualQuickCoolMaxSec)
            if (ecBoostElapsedSec >= manualQuickCoolMinSec && (reachedCoolTarget || alreadyStopped)) || timedOut {
                cancelEcBoostOverlay(restoreHardware: true)
                return true
            }
            return false

        case .autoThermalAssist:
            ecBoostElapsedSec += 1
            if strategy != .autoQuiet || !isAutoQuietActive || !autoEcThermalAssistEnabled {
                cancelEcBoostOverlay(restoreHardware: true)
                return true
            }

            let isCoolIdle = (autoGovernor.stage == .s0Quiet) && (!t.tsensValid || t.maxTempC < 72.0)
            if isCoolIdle {
                ecBoostS0CoolSec += 1
            } else {
                ecBoostS0CoolSec = 0
            }

            if ecBoostElapsedSec >= 8 && isCoolIdle {
                let reachedQuietStop = (t.ecTempC >= 0 && t.ecTempC <= 46)
                let coolTimeCapHit = (ecBoostS0CoolSec >= autoEcAssistS0CoolMaxSec) && (!t.tsensValid || t.maxTempC < 65.0)
                if reachedQuietStop || coolTimeCapHit {
                    cancelEcBoostOverlay(restoreHardware: true)
                    autoEcCooldownSec = 20
                    return true
                }
            }
            return false

        case .none:
            guard strategy == .autoQuiet,
                  isAutoQuietActive,
                  autoEcThermalAssistEnabled,
                  t.ecModeRaw >= 0,
                  savedPolicyEcMode() == .quiet,
                  EcFanMode(rawValue: Int32(t.ecModeRaw)) == .quiet else {
                autoEcHotStreak = 0
                return false
            }

            let isHot = (t.tsensValid && t.maxTempC >= 82.0 && autoGovernor.stage != .s0Quiet) || (t.ecTempC >= 58)
            let isUrgentHot = (t.tsensValid && t.maxTempC >= 86.0) || (t.ecTempC >= 60)
            if isHot && (autoEcCooldownSec == 0 || isUrgentHot) {
                autoEcHotStreak += 1
            } else {
                autoEcHotStreak = 0
            }

            if autoEcHotStreak >= 3 {
                ecBoostRestoreMode = .quiet
                ecBoostOverlay = .autoThermalAssist
                ecBoostElapsedSec = 0
                ecBoostS0CoolSec = 0
                autoEcHotStreak = 0
                if !bridge.setEcFanMode(.performance) {
                    ecBoostOverlay = .none
                    lastErrorMessage = "高温自动联动 EC 0x15 写入失败"
                }
                return true
            }
            return false
        }
    }

    private func refreshAllTelemetry(recordPowerPoint: Bool = false) {
        battery = bridge.readBatteryTelemetry()
        thermal = bridge.readThermalTelemetry()
        network = bridge.readNetworkTelemetry()
        let preserveCfg = (Date().timeIntervalSince(lastAudioWriteAt) < 1.2) ? audio.config : nil
        audio = bridge.readAudioDspTelemetry(preserveConfig: preserveCfg)
        healCpuFreqIfNeeded()
        updateNativeBatteryGpuPolicy()

        if recordPowerPoint {
            thermal.pld = bridge.nextPLD()
            cpuPower = powerEstimator.recordSample(
                thermal: thermal,
                battery: battery,
                cpuSnapshot: cpuSnapshot,
                isDemoMode: bridge.isDemoMode
            )
        } else {
            cpuPower = powerEstimator.latestSnapshot
        }

        updateStatusBarAppearance()
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    private func currentMatchedProfile() -> ThermalProfilePreset? {
        if strategy == .autoQuiet && isAutoQuietActive {
            return .autoQuiet
        }
        return ThermalProfilePreset.match(telemetry: thermal)
    }

    private func pushStateToStore() {
        store.strategy = strategy
        store.policyStatus = policyStatus
        store.isRecordingCapture = (capture != nil)
        store.captureRemainingSec = capture?.remaining ?? 0
        if let activeCapture = capture {
            store.captureStatus = "正在采集 30 列 CSV（已录 \(activeCapture.recordedCount) 行 · 剩 \(activeCapture.remaining)s）"
        }
        store.battery = battery
        store.thermal = thermal
        store.audio = audio
        store.network = network
        store.cpuSnapshot = cpuSnapshot
        store.cpuPower = cpuPower
        store.powerHistory = powerEstimator.samples(for: store.selectedWindow)
        store.powerStats = powerEstimator.stats(for: store.selectedWindow)
        store.isAutoQuietActive = isAutoQuietActive
        store.autoStage = autoGovernor.stage
        store.matchedProfile = currentMatchedProfile()
        store.ecBoostOverlay = ecBoostOverlay
        store.ecBoostElapsedSec = ecBoostElapsedSec
        store.ecBoostMaxSec = manualQuickCoolMaxSec
        store.autoEcThermalAssistEnabled = autoEcThermalAssistEnabled
        store.displayStyle = currentDisplayStyle
        store.showNetSpeedInMenuBar = showNetSpeedInMenuBar
        store.autoRestoreOnLaunch = autoRestoreOnLaunch
        store.launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
        store.isAlwaysOnTop = isAlwaysOnTop
        store.lastErrorMessage = lastErrorMessage
    }

    private func updateStatusBarAppearance() {
        guard let button = statusItem.button else { return }

        let symbolName: String
        if battery.isLimited && battery.shipLimitHeld {
            symbolName = "powerplug.fill"
        } else if battery.isCharging {
            symbolName = "battery.100percent.bolt"
        } else {
            symbolName = "battery.75percent"
        }

        let tempText = thermal.tsensValid ? String(format: "%.0f°C", thermal.maxTempC) : "--°C"
        let fanPrefix: String
        switch ecBoostOverlay {
        case .manualQuickCool: fanPrefix = "❄️"
        case .autoThermalAssist: fanPrefix = "⚡"
        case .none: fanPrefix = ""
        }
        let fanText = thermal.ecFanRpm >= 0 ? "\(fanPrefix)\(thermal.ecFanRpm)" : "--"
        let cpuPowerText = String(format: "%.1fW", cpuPower.totalWatts)
        let currentSigned = formatSignedMa(battery.instantAmperageMa)
        let limitBadge = battery.isLimited ? "(\(battery.limitStopSoc)%)" : ""
        let autoBadge = isAutoQuietActive ? " | \(autoGovernor.stage.shortTag)" : ""
        let ecBoardTip = thermal.ecTempC >= 0 ? " | 板温 \(thermal.ecTempC)°C" : ""
        let recPrefix = (capture != nil) ? "● " : ""

        let titleText: String
        switch currentDisplayStyle {
        case .compact:
            titleText = " \(recPrefix)\(battery.percent)%\(limitBadge) · \(tempText) · \(fanText)"
        case .withCpuPower:
            titleText = " \(recPrefix)\(battery.percent)%\(limitBadge) · \(cpuPowerText) · \(tempText) · \(fanText)"
        case .withSysPower:
            let powerPart: String
            if let sysW = cpuPower.displayPld?.systemW ?? cpuPower.batterySystemWatts {
                powerPart = String(format: "%.1f/%.1fW", sysW, cpuPower.totalWatts)
            } else {
                powerPart = cpuPowerText
            }
            titleText = " \(recPrefix)\(battery.percent)%\(limitBadge) · \(powerPart) · \(tempText) · \(fanText)"
        case .withCurrent:
            titleText = " \(recPrefix)\(battery.percent)%\(limitBadge) \(currentSigned) · \(tempText) · \(fanText)"
        case .minimal:
            let overlaySuffix = fanPrefix.isEmpty ? "" : " \(fanPrefix)"
            titleText = " \(recPrefix)\(battery.percent)%\(limitBadge)\(overlaySuffix)"
        }

        let showNet = showNetSpeedInMenuBar
        let isDarkBar = Self.isDarkAppearance(button.effectiveAppearance)
        lastObservedIsDarkBar = isDarkBar
        let txText = network.compactTxText
        let rxText = network.compactRxText
        let txActive = network.txBytesPerSec >= NetworkSpeedFormatter.menuBarIdleThresholdBps
        let rxActive = network.rxBytesPerSec >= NetworkSpeedFormatter.menuBarIdleThresholdBps

        let renderKey = StatusBarRenderKey(
            symbolName: symbolName,
            titleText: titleText,
            showNetSpeed: showNet,
            isDarkBar: showNet ? isDarkBar : false,
            txText: showNet ? txText : "",
            rxText: showNet ? rxText : "",
            txActive: showNet ? txActive : false,
            rxActive: showNet ? rxActive : false
        )

        isUpdatingStatusBar = true
        defer { isUpdatingStatusBar = false }

        // 静止桌面防 GPU 唤醒优化：文本与双行网速（含均 0K 静默态）完全未变化时直接跳过菜单栏重绘
        if renderKey != lastStatusRenderKey {
            lastStatusRenderKey = renderKey
            if showNet {
                if !button.attributedTitle.string.isEmpty {
                    button.attributedTitle = NSAttributedString(string: "")
                }
                if button.imagePosition != .imageOnly {
                    button.imagePosition = .imageOnly
                }
                button.image = renderCompositeStatusImage(
                    symbolName: symbolName,
                    titleText: titleText,
                    isDarkBar: isDarkBar,
                    txText: txText,
                    rxText: rxText,
                    txActive: txActive,
                    rxActive: rxActive
                )
            } else {
                if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "X1E 电源与散热状态") {
                    image.isTemplate = true
                    button.image = image
                    if button.imagePosition != .imageLeading {
                        button.imagePosition = .imageLeading
                    }
                }
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                ]
                button.attributedTitle = NSAttributedString(string: titleText, attributes: attrs)
            }
        } else if network.isMenuBarIdle && !store.isUIVisible {
            // 上下行均为 0K 且其余遥测指纹未变时，跳过 toolTip 更新避免触碰菜单栏按钮状态
            return
        }

        let sysTip = cpuPower.batterySystemWatts.map { String(format: " | 整机 %.1fW", $0) } ?? ""
        let netIfaceLabel = network.isConnected ? (network.activeInterface.isEmpty ? "物理网卡" : network.activeInterface) : "无连接"
        let netTip = " | 网络(\(netIfaceLabel)) ↓\(NetworkSpeedFormatter.detailedRate(network.rxBytesPerSec)) ↑\(NetworkSpeedFormatter.detailedRate(network.txBytesPerSec)) (累计 ↓\(NetworkSpeedFormatter.totalBytes(network.totalRxBytes)) ↑\(NetworkSpeedFormatter.totalBytes(network.totalTxBytes)))"
        let newToolTip = "策略: \(strategy.shortTitle) | 电量 \(battery.percent)% | CPU \(cpuPowerText) (\(cpuPower.source.shortBadge))\(sysTip) | \(battery.stateLabel) \(currentSigned) | 限充 \(battery.limitStopSoc)% | SoC \(tempText)\(ecBoardTip) | 风扇 \(fanText) RPM\(autoBadge)\(netTip)\n左键打开/收起独立悬浮窗 · 右键快捷菜单"
        if button.toolTip != newToolTip {
            button.toolTip = newToolTip
        }
    }

    /// 渲染样式 A 组合菜单栏图像（电池符号 + 单行遥测 + 彩色双行上下堆叠网速：上粉紫 #EB88FF / 下蔚蓝 #3EAAFF）
    private func renderCompositeStatusImage(
        symbolName: String,
        titleText: String,
        isDarkBar: Bool,
        txText: String,
        rxText: String,
        txActive: Bool,
        rxActive: Bool
    ) -> NSImage {
        let barHeight: CGFloat = 22.0
        let primaryColor = isDarkBar
            ? NSColor.white
            : NSColor.black.withAlphaComponent(0.88)
        let separatorColor = isDarkBar
            ? NSColor.white.withAlphaComponent(0.24)
            : NSColor.black.withAlphaComponent(0.22)

        // 参考色板：深色菜单栏直出 #EB88FF（上行粉紫）与 #3EAAFF（下行蔚蓝），浅色菜单栏同色相提对比
        let baseTxColor = isDarkBar
            ? NSColor(srgbRed: 0.922, green: 0.533, blue: 1.000, alpha: 1.0)
            : NSColor(srgbRed: 0.690, green: 0.220, blue: 0.800, alpha: 1.0)
        let baseRxColor = isDarkBar
            ? NSColor(srgbRed: 0.243, green: 0.667, blue: 1.000, alpha: 1.0)
            : NSColor(srgbRed: 0.000, green: 0.435, blue: 0.839, alpha: 1.0)
        let txColor = txActive ? baseTxColor : baseTxColor.withAlphaComponent(0.88)
        let rxColor = rxActive ? baseRxColor : baseRxColor.withAlphaComponent(0.88)

        let symCfg = NSImage.SymbolConfiguration(pointSize: 13.0, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [primaryColor]))
        let symImg = NSImage(systemSymbolName: symbolName, accessibilityDescription: "X1E 电源与实时网速")?
            .withSymbolConfiguration(symCfg)
        let iconSize = symImg?.size ?? NSSize(width: 17.0, height: 11.0)

        let titleFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        let titleAttr = NSAttributedString(
            string: titleText,
            attributes: [.font: titleFont, .foregroundColor: primaryColor]
        )
        let titleSize = titleAttr.size()

        let netFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let arrowFont = NSFont.systemFont(ofSize: 8.5, weight: .bold)

        let upArrow = NSAttributedString(string: "↑", attributes: [.font: arrowFont, .foregroundColor: txColor])
        let downArrow = NSAttributedString(string: "↓", attributes: [.font: arrowFont, .foregroundColor: rxColor])
        let txValAttr = NSAttributedString(string: txText, attributes: [.font: netFont, .foregroundColor: txColor])
        let rxValAttr = NSAttributedString(string: rxText, attributes: [.font: netFont, .foregroundColor: rxColor])

        let arrowColWidth: CGFloat = 6.5
        let arrowGap: CGFloat = 1.5
        let valueColWidth: CGFloat = max(31.0, ceil(max(txValAttr.size().width, rxValAttr.size().width)))
        let netBlockWidth = arrowColWidth + arrowGap + valueColWidth

        let sepGapBefore: CGFloat = 5.5
        let sepLineWidth: CGFloat = 1.0
        let sepGapAfter: CGFloat = 5.0

        let iconX: CGFloat = 0.0
        let titleX = iconX + iconSize.width
        let sepX = titleX + ceil(titleSize.width) + sepGapBefore
        let netX = sepX + sepLineWidth + sepGapAfter
        let totalWidth = ceil(netX + netBlockWidth + 1.0)

        let composite = NSImage(size: NSSize(width: totalWidth, height: barHeight), flipped: false) { _ in
            if let sym = symImg {
                let iconY = ((barHeight - iconSize.height) * 0.5).rounded(.toNearestOrAwayFromZero)
                sym.draw(in: NSRect(x: iconX, y: iconY, width: iconSize.width, height: iconSize.height))
            }

            let titleY = (barHeight - titleSize.height) * 0.5 + 0.5
            titleAttr.draw(at: NSPoint(x: titleX, y: titleY))

            // 细竖分隔微线，清晰隔开功耗/风扇区与彩色双行网速区
            separatorColor.setFill()
            NSBezierPath.fill(NSRect(x: sepX, y: 5.5, width: sepLineWidth, height: 11.0))

            // 样式 A：双行上下堆叠（上 ↑ 粉紫上行 / 下 ↓ 蔚蓝下行），左箭头对齐 + 右等宽数字右对齐
            let txLineSize = txValAttr.size()
            let rxLineSize = rxValAttr.size()
            let topY = barHeight - txLineSize.height + 0.5
            let bottomY: CGFloat = 0.5

            upArrow.draw(at: NSPoint(x: netX, y: topY + 0.5))
            downArrow.draw(at: NSPoint(x: netX, y: bottomY + 0.5))

            let valRightEdge = netX + netBlockWidth
            txValAttr.draw(at: NSPoint(x: valRightEdge - txLineSize.width, y: topY))
            rxValAttr.draw(at: NSPoint(x: valRightEdge - rxLineSize.width, y: bottomY))
            return true
        }
        composite.isTemplate = false
        return composite
    }

    // MARK: - DashboardActionDelegate 交互处理

    func handleSelectStrategy(_ newStrategy: ControlStrategy) {
        guard strategy != newStrategy else { return }
        cancelPendingWakeVerify()

        // 从原生节能切出时，先无损还原离电 GPU 节能参数
        if strategy == .nativeSmart {
            policyStatus = bridge.applyBatteryGPU(false)
            if bridge.gpuNeedsRestore {
                lastErrorMessage = policyStatus
                pushStateToStore()
                return
            }
        }

        // 若正在高温自动借调，切离静音自适应时还原 EC；保留用户主动开启的一键速冷不受干扰
        if ecBoostOverlay == .autoThermalAssist && newStrategy != .autoQuiet {
            cancelEcBoostOverlay(restoreHardware: true)
        }

        strategy = newStrategy
        defaults.set(strategy.rawValue, forKey: PrefKeys.strategy)
        lastOnBatteryState = nil
        lastErrorMessage = nil

        switch newStrategy {
        case .nativeSmart:
            isAutoQuietActive = false
            // 若从定频模式切回原生节能，自动帮用户平滑恢复 gov=3
            if thermal.cpufreqGov != 3 {
                _ = bridge.setSysctlInt("debug.x1e_cpufreq_gov", value: 3)
            }
        case .autoQuiet:
            isAutoQuietActive = true
            autoGovernor.resetToQuiet()
            cpuSampler.reset()
            defaults.set(ThermalProfilePreset.autoQuiet.rawValue, forKey: PrefKeys.savedThermalProfile)
            defaults.set(Int(EcFanMode.quiet.rawValue), forKey: PrefKeys.savedEcFanMode)
            let errs = bridge.applyThermalProfile(.autoQuiet)
            if !errs.isEmpty {
                lastErrorMessage = "切换静音自适应部分参数失败: \(errs.joined(separator: ", "))"
            }
        case .monitorOnly:
            isAutoQuietActive = false
        case .manual:
            isAutoQuietActive = false
        }

        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleRestoreNativeGov() {
        let ok = bridge.setSysctlInt("debug.x1e_cpufreq_gov", value: 3)
        lastErrorMessage = ok ? nil : "恢复内核动态调频 gov=3 失败"
        lastOnBatteryState = nil
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleCapturePower(minutes: Int) {
        if capture != nil {
            finishCapture()
            pushStateToStore()
            updateStatusBarAppearance()
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Yoga7x-power-\(Int(Date().timeIntervalSince1970)).csv"
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            self.captureURL = url
            self.capture = PowerCapture(minutes: minutes)
            self.store.captureStatus = "已开始录制 \(minutes) 分钟 CSV…"
            self.pushStateToStore()
            self.updateStatusBarAppearance()
        }
    }

    private func finishCapture() {
        guard let recording = capture, let url = captureURL else { return }
        do {
            try (recording.rows.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            store.captureStatus = "\(recording.summary)（已保存）"
        } catch {
            lastErrorMessage = "CSV 保存失败: \(error.localizedDescription)"
            store.captureStatus = "CSV 保存失败"
        }
        capture = nil
        captureURL = nil
        store.isRecordingCapture = false
        store.captureRemainingSec = 0
    }

    func handleSelectBatteryPreset(_ preset: BatteryLimitPreset) {
        lastErrorMessage = nil
        defaults.set(preset.rawValue, forKey: PrefKeys.savedBatteryLimit)
        store.isApplyingBatteryLimit = true

        bridge.applyBatteryLimit(preset) { [weak self] res in
            guard let self = self else { return }
            self.store.isApplyingBatteryLimit = false
            switch res {
            case .success:
                self.lastErrorMessage = nil
                self.refreshAllTelemetry(recordPowerPoint: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    self.refreshAllTelemetry(recordPowerPoint: false)
                }
            case .failure(let err):
                self.lastErrorMessage = err.localizedDescription
                self.refreshAllTelemetry(recordPowerPoint: false)
                self.showAlert(title: "设置充电上限失败", message: err.localizedDescription)
            }
        }
    }

    func handleSelectThermalProfile(_ profile: ThermalProfilePreset) {
        cancelPendingWakeVerify()
        cancelEcBoostOverlay(restoreHardware: false)

        if strategy == .nativeSmart {
            _ = bridge.applyBatteryGPU(false)
            lastOnBatteryState = nil
        }

        defaults.set(profile.rawValue, forKey: PrefKeys.savedThermalProfile)
        defaults.set(Int(profile.pairedEcMode.rawValue), forKey: PrefKeys.savedEcFanMode)

        if profile == .autoQuiet {
            strategy = .autoQuiet
            defaults.set(strategy.rawValue, forKey: PrefKeys.strategy)
            isAutoQuietActive = true
            autoGovernor.resetToQuiet()
            cpuSampler.reset()
        } else {
            strategy = .manual
            defaults.set(strategy.rawValue, forKey: PrefKeys.strategy)
            isAutoQuietActive = false
        }

        let errs = bridge.applyThermalProfile(profile)
        lastErrorMessage = errs.isEmpty ? nil : "部分参数写入失败: \(errs.joined(separator: ", "))"
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleSelectEcFanMode(_ mode: EcFanMode) {
        cancelEcBoostOverlay(restoreHardware: false)
        defaults.set(Int(mode.rawValue), forKey: PrefKeys.savedEcFanMode)
        let ok = bridge.setEcFanMode(mode)
        lastErrorMessage = ok ? nil : "EC 固件档位 \(mode.hexLabel) 写入失败"
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleQuickCool() {
        if ecBoostOverlay == .manualQuickCool {
            cancelEcBoostOverlay(restoreHardware: true)
            lastErrorMessage = nil
            refreshAllTelemetry(recordPowerPoint: false)
            return
        }

        let t = bridge.readThermalTelemetry()
        guard t.ecModeRaw >= 0 else {
            lastErrorMessage = "当前内核未接入 EC 温控切换接口"
            refreshAllTelemetry(recordPowerPoint: false)
            return
        }
        if t.ecFanRpm == 0 && t.ecTempC >= 0 && t.ecTempC <= 45 && EcFanMode(rawValue: Int32(t.ecModeRaw)) == .quiet {
            lastErrorMessage = nil
            refreshAllTelemetry(recordPowerPoint: false)
            return
        }

        let restoreTarget = (ecBoostOverlay == .autoThermalAssist) ? ecBoostRestoreMode : savedPolicyEcMode()
        ecBoostRestoreMode = (restoreTarget == .performance) ? .quiet : restoreTarget
        ecBoostOverlay = .manualQuickCool
        ecBoostElapsedSec = 0
        ecBoostS0CoolSec = 0
        autoEcHotStreak = 0

        let ok = bridge.setEcFanMode(.performance)
        if !ok {
            ecBoostOverlay = .none
            lastErrorMessage = "启动速冷失败：写入 EC 0x15 失败"
        } else {
            lastErrorMessage = nil
        }
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleAutoEcAssist() {
        autoEcThermalAssistEnabled.toggle()
        if !autoEcThermalAssistEnabled && ecBoostOverlay == .autoThermalAssist {
            cancelEcBoostOverlay(restoreHardware: true)
        }
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleGpuSlumber() {
        let next: Int32 = (thermal.gpuSlumberMode > 0) ? 0 : 1
        applySingleSysctl("debug.x1e_gpu_slumber", value: next)
    }

    func handleToggleInputBoostOff() {
        yieldControlToManual()
        let next: Int32 = (thermal.inputBoost == 0) ? 1 : 0
        applySingleSysctl("debug.x1e_input_boost", value: next)
    }

    func handleToggleDdrFloorOff() {
        yieldControlToManual()
        let next: Int32 = (thermal.ddrBwFloor == 0) ? 1 : 0
        applySingleSysctl("debug.x1e_ddr_bw_floor", value: next)
    }

    func handleSelectCpuMode(tag: Int) {
        yieldControlToManual()
        let ok: Bool
        if tag < 0 {
            ok = bridge.setSysctlInt("debug.x1e_cpufreq_gov", value: Int32(-tag))
        } else {
            ok = bridge.setFixedCpuFreq(khz: Int32(tag))
        }
        lastErrorMessage = ok ? nil : "CPU 调频写入失败"
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleSelectThermalLimitC(_ tempC: Int) {
        yieldControlToManual()
        applySingleSysctl("debug.x1e_thermal_limit_c", value: Int32(tempC))
    }

    func handleSelectDisplayStyle(_ style: StatusBarDisplayStyle) {
        currentDisplayStyle = style
        lastStatusRenderKey = nil
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleShowNetSpeedInMenuBar() {
        showNetSpeedInMenuBar.toggle()
        lastStatusRenderKey = nil
        updateStatusBarAppearance()
        if store.isUIVisible {
            pushStateToStore()
        }
    }

    func handleToggleAutoRestore() {
        autoRestoreOnLaunch.toggle()
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = "自启设置失败: \(error.localizedDescription)"
            showAlert(title: "开机自启切换失败", message: error.localizedDescription)
        }
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleToggleDetachedWindow() {
        toggleDetachedWindow(relativeTo: statusItem.button)
    }

    func handleToggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        detachedPanel?.level = isAlwaysOnTop ? .floating : .normal
        store.isAlwaysOnTop = isAlwaysOnTop
    }

    func handleCopyDiagnosticSnapshot() {
        refreshAllTelemetry(recordPowerPoint: false)
        let autoDesc = (strategy == .autoQuiet && isAutoQuietActive)
            ? "开启 (\(autoGovernor.stage.rawValue))"
            : "关闭（\(strategy.shortTitle)）"
        let assistDesc: String
        switch ecBoostOverlay {
        case .manualQuickCool:
            assistDesc = "一键速冷中 (已吹 \(ecBoostElapsedSec)s / 回切 \(ecBoostRestoreMode.hexLabel))"
        case .autoThermalAssist:
            assistDesc = "高温自动联动 0x15 排热中 (已吹 \(ecBoostElapsedSec)s / S0吹冷 \(ecBoostS0CoolSec)s)"
        case .none:
            assistDesc = autoEcThermalAssistEnabled ? "高温自动联动=开（待命）" : "高温自动联动=关"
        }
        let stats = powerEstimator.stats(for: store.selectedWindow)
        let text = bridge.buildDiagnosticSnapshot(
            strategy: strategy,
            policyNote: policyStatus.isEmpty ? strategy.description : policyStatus,
            battery: battery,
            thermal: thermal,
            power: cpuPower,
            powerStats: stats,
            autoModeNote: autoDesc,
            ecAssistNote: assistDesc,
            cpuSnapshot: cpuSnapshot,
            network: network
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.showCopiedFeedback()
    }

    func handleManualRefresh() {
        refreshAllTelemetry(recordPowerPoint: false)
    }

    func handleClearError() {
        lastErrorMessage = nil
        store.lastErrorMessage = nil
    }

    func handleQuitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - 仿 SoundSource 四扬声器音效工坊控制（0.15s 免密码实时热切）

    private func persistAudioConfig(_ next: AudioStudioConfig, debounce: Bool) {
        audio.config = next
        store.audio.config = next
        lastAudioWriteAt = Date()
        audioSaveWorkItem?.cancel()

        let writeBlock = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.bridge.isDemoMode { return }
            do {
                try AudioConfigStore.shared.saveConfig(next)
                DispatchQueue.main.async {
                    self.lastErrorMessage = nil
                    self.store.lastErrorMessage = nil
                }
            } catch {
                DispatchQueue.main.async {
                    self.lastErrorMessage = "写入音效配置失败：\(error.localizedDescription)"
                    self.store.lastErrorMessage = self.lastErrorMessage
                }
            }
        }
        audioSaveWorkItem = writeBlock
        if debounce {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.06, execute: writeBlock)
        } else {
            DispatchQueue.global(qos: .userInitiated).async(execute: writeBlock)
        }
    }

    func handleSelectAudioPreset(_ preset: AudioDspPreset) {
        var next = preset.defaultConfig
        // 严格保留当前已标定的物理通道映射（新内核默认 [0,1,2,3]）与麦克风降噪设置，并自动退出单通道定位
        next.channelMap = audio.config.channelMap
        next.soloChannel = -1
        next.preserveMicSettings(from: audio.config)
        persistAudioConfig(next, debounce: false)
    }

    func handleToggleAudioBypass(enabled: Bool) {
        var next = audio.config
        next.bypass = !enabled
        persistAudioConfig(next, debounce: false)
    }

    func handleUpdateAudioConfig(_ config: AudioStudioConfig) {
        persistAudioConfig(config, debounce: true)
    }

    func handleResetAudioSolo() {
        var next = audio.config
        next.soloChannel = -1
        persistAudioConfig(next, debounce: false)
    }

    func handleSaveCustomAudioPreset(name: String) {
        var list = audio.customPresets
        if let idx = list.firstIndex(where: { $0.name == name }) {
            list[idx].config = audio.config
        } else {
            list.append(CustomAudioPreset(name: name, config: audio.config))
        }
        AudioConfigStore.shared.saveCustomPresets(list)
        audio.customPresets = list
        store.audio.customPresets = list
    }

    func handleApplyCustomAudioPreset(_ preset: CustomAudioPreset) {
        var next = preset.config
        next.channelMap = audio.config.channelMap
        next.soloChannel = -1
        next.preserveMicSettings(from: audio.config)
        persistAudioConfig(next, debounce: false)
    }

    func handleDeleteCustomAudioPreset(id: UUID) {
        let list = audio.customPresets.filter { $0.id != id }
        AudioConfigStore.shared.saveCustomPresets(list)
        audio.customPresets = list
        store.audio.customPresets = list
    }

    // MARK: - AI 降噪麦克风控制（CoreAudio 切默认麦 + 0.15s 免密码热调）

    func handleSelectDefaultMic(useNoiseReduced: Bool) {
        let ok = bridge.setDefaultInputDevice(useNoiseReduced: useNoiseReduced)
        if !ok {
            lastErrorMessage = useNoiseReduced
                ? "未找到 AI 降噪麦（Yoga Slim 7x Mic），请确认已安装 X1EAudio.driver v2.2+"
                : "切换原始双麦失败"
            store.lastErrorMessage = lastErrorMessage
        } else {
            lastErrorMessage = nil
            store.lastErrorMessage = nil
        }
        audio.micDevice = bridge.readMicInputDeviceState()
        store.audio.micDevice = audio.micDevice
    }

    func handleToggleMicMute() {
        var next = audio.config
        next.micMute.toggle()
        persistAudioConfig(next, debounce: false)
    }

    func handleSelectMicPreset(_ preset: MicNoisePreset) {
        var next = audio.config
        next.micNsEnable = true
        next.micNsStrength = preset.strength
        next.micVadGate = preset.vadGate
        persistAudioConfig(next, debounce: false)
    }

    private func yieldControlToManual() {
        cancelPendingWakeVerify()
        if strategy == .nativeSmart {
            _ = bridge.applyBatteryGPU(false)
            lastOnBatteryState = nil
        }
        isAutoQuietActive = false
        if strategy != .manual {
            strategy = .manual
            defaults.set(strategy.rawValue, forKey: PrefKeys.strategy)
        }
        defaults.set("manual", forKey: PrefKeys.savedThermalProfile)
    }

    private func applySingleSysctl(_ key: String, value: Int32) {
        let ok = bridge.setSysctlInt(key, value: value)
        lastErrorMessage = ok ? nil : "写入 \(key)=\(value) 失败"
        refreshAllTelemetry(recordPowerPoint: false)
    }

    // MARK: - 格式化与系统弹窗

    private func formatSignedMa(_ ma: Int) -> String {
        if ma > 0 { return "+\(ma) mA" }
        if ma < 0 { return "\(ma) mA" }
        return "0 mA"
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
