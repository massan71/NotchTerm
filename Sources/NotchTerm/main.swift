import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var controller: NotchController!
    private var hotKey: HotKey?
    private var watcher: ConfigWatcher?
    private var statusItem: NSStatusItem!
    private var lastError: String?
    private var settings: SettingsWindowController?
    private let nowPlaying = NowPlayingMonitor()
    private var peek: PeekController!
    private var zone: NotchZoneController!
    private var activity: ActivityIndicatorController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let (config, error) = ConfigStore.load()
        lastError = error
        controller = NotchController(config: config, restoring: TabStore.load())
        controller.onOpenConfig = { [weak self] in self?.showSettings() }
        controller.onOpenAISettings = { [weak self] in self?.showSettings(tab: "ai") }
        setUpMedia(config)
        setUpZone(config)
        setUpActivity(config)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: "NotchTerm")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        registerHotKey()
        // Permette di aprire/chiudere da script (Raycast, Shortcuts, skhd…):
        // osascript -l JavaScript -e '$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately("net.sangalli.notchterm.toggle", $(), $(), true)'
        DistributedNotificationCenter.default().addObserver(forName: .init("net.sangalli.notchterm.toggle"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller.toggle() }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("net.sangalli.notchterm.newtab"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.newTab() }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("net.sangalli.notchterm.settings"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showSettings() }
        }
        #if DEBUG
        // Solo nelle build di debug: scrive testo nella scheda corrente (per i test automatici).
        DistributedNotificationCenter.default().addObserver(forName: .init("net.sangalli.notchterm.debug-type"), object: nil, queue: .main) { [weak self] n in
            let text = n.userInfo?["text"] as? String ?? ""
            MainActor.assumeIsolated { self?.controller.debugType(text) }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("net.sangalli.notchterm.debug-ai"), object: nil, queue: .main) { [weak self] n in
            let action = n.userInfo?["action"] as? String ?? ""
            let text = n.userInfo?["text"] as? String ?? ""
            MainActor.assumeIsolated { self?.controller.debugAI(action: action, text: text) }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("net.sangalli.notchterm.debug-snapshot"), object: nil, queue: .main) { [weak self] n in
            let path = n.userInfo?["path"] as? String ?? "/tmp/notchterm.png"
            MainActor.assumeIsolated {
                guard path.contains("-all") else { self?.controller.debugSnapshot(to: path); return }
                // Tutte le finestre visibili: avvisi e indicatore compresi.
                for w in NSApp.windows where w.isVisible {
                    guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: "\(path)-\(Int(w.frame.width))x\(Int(w.frame.height)).png"))
                }
            }
        }
        #endif
        // Il tema automatico segue l'aspetto di macOS (la notifica arriva un attimo prima del cambio).
        DistributedNotificationCenter.default().addObserver(forName: .init("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated { if self?.controller.config.autoTheme.enabled == true { self?.reloadConfig(silent: true) } }
            }
        }
        watcher = ConfigWatcher { [weak self] in self?.reloadConfig(silent: true) }
        if let error { showError(error) }
    }

    private func setUpMedia(_ config: Config) {
        peek = PeekController(config: config)
        nowPlaying.enabled = config.media.enabled
        let np = nowPlaying
        for target in [controller.mediaView.buttons] {
            target.onPlayPause = { np.playPause() }
            target.onNext = { np.next() }
            target.onPrevious = { np.previous() }
        }
        controller.mediaView.onActivate = { np.activatePlayer() }
        peek.onPlayPause = { np.playPause() }
        peek.onNext = { np.next() }
        peek.onPrevious = { np.previous() }
        peek.onActivate = { np.activatePlayer() }

        nowPlaying.onChange = { [weak self] trackChanged in
            guard let self else { return }
            let track = self.nowPlaying.track
            let art = self.nowPlaying.artwork
            self.controller.updateMedia(track: track, artwork: art)
            let media = self.controller.config.media
            if trackChanged, let track, track.isPlaying, media.enabled, media.peekOnTrackChange, !self.controller.isOpen {
                self.peek.show(track: track, artwork: art)
            } else {
                self.peek.refresh(track: track, artwork: art)
            }
        }
        controller.onCommandNotify = { [weak self] result, tab, show, ask in
            self?.peek.show(command: result, tab: tab, onClick: show, ask: ask)
        }
        controller.onAgentNotify = { [weak self] agent, tab, show in
            let waiting = agent.phase == .waiting
            let title = waiting ? "Claude aspetta te" : "Claude ha finito"
            let detail = agent.detail.isEmpty ? agent.title : agent.detail
            self?.peek.show(symbol: waiting ? "hand.raised.fill" : "sparkles",
                            color: waiting ? ActivityIndicatorController.amber : NSColor(srgbRed: 0.75, green: 0.6, blue: 1, alpha: 1),
                            title: title + (tab.map { "  ·  " + $0 } ?? ""), detail: detail,
                            duration: waiting ? 12 : 7, onClick: show)
        }
        controller.onWillOpen = { [weak self] in
            self?.peek.hide(immediately: true)
            self?.nowPlaying.refreshIfNeeded()
        }
        // Per provare l'avviso dalle impostazioni o da script.
        DistributedNotificationCenter.default().addObserver(forName: .init("net.sangalli.notchterm.peek"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPeekPreview() }
        }
    }

    private func setUpZone(_ config: Config) {
        zone = NotchZoneController(config: config)
        zone.view.onHover = { [weak self] in self?.controller.open() }
        zone.view.onClick = { [weak self] in
            guard let self, self.zone.clickToOpen else { return }
            self.controller.open()
        }
        zone.view.onDragEnter = { [weak self] in self?.controller.open() }
        // Il pannello copre il notch quando è aperto: la zona si sospende.
        let previousWillOpen = controller.onWillOpen
        controller.onWillOpen = { [weak self] in
            previousWillOpen?()
            self?.zone.setSuspended(true)
        }
        controller.onDidClose = { [weak self] in self?.zone.setSuspended(false) }
    }

    private func setUpActivity(_ config: Config) {
        activity = ActivityIndicatorController(config: config)
        activity.progressProvider = { [weak self] in self?.controller.activityProgress() }
        activity.onClick = { [weak self] in self?.controller.openRunningTab() }
        controller.onActivityChange = { [weak self] in self?.refreshActivity() }
        peek.onVisibilityChange = { [weak self] in self?.refreshActivity() }
        let previousWillOpen = controller.onWillOpen
        controller.onWillOpen = { [weak self] in
            previousWillOpen?()
            self?.refreshActivity(opening: true)
        }
        let previousDidClose = controller.onDidClose
        controller.onDidClose = { [weak self] in
            previousDidClose?()
            self?.refreshActivity()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activity.refreshLayout() }
        }
    }

    /// L'indicatore dei comandi lascia il posto al terminale aperto e agli altri avvisi.
    private func refreshActivity(opening: Bool = false) {
        activity.update(activity: controller.activity,
                        suppressed: opening || controller.isOpen || peek.isShowing)
        zone.raise()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.saveTabs()
    }

    func showPeekPreview() {
        let sample = NowPlayingTrack(source: .spotify, id: "preview", title: "Brano di esempio",
                                     artist: "NotchTerm", album: "", isPlaying: true)
        peek.show(track: nowPlaying.track ?? sample, artwork: nowPlaying.artwork)
    }

    private func registerHotKey() {
        hotKey = nil
        hotKey = HotKey(controller.config.hotkey) { [weak self] in self?.controller.toggle() }
        if hotKey == nil {
            showError("Scorciatoia non valida o già in uso: \"\(controller.config.hotkey)\"")
        }
    }

    private func reloadConfig(silent: Bool) {
        let (config, error) = ConfigStore.load()
        if let error {
            // Config rotto: si tiene quello vecchio e si avvisa.
            if error != lastError { showError(error) }
            lastError = error
            return
        }
        lastError = nil
        let hotkeyChanged = config.hotkey != controller.config.hotkey
        controller.update(config: config)
        peek.config = config
        zone.update(config: config)
        activity.config = config
        activity.refreshLayout()
        refreshActivity()
        nowPlaying.enabled = config.media.enabled
        settings?.model.externalUpdate(config)
        if hotkeyChanged { registerHotKey() }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "NotchTerm"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Apri configurazione")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { openConfig() }
    }

    // MARK: - Menu nella barra

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let cfg = controller.config

        let toggle = NSMenuItem(title: controller.isOpen ? "Nascondi terminale" : "Mostra terminale",
                                action: #selector(toggleTerminal), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        add(menu, "Nuova scheda", #selector(newTab), "")
        menu.addItem(BlockMenuItem(title: "Palette dei comandi…") { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self?.controller.openPalette() }
        })
        add(menu, cfg.detached ? "Riaggancia in alto" : "Stacca in una finestra macOS", #selector(toggleDetached), "")
        let hk = NSMenuItem(title: "Scorciatoia: \(HotKey.display(cfg.hotkey))", action: nil, keyEquivalent: "")
        hk.isEnabled = false
        menu.addItem(hk)
        menu.addItem(.separator())

        let themeItem = NSMenuItem(title: "Tema", action: nil, keyEquivalent: "")
        let themes = NSMenu()
        for name in Themes.names {
            let it = NSMenuItem(title: name, action: #selector(pickTheme(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = name
            it.state = Themes.activeName(cfg) == name ? .on : .off
            themes.addItem(it)
        }
        themeItem.submenu = themes
        menu.addItem(themeItem)

        let screenItem = NSMenuItem(title: "Schermo", action: nil, keyEquivalent: "")
        let screens = NSMenu()
        for (value, label) in NotchMetrics.screenChoices(current: cfg.screen) {
            let it = NSMenuItem(title: label, action: #selector(pickScreen(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = value
            it.state = cfg.screen == value ? .on : .off
            screens.addItem(it)
        }
        screenItem.submenu = screens
        menu.addItem(screenItem)

        let hosts = SSH.hosts()
        if !hosts.isEmpty {
            let sshItem = NSMenuItem(title: "Server SSH", action: nil, keyEquivalent: "")
            let list = NSMenu()
            for h in hosts.prefix(40) {
                let it = BlockMenuItem(title: h.detail.isEmpty ? h.alias : "\(h.alias)  (\(h.detail))") { [weak self] in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self?.controller.connect(h) }
                }
                it.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(paletteColors: [NSColor(hex: SSH.color(for: h.alias, custom: cfg.sshColors)) ?? .gray]))
                list.addItem(it)
            }
            sshItem.submenu = list
            menu.addItem(sshItem)
        }

        let tmuxSessions = controller.availableTmuxSessions()
        if !tmuxSessions.isEmpty {
            let tmuxItem = NSMenuItem(title: "Sessioni tmux", action: nil, keyEquivalent: "")
            let list = NSMenu()
            for s in tmuxSessions {
                let windows = s.windows == 1 ? "1 finestra" : "\(s.windows) finestre"
                list.addItem(BlockMenuItem(title: "\(s.target.session)  (\(windows)\(s.attached ? ", in uso" : ""))") { [weak self] in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        self?.controller.newTab(directory: nil, tmux: s.target)
                        self?.controller.open()
                    }
                })
            }
            tmuxItem.submenu = list
            menu.addItem(tmuxItem)
        }

        menu.addItem(.separator())
        add(menu, "Impostazioni…", #selector(openSettings), ",")
        add(menu, "Apri config.json", #selector(openConfigAction), "")
        add(menu, "Ricarica configurazione", #selector(reloadAction), "r")
        add(menu, "Riavvia shell della scheda", #selector(restartShell), "")

        menu.addItem(.separator())
        add(menu, "Esci da NotchTerm", #selector(quit), "q")
    }

    private func add(_ menu: NSMenu, _ title: String, _ sel: Selector, _ key: String) {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        it.target = self
        menu.addItem(it)
    }

    @objc private func toggleTerminal() {
        // Il menu si chiude prima: altrimenti il click verrebbe visto come "focus perso".
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.controller.toggle() }
    }

    @objc private func toggleDetached() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.controller.toggleDetached() }
    }

    @objc private func newTab() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            self.controller.newTab(directory: nil)
            self.controller.open()
        }
    }

    @objc private func pickScreen(_ sender: NSMenuItem) {
        ConfigStore.set("screen", sender.representedObject as! String)
        reloadConfig(silent: true)
    }

    @objc private func pickTheme(_ sender: NSMenuItem) {
        ConfigStore.selectTheme(sender.representedObject as! String)
        reloadConfig(silent: true)
    }

    @objc private func openSettings() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.showSettings() }
    }

    private func showSettings(tab: String? = nil) {
        if settings == nil {
            let model = SettingsModel(config: controller.config)
            model.onTryAnimation = { [weak self] in self?.controller.toggle() }
            model.onOpenConfigFile = { [weak self] in self?.openConfig() }
            model.onTryPeek = { [weak self] in self?.showPeekPreview() }
            settings = SettingsWindowController(model: model)
        }
        controller.close()
        settings?.show(tab: tab)
    }

    @objc private func openConfigAction() { openConfig() }

    private func openConfig() {
        ConfigStore.ensureFileExists()
        NSWorkspace.shared.open(ConfigStore.fileURL)
    }

    @objc private func reloadAction() { reloadConfig(silent: false) }
    @objc private func restartShell() { controller.restartShell() }

    @objc private func quit() { NSApp.terminate(nil) }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
