import SwiftUI
import JuicebarCore

/// Renders fixture views offscreen; never captures the user's desktop.
@MainActor enum PreviewRenderer {
    static func verifyActivityPersistence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try HistoryDatabase(path: directory.appendingPathComponent("usage.sqlite").path)
        let event = ActivityEvent(id: "persist", source: .claude, date: Date(), model: "claude-opus-5", tokens: 120, usage: TokenBreakdown(input: 100, output: 20))
        try database.write(ActivityReport(events: [event]), key: "activity-report-v2")
        let root = ActivityLogs.Root(source: .pi, url: directory.appendingPathComponent("custom-sessions"))
        try database.write([root], key: "activity-roots")
        let reopened = AppStore(directory: directory)
        await reopened.waitUntilReady()
        guard reopened.activity?.days.first?.tokens == 120, reopened.activity?.days.first?.apiCost ?? 0 > 0,
              reopened.activityRoots == [root] else {
            throw ProviderFailure.unavailable("Restart lost the cached usage and cost")
        }
        print("Activity, costs and custom log folders survive restart, before any import starts")
    }
    /// MenuBarExtra proposes an intrinsic size, unlike our fixed-size screenshot previews.
    static func verifyTrayLayout() throws {
        try verifyTrayScrolling()
        try verifyQuotaColor()
        let store = AppStore(demo: true)
        let reaches = store.accounts.map { store.weeklyReach(for: $0).filter(\.isRelevant) }
        print("Weekly reach in demo: " + reaches.map { $0.map { "\($0.longWindowID) load \(String(format: "%.2f", $0.load)), expiring \(Int($0.expiring.rounded()))" }.joined(separator: ", ") }.joined(separator: " | "))
        guard reaches[0].contains(where: { $0.expiring >= 1 }), reaches[1].contains(where: { $0.expiring < 0.5 }), reaches[2].isEmpty else {
            throw ProviderFailure.unavailable("Demo must show one expiring and one tight weekly reach")
        }
        let host = NSHostingView(rootView: TrayMinimumSize { TrayView(store: store, maximumHeight: 1000) })
        let size = host.fittingSize
        print("Tray minimum size: \(Int(size.width)) × \(Int(size.height)); demo accounts: \(store.accounts.count)")
        let capped = NSHostingView(rootView: TrayMinimumSize { TrayView(store: store, maximumHeight: 500) }).fittingSize
        print("Tray with 500 pt available: \(Int(capped.height)) pt")
        guard size.height > 600, size.height < 1000, abs(capped.height - 500) < 1 else {
            throw ProviderFailure.unavailable("Tray must fit all demo accounts and only scroll at the available screen height")
        }
        let claudeID = store.accounts.first { $0.provider == .claude }!.id
        for id in ["nimbus_quill", "iguana_necktie", "future_internal"] {
            store.snapshots[claudeID]?.windows.append(QuotaWindow(id: id, title: id, usedPercent: 0))
        }
        let withInternalRows = NSHostingView(rootView: TrayMinimumSize { TrayView(store: store, maximumHeight: 1000) }).fittingSize
        guard abs(withInternalRows.height - size.height) < 1 else {
            throw ProviderFailure.unavailable("Internal Claude fields must not occupy popover space")
        }
        for index in 0..<20 {
            store.snapshots[claudeID]?.windows.append(QuotaWindow(id: "model.Extra-\(index)", title: "Extra \(index)", usedPercent: 10))
        }
        let manyLimits = NSHostingView(rootView: TrayMinimumSize { TrayView(store: store, maximumHeight: 1000) }).fittingSize
        guard abs(manyLimits.height - 1000) < 1 else {
            throw ProviderFailure.unavailable("Many limits must stay within the screen height")
        }
    }
    private static func verifyTrayScrolling() throws {
        let store = AppStore(demo: true)
        for height: CGFloat in [1000, 500] {
            let host = NSHostingView(rootView: TrayView(store: store, maximumHeight: height))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            func scrollViews(in view: NSView) -> [NSScrollView] {
                (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
            }
            let scrolls = scrollViews(in: host)
            print("Tray at \(Int(height)) pt: \(scrolls.count) scroll views; vertical indicators: \(scrolls.filter(\.hasVerticalScroller).count)")
            defer { window.close() }
            if height == 1000 {
                guard scrolls.isEmpty else { throw ProviderFailure.unavailable("A fitting tray must not create a scroll view") }
            } else {
                guard scrolls.count == 1, !scrolls[0].hasVerticalScroller,
                      let document = scrolls[0].documentView,
                      document.frame.height > scrolls[0].contentView.bounds.height else {
                    throw ProviderFailure.unavailable("An overflowing tray must scroll without a persistent indicator")
                }
                scrolls[0].contentView.scroll(to: NSPoint(x: 0, y: 50))
                guard scrolls[0].contentView.bounds.minY > 0 else {
                    throw ProviderFailure.unavailable("Hidden indicators must not prevent scrolling")
                }
            }
        }
    }
    /// Reproduces the reported 10% remaining / 6% expected balance without live accounts.
    private static func verifyQuotaColor() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = QuotaWindow(id: "week", title: "Woche", usedPercent: 90,
                                 resetsAt: now.addingTimeInterval(10 * 3600 + 35 * 60), duration: 604800)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("quota-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try renderView(QuotaBar(window: window, color: .blue, now: now, compact: true).padding(16),
                       size: NSSize(width: 380, height: 100), appearance: NSAppearance(named: .darkAqua)!, to: url)
        let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url))!
        var redPixels = 0
        var bluePixels = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   color.alphaComponent > 0.5, color.redComponent > 0.7,
                   color.greenComponent < 0.4, color.blueComponent < 0.4 { redPixels += 1 }
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   color.alphaComponent > 0.5, color.blueComponent > 0.7,
                   color.redComponent < 0.4 { bluePixels += 1 }
            }
        }
        print("Quota with 10% remaining and 6% expected: \(redPixels) red pixels")
        guard redPixels == 0, bluePixels > 0 else {
            throw ProviderFailure.unavailable("A balance above the expected remaining quota must keep its provider color")
        }
    }
    static func render() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".artifacts/previews")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = AppStore(demo: true)
        if let activity = store.activity {
            let since = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: store.now))!
            try renderView(ActivityCalendar(days: activity.days.filter { $0.day >= since }, now: store.now, numberOfDays: 30).padding(24).frame(width: 700, height: 280).background(Color(nsColor: .windowBackgroundColor)),
                           size: NSSize(width: 700, height: 280), appearance: NSAppearance(named: .aqua)!,
                           to: directory.appendingPathComponent("calendar-30.png"))
        }
        for (index, page) in Page.allCases.enumerated() {
            for dark in [false, true] {
                let width: CGFloat = dark ? 840 : 1060
                let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
                NSApp.appearance = appearance
                let view = DashboardView(store: store, page: page).frame(width: width, height: 760)
                    .environment(\.colorScheme, dark ? .dark : .light)
                try renderView(view, size: NSSize(width: width, height: 760), appearance: appearance,
                               to: directory.appendingPathComponent("\(index)-\(dark ? "dark-narrow" : "light").png"))
            }
        }
        for (name, page) in [("overview", Page.overview), ("usage", Page.usage)] {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            try renderView(DashboardView(store: store, page: page).frame(width: 1280, height: 800).environment(\.colorScheme, .dark),
                           size: NSSize(width: 1280, height: 800), appearance: NSAppearance(named: .darkAqua)!,
                           to: directory.appendingPathComponent("store-\(Localization.language)-\(name).png"))
        }
        try renderUsageFreshness(store: store, directory: directory)
        NSApp.appearance = NSAppearance(named: .aqua)
        try renderView(AboutView().buttonStyle(JuiceButtonStyle()).tint(Palette.accent).padding(24).frame(width: 640).background(Color(nsColor: .windowBackgroundColor)),
                       size: NSSize(width: 640, height: 360), appearance: NSAppearance(named: .aqua)!, to: directory.appendingPathComponent("about.png"))
        try renderView(TrayView(store: store).background(Color(nsColor: .windowBackgroundColor)),
                       size: NSHostingView(rootView: TrayView(store: store)).fittingSize, appearance: NSAppearance(named: .aqua)!, to: directory.appendingPathComponent("tray.png"))
        try renderView(AccountEditor(store: store, configuration: AccountConfiguration(provider: .openaiAPI)).background(Color(nsColor: .windowBackgroundColor)),
                       size: NSSize(width: 600, height: 540), appearance: NSAppearance(named: .aqua)!, to: directory.appendingPathComponent("account-editor.png"))
        try renderView(AccountEditor(store: store, configuration: AccountConfiguration(provider: .opencodeGo)).background(Color(nsColor: .windowBackgroundColor)),
                       size: NSSize(width: 600, height: 780), appearance: NSAppearance(named: .aqua)!, to: directory.appendingPathComponent("go-editor.png"))
        for kind in [ProviderKind.antigravity, .devin] {
            let editor = AccountEditor(store: store, configuration: AccountConfiguration(provider: kind))
                .background(Color(nsColor: .windowBackgroundColor))
            try renderView(editor, size: NSSize(width: 600, height: 540), appearance: NSAppearance(named: .aqua)!,
                           to: directory.appendingPathComponent("\(kind.rawValue)-editor.png"))
        }
        try renderView(AddResetView(store: store).background(Color(nsColor: .windowBackgroundColor)),
                       size: NSSize(width: 536, height: 350), appearance: NSAppearance(named: .aqua)!, to: directory.appendingPathComponent("reset-editor.png"))
        try renderView(DashboardView(store: store, page: .alerts).frame(width: 1060, height: 1600),
                       size: NSSize(width: 1060, height: 1600), appearance: NSAppearance(named: .aqua)!, to: directory.appendingPathComponent("warnings-full.png"))
        try renderView(DashboardView(store: store, page: .settings).frame(width: 1060, height: 1900),
                       size: NSSize(width: 1060, height: 1900), appearance: NSAppearance(named: .aqua)!, to: directory.appendingPathComponent("settings-full.png"))
        try renderView(DashboardView(store: store, page: .usage).frame(width: 1060, height: 1800),
                       size: NSSize(width: 1060, height: 1800), appearance: NSAppearance(named: .aqua)!, to: directory.appendingPathComponent("usage-full.png"))
        try renderView(TrayLabel(store: store).padding(12).background(Color.white),
                       size: NSSize(width: 360, height: 45), appearance: NSAppearance(named: .aqua)!, to: directory.appendingPathComponent("menubar.png"))
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try renderView(TrayLabel(store: store).padding(12).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark),
                       size: NSSize(width: 360, height: 45), appearance: NSAppearance(named: .darkAqua)!, to: directory.appendingPathComponent("menubar-dark.png"))
        // Website artwork uses the exact menu image shown by the shipping app.
        let menuImage = MenuLimitImage.make(meters: store.trayMeters, mode: store.settings.displayMode,
                                           appearance: NSAppearance(named: .darkAqua), expiring: store.expiringCount > 0)
        try writeMenuImage(menuImage, to: directory.appendingPathComponent("menu-limits.png"))
        try renderMenuPopover(store: store, to: directory.appendingPathComponent("menu-popover-\(Localization.language).png"))
        try renderQuotaStates(to: directory)
        try renderWeeklyReach(to: directory)
        try renderWorkSchedule(to: directory)
        print("Rendered previews: \(directory.path)")
    }
    private static func writeMenuImage(_ menuImage: NSImage, to url: URL) throws {
        let pixels = NSSize(width: menuImage.size.width * 2, height: menuImage.size.height * 2)
        guard let menuBitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: menuBitmap) else {
            throw ProviderFailure.unavailable("Menu artwork bitmap unavailable")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        menuImage.draw(in: NSRect(origin: .zero, size: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard let menuPNG = menuBitmap.representation(using: .png, properties: [:]) else {
            throw ProviderFailure.unavailable("Menu artwork encoding failed")
        }
        try menuPNG.write(to: url)
    }
    private static func renderQuotaStates(to directory: URL) throws {
        let store = AppStore(demo: true)
        let now = store.now
        store.snapshots["demo-codex"]?.windows = [
            QuotaWindow(id: "week", title: tr("Woche"), usedPercent: 90,
                        resetsAt: now.addingTimeInterval(38100), duration: 604800)
        ]
        // Include the reported balance plus every hint and a window without pace data.
        store.snapshots["demo-claude"]?.windows = [
            QuotaWindow(id: "five_hour", title: tr("5 Stunden"), usedPercent: 10,
                        resetsAt: now.addingTimeInterval(14400), duration: 18000),
            QuotaWindow(id: "seven_day", title: tr("Woche"), usedPercent: 90,
                        resetsAt: now.addingTimeInterval(38100), duration: 604800),
            QuotaWindow(id: "model.fable", title: "Fable · \(tr("Woche"))", usedPercent: 100,
                        resetsAt: now.addingTimeInterval(86400), duration: 604800)
        ]
        let snapshot = store.snapshots["demo-claude"]!
        store.history["demo-claude"] = [600.0, 300.0].map { age in
            var sample = snapshot
            sample.observedAt = now.addingTimeInterval(-age)
            sample.windows[0].usedPercent -= 44 * age / 3600
            sample.windows[1].usedPercent -= 24 * age / 3600
            return sample
        }
        store.failures["demo-go"] = .provider(.authentication)
        for mode in QuotaDisplay.allCases {
            store.editSettings { $0.quotaDisplay = mode }
            let view = TrayView(store: store, maximumHeight: 1000)
                .environment(\.colorScheme, .dark).background(Color(nsColor: .windowBackgroundColor))
            try renderView(view, size: NSHostingView(rootView: view).fittingSize, appearance: NSAppearance(named: .darkAqua)!,
                           to: directory.appendingPathComponent("quota-states-\(mode.rawValue)-\(Localization.language).png"))
        }
        // Alert states in the menu bar, in both appearances and both menu styles.
        for style in TrayStyle.allCases {
            store.editSettings { $0.trayStyle = style }
            store.editSettings { $0.selectedTrayAccount = style == .focused ? "demo-claude" : nil }
            store.editSettings { $0.selectedTrayWindow = style == .focused ? "seven_day" : nil }
            let meters = store.trayMeters
            let statuses = meters.map { meter in
                meter.window.flatMap { window in store.snapshots[meter.account.id].map { QuotaStatus.assess(window: window, snapshot: $0, history: store.history[meter.account.id] ?? [], now: now) } } ?? .unavailable
            }
            for dark in [false, true] {
                try writeMenuImage(MenuLimitImage.make(meters: meters, statuses: statuses, mode: .remaining, appearance: NSAppearance(named: dark ? .darkAqua : .aqua),
                                                       expiring: true, showsValue: style == .focused),
                                   to: directory.appendingPathComponent("menu-alert-\(style.rawValue)-\(dark ? "dark" : "light").png"))
            }
        }
        store.editSettings { $0 = MonitorSettings() }
        // Two profiles signed in to one login, then a profile with the wrong email.
        let sharedStore = AppStore(demo: true)
        var second = sharedStore.snapshots["demo-claude"]!
        second.configurationID = "demo-work"
        sharedStore.accounts = [AccountConfiguration(id: "demo-claude", provider: .claude),
                                AccountConfiguration(id: "demo-work", provider: .claude, label: "Claude Work", profileDirectory: "~/.claude_work")]
        sharedStore.snapshots["demo-work"] = second
        let shared = TrayView(store: sharedStore, maximumHeight: 1000).environment(\.colorScheme, .dark).background(Color(nsColor: .windowBackgroundColor))
        try renderView(shared, size: NSHostingView(rootView: shared).fittingSize, appearance: NSAppearance(named: .darkAqua)!,
                       to: directory.appendingPathComponent("shared-login-\(Localization.language).png"))
        sharedStore.accounts[1].loginEmail = "work@example.com"
        sharedStore.snapshots["demo-work"]?.loginKey = AccountIdentity.loginKey("me@example.com")
        sharedStore.accounts[0].loginEmail = "me@example.com"
        sharedStore.snapshots["demo-claude"]?.loginKey = AccountIdentity.loginKey("me@example.com")
        try renderView(shared, size: NSHostingView(rootView: shared).fittingSize, appearance: NSAppearance(named: .darkAqua)!,
                       to: directory.appendingPathComponent("wrong-login-\(Localization.language).png"))
        try renderView(AccountEditor(store: sharedStore, configuration: sharedStore.accounts[1]).background(Color(nsColor: .windowBackgroundColor)),
                       size: NSSize(width: 600, height: 780), appearance: NSAppearance(named: .darkAqua)!,
                       to: directory.appendingPathComponent("claude-editor-\(Localization.language).png"))
        let light = TrayView(store: store, maximumHeight: 1000).environment(\.colorScheme, .light).background(Color(nsColor: .windowBackgroundColor))
        NSApp.appearance = NSAppearance(named: .aqua)
        try renderView(light, size: NSHostingView(rootView: light).fittingSize, appearance: NSAppearance(named: .aqua)!,
                       to: directory.appendingPathComponent("quota-states-light-\(Localization.language).png"))
        store.accounts = []
        let empty = TrayView(store: store, maximumHeight: 1000).background(Color(nsColor: .windowBackgroundColor))
        try renderView(empty, size: NSHostingView(rootView: empty).fittingSize, appearance: NSAppearance(named: .aqua)!,
                       to: directory.appendingPathComponent("tray-empty-\(Localization.language).png"))
    }
    /// The demo's expiring (Codex) and tight (Claude) weeks in both display modes and appearances.
    private static func renderWeeklyReach(to directory: URL) throws {
        let store = AppStore(demo: true)
        store.accounts = store.accounts.filter { $0.provider != .opencodeGo }
        let now = store.now
        // Exhausted at the left edge, target left of pace, and target right of pace.
        let markerFixtures = [(100.0, 52.0 / 60, 17.0, 24.0 + 20.0 / 60), (40, 1, 80, 9), (0, 0.5, 83, 7.5)].map { short, shortHours, long, longHours in
            let snapshot = AccountSnapshot(configurationID: "marker", identity: "fixture", observedAt: now, source: "fixture", windows: [
                QuotaWindow(id: "short", title: tr("5 Stunden"), usedPercent: short, resetsAt: now.addingTimeInterval(shortHours * 3600), duration: 18000),
                QuotaWindow(id: "week", title: tr("Woche"), usedPercent: long, resetsAt: now.addingTimeInterval(longHours * 3600), duration: 604800)
            ])
            let history = [0.0, 100.0].map { used in
                var sample = snapshot
                sample.observedAt = now.addingTimeInterval((-10 + used / 100) * 3600)
                sample.windows[0].resetsAt = now.addingTimeInterval(-6 * 3600)
                sample.windows[0].usedPercent = used
                sample.windows[1].usedPercent = long - 10 + used / 10
                return sample
            }
            return (snapshot, WeeklyReach.assess(snapshot: snapshot, history: history, hours: .all, now: now).first!)
        }
        let reportedStore = AppStore(demo: true)
        let reportedAccount = AccountConfiguration(id: "demo-claude", provider: .claude, label: "Claude Team")
        var reported = markerFixtures[0].0
        reported.configurationID = reportedAccount.id
        reported.identity = reportedAccount.id
        reported.plan = "Team"
        reported.windows[0].id = "five_hour"
        reported.windows[1].id = "seven_day"
        reported.windows.append(QuotaWindow(id: "model.Fable", title: "Fable · \(tr("Woche"))", usedPercent: 0,
                                            resetsAt: reported.windows[1].resetsAt, duration: 604800))
        reportedStore.now = now
        reportedStore.accounts = [reportedAccount]
        reportedStore.snapshots = [reportedAccount.id: reported]
        reportedStore.history = [reportedAccount.id: DemoData.history(for: reported, now: now)]
        reportedStore.activity = nil
        reportedStore.editSettings { $0.quietEnabled = false }
        for mode in QuotaDisplay.allCases {
            store.editSettings { $0.quotaDisplay = mode }
            for dark in [false, true] {
                let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
                NSApp.appearance = appearance
                let view = TrayView(store: store, maximumHeight: 1000)
                    .environment(\.colorScheme, dark ? .dark : .light).background(Color(nsColor: .windowBackgroundColor))
                try renderView(view, size: NSHostingView(rootView: view).fittingSize, appearance: appearance,
                               to: directory.appendingPathComponent("weekly-reach-\(mode.rawValue)-\(dark ? "dark" : "light")-\(Localization.language).png"))
                let markers = VStack(alignment: .leading, spacing: 26) {
                    ForEach(markerFixtures.indices, id: \.self) { index in
                        let (snapshot, reach) = markerFixtures[index]
                        ForEach(snapshot.windows) { window in
                            QuotaBar(window: window, color: Palette.provider(.claude), now: now, reach: reach)
                        }
                    }
                }.padding(24).frame(width: 380)
                    .environment(\.quotaDisplay, mode).environment(\.colorScheme, dark ? .dark : .light)
                    .background(Color(nsColor: .windowBackgroundColor))
                try renderView(markers, size: NSHostingView(rootView: markers).fittingSize, appearance: appearance,
                               to: directory.appendingPathComponent("weekly-markers-\(mode.rawValue)-\(dark ? "dark" : "light")-\(Localization.language).png"))
                let reportedCard = AccountCard(store: reportedStore, account: reportedAccount, showResets: {}, manage: {})
                    .frame(width: 348).environment(\.quotaDisplay, mode).environment(\.colorScheme, dark ? .dark : .light)
                try renderView(reportedCard, size: NSHostingView(rootView: reportedCard).fittingSize, appearance: appearance,
                               to: directory.appendingPathComponent("weekly-reported-\(mode.rawValue)-\(dark ? "dark" : "light")-\(Localization.language).png"))
            }
        }
    }
    /// Workday target and free-day reserve in the shipping views, without changing any saved account.
    private static func renderWorkSchedule(to directory: URL) throws {
        let store = AppStore(demo: true), calendar = Calendar.current
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
        }
        var account = AccountConfiguration(id: "work-preview", provider: .claude, label: "Claude Team",
                                           workSchedule: WorkSchedule(isEnabled: true))
        let reset = calendar.date(from: DateComponents(year: 2026, month: 11, day: 4, hour: 13))!
        func snapshot(_ time: Date, short: Double, shortReset: Date?, used: Double, weeklyReset: Date? = nil) -> AccountSnapshot {
            AccountSnapshot(configurationID: account.id, identity: account.id, plan: "Team", observedAt: time, source: "fixture", windows: [
                QuotaWindow(id: "five_hour", title: tr("5 Stunden"), usedPercent: short, resetsAt: shortReset, duration: 18000),
                QuotaWindow(id: "seven_day", title: tr("Woche"), usedPercent: used, resetsAt: weeklyReset ?? reset, duration: 604800)
            ])
        }
        let training = [snapshot(date(27, 9), short: 0, shortReset: date(27, 14), used: 30, weeklyReset: date(28, 13)),
                        snapshot(date(27, 10), short: 100, shortReset: date(27, 14), used: 40, weeklyReset: date(28, 13))]
        store.accounts = [account]; store.activity = nil
        for (name, current, samples) in [
            ("workday", snapshot(date(29, 11), short: 80, shortReset: date(29, 13), used: 18),
             training + [snapshot(date(29, 7, 59), short: 0, shortReset: nil, used: 10)]),
            ("free", snapshot(date(28, 14), short: 0, shortReset: nil, used: 0), training),
            ("reserved", snapshot(date(28, 23), short: 0, shortReset: nil, used: 20), training),
            ("overspent", snapshot(date(30, 19, 55), short: 50, shortReset: date(30, 23, 9), used: 79), training)
        ] {
            store.now = current.observedAt; store.snapshots = [account.id: current]; store.history = [account.id: samples + [current]]
            for dark in [false, true] {
                let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
                NSApp.appearance = appearance
                for mode in QuotaDisplay.allCases {
                    store.editSettings { $0.quotaDisplay = mode }
                    let view = TrayView(store: store, maximumHeight: 1000).environment(\.colorScheme, dark ? .dark : .light)
                        .background(Color(nsColor: .windowBackgroundColor))
                    try renderView(view, size: NSHostingView(rootView: view).fittingSize, appearance: appearance,
                                   to: directory.appendingPathComponent("work-plan-\(name)-\(mode.rawValue)-\(dark ? "dark" : "light")-\(Localization.language).png"))
                }
            }
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        for enabled in [false, true] {
            account.workSchedule?.isEnabled = enabled
            try renderView(AccountEditor(store: store, configuration: account).background(Color(nsColor: .windowBackgroundColor)),
                           size: NSSize(width: 600, height: enabled ? 780 : 660), appearance: NSAppearance(named: .aqua)!,
                           to: directory.appendingPathComponent("work-plan-editor-\(enabled ? "on" : "off")-\(Localization.language).png"))
        }
    }

    /// The shipping views with fixture data, staged without unrelated desktop apps.
    private static func renderMenuPopover(store: AppStore, to url: URL) throws {
        let appearance = NSAppearance(named: .darkAqua)!
        NSApp.appearance = appearance
        let tray = TrayView(store: store, maximumHeight: 1000)
            .environment(\.colorScheme, .dark)
        let traySize = NSHostingView(rootView: tray).fittingSize
        try renderView(tray.background(Color(nsColor: .windowBackgroundColor)), size: traySize,
                       appearance: appearance,
                       to: url.deletingLastPathComponent().appendingPathComponent("tray-dark-\(Localization.language).png"))
        let view = VStack(alignment: .leading, spacing: 0) {
            HStack {
                TrayLabel(store: store)
                    .padding(.horizontal, 10).frame(height: 25)
                    .background(.white.opacity(0.10), in: Capsule())
                Spacer()
            }
            .padding(.horizontal, 24).frame(height: 34)
            .background(Color(red: 0.24, green: 0.28, blue: 0.33))
            tray
                .frame(width: traySize.width, height: traySize.height)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.16)))
                .shadow(color: .black.opacity(0.30), radius: 6, y: 3)
                .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 16)
        }
        .frame(width: traySize.width + 28)
        .background(Color(red: 0.10, green: 0.12, blue: 0.14))
        .environment(\.colorScheme, .dark)
        try renderView(view, size: NSSize(width: traySize.width + 28, height: traySize.height + 56),
                       appearance: appearance, to: url)
    }
    private static func renderUsageFreshness(store: AppStore, directory: URL) throws {
        let previous = store.activity
        defer { store.activity = previous }
        store.activity?.sources = [
            .init(id: "local", label: tr("Logs dieses Macs"), tools: [.claude], phase: .success, lastSuccess: store.now),
            .init(id: "local-unattributed|pi", label: tr("{0} · archivierte lokale Daten", ActivitySource.pi.name), tools: [.pi], phase: .unknown),
            .init(id: "ssh|build", label: "build", phase: .stale, lastSuccess: store.now.addingTimeInterval(-7200)),
            .init(id: "ssh|laptop", label: "laptop", phase: .checking, lastSuccess: store.now.addingTimeInterval(-86400))
        ]
        for (dark, width) in [(false, 1060.0), (true, 840.0)] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            NSApp.appearance = appearance
            let view = DashboardView(store: store, page: .usage).frame(width: width, height: 900)
                .environment(\.colorScheme, dark ? .dark : .light)
            try renderView(view, size: NSSize(width: width, height: 900), appearance: appearance,
                to: directory.appendingPathComponent("usage-freshness-\(Localization.language)-\(dark ? "dark-narrow" : "light").png"))
        }
    }
    private static func renderView<V: View>(_ view: V, size: NSSize, appearance: NSAppearance, to url: URL) throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = appearance
        let host = NSHostingView(rootView: view); host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw ProviderFailure.unavailable("Preview bitmap unavailable") }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw ProviderFailure.unavailable("Preview encoding failed") }
        try data.write(to: url); window.close()
    }
}

private struct TrayMinimumSize: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(ProposedViewSize(width: 380, height: 0))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
