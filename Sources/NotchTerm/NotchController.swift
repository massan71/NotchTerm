import AppKit
import Carbon.HIToolbox
import SwiftTerm

/// Pannello senza bordi che può ricevere la tastiera senza attivare l'app
/// (come Spotlight): il focus dell'app sotto resta intatto.
final class NotchPanel: NSPanel {
    var keyHandler: ((NSEvent) -> Bool)?
    /// Clic da intercettare prima delle viste (⌥clic su un percorso).
    var mouseHandler: ((NSEvent) -> Bool)?
    /// false per i pannelli che mostrano solo informazioni (es. l'avviso musicale).
    var allowsKeyFocus = true

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }

    /// Le scorciatoie si intercettano qui, prima che arrivino al terminale:
    /// così funzionano anche le combinazioni con Control (es. ⌃Tab).
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keyHandler?(event) == true { return }
        if event.type == .leftMouseDown, mouseHandler?(event) == true { return }
        super.sendEvent(event)
    }
}

/// Vista che non intercetta i clic (per i livelli decorativi sopra al terminale).
final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Vista radice: materiale di sfondo + tinta + bordo luminoso, il tutto
/// ritagliato da una maschera a forma di notch.
final class NotchRootView: NSView {
    let maskLayer = CAShapeLayer()
    /// Tinta di colore sopra al materiale.
    let tintView = PassthroughView()
    /// Bordo: un gradiente (più luminoso in basso) visibile solo lungo il contorno.
    let borderView = PassthroughView()
    let borderShape = CAShapeLayer()
    private let borderGradient = CAGradientLayer()
    private var backdrop: NSView?
    private var currentMaterial = ""

    /// Clic non gestito da altre viste (sfondo dell'header): true se l'ha usato il controller.
    var onBackgroundMouseDown: ((NSEvent) -> Bool)?

    override func mouseDown(with event: NSEvent) {
        if onBackgroundMouseDown?(event) == true { return }
        super.mouseDown(with: event)
    }

    /// File rilasciati sul pannello: URL e punto (coordinate della vista).
    var onDropFiles: (([URL], NSPoint) -> Bool)? {
        didSet { onDropFiles == nil ? unregisterDraggedTypes() : registerForDraggedTypes([.fileURL]) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDropFiles == nil ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        return onDropFiles?(urls, convert(sender.draggingLocation, from: nil)) ?? false
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        maskLayer.fillColor = NSColor.black.cgColor
        layer?.mask = maskLayer

        tintView.wantsLayer = true
        tintView.autoresizingMask = [.width, .height]
        addSubview(tintView)

        borderView.wantsLayer = true
        borderView.autoresizingMask = [.width, .height]
        borderShape.fillColor = nil
        borderShape.strokeColor = NSColor.white.cgColor
        borderShape.lineWidth = 2   // metà cade fuori dalla maschera → bordo da 1 pt
        borderGradient.mask = borderShape
        borderView.layer?.addSublayer(borderGradient)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }

    /// Il bordo va sempre sopra a tutto: si richiama dopo aver aggiunto viste.
    func bringBorderToFront() {
        borderView.removeFromSuperview()
        addSubview(borderView)
    }

    func setSurface(material: String, tint: NSColor, border: CGFloat) {
        if material != currentMaterial {
            currentMaterial = material
            backdrop?.removeFromSuperview()
            backdrop = makeBackdrop(material)
            if let backdrop {
                backdrop.frame = bounds
                backdrop.autoresizingMask = [.width, .height]
                addSubview(backdrop, positioned: .below, relativeTo: tintView)
            }
        }
        if #available(macOS 26.0, *), let glass = backdrop as? NSGlassEffectView {
            // Con il vetro la tinta la applica il materiale stesso.
            glass.tintColor = tint
            tintView.layer?.backgroundColor = .clear
        } else {
            tintView.layer?.backgroundColor = tint.cgColor
        }
        borderGradient.colors = [NSColor.white.withAlphaComponent(border * 0.35).cgColor,
                                 NSColor.white.withAlphaComponent(border).cgColor]
        borderView.isHidden = border <= 0
    }

    private func makeBackdrop(_ material: String) -> NSView? {
        switch material {
        case "glass", "glass-clear":
            if #available(macOS 26.0, *) {
                let g = NSGlassEffectView()
                g.style = material == "glass-clear" ? .clear : .regular
                g.cornerRadius = 0   // la forma la dà la maschera del notch
                return g
            }
            fallthrough
        case "blur":
            let v = NSVisualEffectView()
            v.material = .hudWindow
            v.blendingMode = .behindWindow
            v.state = .active
            return v
        default:
            return nil
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tintView.frame = bounds
        borderView.frame = bounds
        backdrop?.frame = bounds
        maskLayer.frame = bounds
        borderGradient.frame = bounds   // gradiente dall'alto (y=1 in AppKit) al basso
        borderGradient.startPoint = CGPoint(x: 0.5, y: 1)
        borderGradient.endPoint = CGPoint(x: 0.5, y: 0)
        borderShape.frame = bounds
        CATransaction.commit()
    }
}

@MainActor
final class NotchController: NSObject {
    private(set) var config: Config
    /// Pannello agganciato in alto (dal notch o sotto la barra dei menu).
    private let notchPanel: NotchPanel
    /// Finestra macOS standard per la modalità staccata.
    private let terminalWindow = TerminalWindow()
    /// La finestra che ospita il terminale adesso.
    private var panel: NSWindow { config.detached ? terminalWindow : notchPanel }
    private var rootInWindow = false
    /// La finestra staccata ha già una posizione (salvata o iniziale).
    private var windowPlaced = false
    private let root: NotchRootView
    private let tabBar = TabBarView()
    private let newTabButton = NSButton()
    /// Pulsante dell'assistente nell'header, accanto al "+".
    private let aiButton = NSButton()
    /// Stacca il pannello (finestra libera) o lo riaggancia in alto.
    private let detachButton = NSButton()
    let mediaView = HeaderMediaView()
    private var mediaTrack: NowPlayingTrack?
    private var mediaArtwork: NSImage?

    private var sessions: [TerminalSession] = []
    private var selectedIndex = 0
    private var current: TerminalSession { sessions[selectedIndex] }

    private(set) var isOpen = false
    private var clickMonitor: Any?
    private var metrics = NotchMetrics(width: 190, height: 32, hasHardwareNotch: false)
    private var fontDelta: CGFloat = 0
    private var terminalFrame = NSRect(x: 0, y: 0, width: 500, height: 250)
    private var headerHeight: CGFloat = 32

    /// Parametri vitali in fondo al terminale (letti solo mentre il terminale è aperto).
    private let statusBar = StatusBarView(frame: .zero)
    private let systemStats = SystemStats()
    private var statsTimer: Timer?

    /// Blocchi dei comandi: barrette a sinistra, velo sul blocco scelto e selezione.
    private let gutter = BlockGutterView(frame: .zero)
    private let blockHighlight = BlockHighlightView(frame: .zero)
    private var selectedBlock: Int?
    private var blocksRefreshPending = false

    /// Selettore di file (⌘O).
    private let filePicker = FilePickerView(frame: .zero)
    /// Palette (⌘P).
    private let palette = PaletteView(frame: .zero)
    /// Anteprima dei file.
    private let preview = PreviewController()
    /// Striscia colorata sopra al terminale quando la scheda è su un server SSH.
    private let sshStrip = NSView(frame: .zero)
    private var agentWatcher: FolderWatcher?
    /// Claude Code aspetta l'utente o ha finito: stato, titolo della scheda, azione per mostrarla.
    var onAgentNotify: ((AgentState, String?, @escaping () -> Void) -> Void)?
    private static let statusBarHeight: CGFloat = 16

    /// Ridimensionamento a mano: bordo inferiore e angoli in basso.
    private let resizeHandles = [ResizeHandleView(edge: .bottom), ResizeHandleView(edge: .bottomLeft),
                                 ResizeHandleView(edge: .bottomRight)]
    /// Misura del corpo durante un trascinamento (prevale sul config finché non si salva).
    private var liveSize: CGSize?
    private var bodySize = CGSize(width: 600, height: 300)
    private var resizeStart = CGSize.zero

    var onOpenConfig: (() -> Void)?
    /// Chiamato appena prima di aprire il pannello.
    var onWillOpen: (() -> Void)?
    /// Chiamato quando il pannello si è chiuso del tutto.
    var onDidClose: (() -> Void)?
    /// Un comando lungo è terminato mentre il pannello era chiuso.
    /// Parametri: esito, titolo della scheda (se più di una), azione per mostrarla.
    /// L'ultimo parametro, se c'è, chiede all'AI di spiegare l'errore (etichetta, azione).
    var onCommandNotify: ((CommandResult, String?, @escaping () -> Void, (label: String, action: () -> Void)?) -> Void)?
    /// Un comando è partito o finito in una scheda (per l'indicatore nel notch).
    var onActivityChange: (() -> Void)?
    /// Durate passate, per la stima dell'avanzamento.
    private var durations = DurationHistory.load()
    /// Apre le impostazioni sulla sezione AI.
    var onOpenAISettings: (() -> Void)?
    private var pendingSave: DispatchWorkItem?

    /// Assistente AI, in una finestra a sé agganciata a destra del terminale.
    private let aiOverlay = AIOverlayView(frame: NSRect(x: 0, y: 0, width: 380, height: 400))
    private let aiWindow = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 400),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private var aiShown = false
    private static let aiWidth: CGFloat = 380
    private static let aiGap: CGFloat = 8
    private var aiTask: Task<Void, Never>?
    /// Cresce a ogni richiesta: gli aggiornamenti di richieste superate si scartano.
    private var aiRequestID = 0
    /// Chat con l'assistente: messaggi inviati al modello e come si mostrano.
    private var chatHistory: [AIMessage] = []
    private var chatTurns: [AIOverlayView.ChatTurn] = []

    var tabCount: Int { sessions.count }

    init(config: Config, restoring saved: SavedTabs? = nil) {
        self.config = config
        notchPanel = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        root = NotchRootView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        super.init()

        notchPanel.isOpaque = false
        notchPanel.backgroundColor = .clear
        notchPanel.hasShadow = false
        notchPanel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        notchPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        notchPanel.isMovable = false
        notchPanel.hidesOnDeactivate = false
        notchPanel.becomesKeyOnlyIfNeeded = false
        notchPanel.isReleasedWhenClosed = false
        notchPanel.animationBehavior = .none
        notchPanel.contentView = root
        notchPanel.keyHandler = { [weak self] in self?.handleKey($0) ?? false }

        terminalWindow.keyHandler = { [weak self] in self?.handleKey($0) ?? false }
        terminalWindow.onCloseRequest = { [weak self] in self?.close() }
        terminalWindow.onResize = { [weak self] in
            guard let self, self.config.detached else { return }
            self.layoutForCurrentScreen()
            self.setPath(self.expandedPath())
        }
        rootInWindow = false
        ensureHost()

        root.onDropFiles = { [weak self] urls, point in self?.dropFiles(urls, at: point) ?? false }
        tabBar.onSelect = { [weak self] in self?.selectTab($0) }
        tabBar.onClose = { [weak self] in self?.closeTab(at: $0) }
        root.addSubview(tabBar)

        newTabButton.isBordered = false
        newTabButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Nuova scheda")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        newTabButton.imagePosition = .imageOnly
        newTabButton.toolTip = "Nuova scheda (⌘T)"
        newTabButton.target = self
        newTabButton.action = #selector(newTabAction)
        root.addSubview(newTabButton)

        aiButton.isBordered = false
        aiButton.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Assistente AI")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        aiButton.imagePosition = .imageOnly
        aiButton.target = self
        aiButton.action = #selector(aiButtonAction)
        root.addSubview(aiButton)

        detachButton.isBordered = false
        detachButton.imagePosition = .imageOnly
        detachButton.target = self
        detachButton.action = #selector(detachAction)
        root.addSubview(detachButton)
        root.onBackgroundMouseDown = { [weak self] event in self?.headerMouseDown(event) ?? false }
        root.addSubview(mediaView)
        root.addSubview(statusBar)
        blockHighlight.wantsLayer = true
        blockHighlight.layer?.cornerRadius = 5
        gutter.onClick = { [weak self] id, event in self?.gutterClicked(id, event) }
        filePicker.isHidden = true
        filePicker.onClose = { [weak self] in self?.closeFilePicker() }
        filePicker.onPick = { [weak self] path in self?.insertPath(path) }
        setUpAIWindow()
        aiOverlay.onClose = { [weak self] in self?.closeAI() }
        aiOverlay.onResize = { [weak self] in self?.layoutAI() }
        aiOverlay.onInsert = { [weak self] cmd in self?.insertCommand(cmd) }
        aiOverlay.onSubmit = { [weak self] text in self?.runCommandRequest(text) }
        aiOverlay.onChatSubmit = { [weak self] text, attach in self?.sendChat(text, attachOutput: attach) }
        aiOverlay.onNewChat = { [weak self] in self?.newChat() }
        aiOverlay.onOpenSettings = { [weak self] in
            self?.closeAI()
            self?.close()
            self?.onOpenAISettings?()
        }
        for h in resizeHandles {
            h.onBegin = { [weak self] in self.map { $0.resizeStart = $0.bodySize } }
            h.onDrag = { [weak self] delta in self?.resizeLive(by: delta) }
            h.onEnd = { [weak self] in self?.saveSize() }
            h.onReset = { [weak self] in self?.resetSize() }
            root.addSubview(h)
        }
        sshStrip.wantsLayer = true
        sshStrip.isHidden = true
        for v in [blockHighlight, gutter, sshStrip, filePicker, palette] as [NSView] { root.addSubview(v) }
        filePicker.onPreview = { [weak self] path in self?.showPreview(URL(fileURLWithPath: path)) }
        palette.isHidden = true
        palette.onClose = { [weak self] in self?.closePalette() }
        palette.onSave = { [weak self] cmd in self?.saveSnippet(cmd) }
        palette.onDelete = { [weak self] cmd in self?.deleteSnippet(cmd) }
        preview.onClose = { [weak self] in self?.previewClosed() }
        NotificationCenter.default.addObserver(self, selector: #selector(panelResignedKey),
                                               name: NSWindow.didResignKeyNotification, object: preview.window)
        notchPanel.mouseHandler = { [weak self] in self?.optionClick($0) ?? false }
        terminalWindow.mouseHandler = { [weak self] in self?.optionClick($0) ?? false }

        NotificationCenter.default.addObserver(self, selector: #selector(panelResignedKey),
                                               name: NSWindow.didResignKeyNotification, object: notchPanel)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        applyAppearance()
        if let saved, config.restoreTabs {
            restoreTabs(saved)
            selectTab(saved.selected)
        } else {
            newTab(directory: nil)
        }
        watchAgents()
    }

    // MARK: - Config

    func update(config new: Config) {
        let old = config
        if old.detached != new.detached {
            // Cambiato dalle Impostazioni o nel file: si passa all'altra finestra.
            var c = new
            c.detached = old.detached
            config = c
            switchMode(to: new.detached, save: false)
        }
        config = new
        applyAppearance()
        layoutForCurrentScreen()
        if isOpen { setPath(expandedPath()) }
        if old.statusBar != new.statusBar, isOpen { startStats() }
        if old.shell != new.shell || old.shellArgs != new.shellArgs || old.env != new.env {
            restartShell()
        }
    }

    private var foreground: NSColor {
        NSColor(hex: Themes.resolve(config).foreground) ?? .white
    }

    private func applyAppearance() {
        let theme = Themes.resolve(config)
        let bg = NSColor(hex: theme.background) ?? .black
        let surface = Surface.resolve(config)
        root.setSurface(material: surface.material,
                        tint: bg.withAlphaComponent(CGFloat(surface.opacity)),
                        // La finestra macOS ha già il bordo di sistema.
                        border: config.detached ? 0 : CGFloat(surface.borderOpacity))
        newTabButton.contentTintColor = foreground.withAlphaComponent(0.6)
        aiButton.contentTintColor = NSColor(srgbRed: 0.75, green: 0.6, blue: 1, alpha: 0.95)
        detachButton.contentTintColor = foreground.withAlphaComponent(0.6)
        refreshDetachButton()
        aiButton.toolTip = "\(AIProvider.named(config.ai.provider).askLabel) (⌘J)"
        aiOverlay.applyTheme(foreground: foreground, background: bg)
        filePicker.applyTheme(foreground: foreground, background: bg)
        palette.applyTheme(foreground: foreground, background: bg)
        blockHighlight.layer?.backgroundColor = foreground.withAlphaComponent(0.07).cgColor
        scheduleBlocksRefresh()
        refreshMedia()
        tabBar.maxTabWidth = CGFloat(config.maxTabWidth)
        for s in sessions { style(s.view) }
        refreshTabBar()
    }

    private func style(_ terminal: LocalProcessTerminalView) {
        let theme = Themes.resolve(config)
        let bg = NSColor(hex: theme.background) ?? .black
        let fg = foreground
        terminal.installColors(theme.ansi.map { SwiftTerm.Color.hex($0) })
        terminal.nativeForegroundColor = fg
        // Lo sfondo lo disegna la vista radice: il terminale è trasparente
        // così header, bordo e testo hanno lo stesso colore senza giunture.
        terminal.nativeBackgroundColor = bg.withAlphaComponent(0)
        terminal.caretColor = NSColor(hex: theme.cursor) ?? fg
        terminal.selectedTextBackgroundColor = NSColor(hex: theme.selection) ?? .selectedTextBackgroundColor
        terminal.optionAsMetaKey = config.optionAsMeta
        // Solo se cambia: reimpostarlo fa ripartire il terminale, che dimentica i segni dei prompt.
        let font = resolvedFont()
        if terminal.font != font { terminal.font = font }
        terminal.setCursorStyle(cursorStyle())
    }

    private func resolvedFont() -> NSFont {
        let size = max(6, CGFloat(config.font.size) + fontDelta)
        if !config.font.name.isEmpty {
            if let f = NSFont(name: config.font.name, size: size) { return f }
            if let f = NSFontManager.shared.font(withFamily: config.font.name, traits: [], weight: 5, size: size) { return f }
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private func applyFontToAll() {
        let f = resolvedFont()
        for s in sessions { s.view.font = f }
        scheduleBlocksRefresh()
    }

    private func cursorStyle() -> CursorStyle {
        let s = config.cursorStyle.lowercased()
        let blink = s.contains("blink")
        if s.hasPrefix("bar") { return blink ? .blinkBar : .steadyBar }
        if s.hasPrefix("under") { return blink ? .blinkUnderline : .steadyUnderline }
        return blink ? .blinkBlock : .steadyBlock
    }

    // MARK: - Schede

    @objc private func newTabAction() { newTab(directory: inheritedDirectory()) }

    private func inheritedDirectory() -> String? {
        guard config.newTabInheritsDirectory, !sessions.isEmpty else { return nil }
        current.refreshDirectory()
        return current.cwd
    }

    /// Apre una scheda. Senza `tmux` decide la configurazione: shell normale o nuova sessione tmux.
    func newTab(directory: String?) { newTab(directory: directory, tmux: newTmuxTarget()) }

    func newTab(directory: String?, tmux target: TmuxTarget?) {
        let s = TerminalSession(frame: terminalFrame, scrollback: config.scrollback)
        s.tmux = target
        s.view.onContentChange = { [weak self, weak s] in
            if let self, let s, self.sessions.indices.contains(self.selectedIndex), s === self.current { self.scheduleBlocksRefresh() }
        }
        s.view.setProcessOutputHandler { [weak view = s.view] in
            DispatchQueue.main.async { view?.onContentChange?() }
        }
        s.onBlocksChange = { [weak self] _ in self?.scheduleBlocksRefresh() }
        style(s.view)
        s.view.isHidden = true
        s.onChange = { [weak self] _ in self?.refreshTabBar() }
        s.onExit = { [weak self] in self?.sessionExited($0) }
        s.onCommandFinished = { [weak self] in self?.commandFinished($0, $1) }
        s.onActivityChange = { [weak self] _ in
            self?.refreshTabBar()   // il colore del server segue il comando in corso
            self?.onActivityChange?()
        }
        // Il terminale va sotto al riquadro dell'assistente.
        root.addSubview(s.view, positioned: .below, relativeTo: resizeHandles[0])
        root.bringBorderToFront()
        let insertAt = sessions.isEmpty ? 0 : selectedIndex + 1
        sessions.insert(s, at: insertAt)
        s.start(config: config, directory: directory)
        selectTab(insertAt)
    }

    func selectTab(_ index: Int) {
        guard sessions.indices.contains(index) else { return }
        selectedIndex = index
        for (i, s) in sessions.enumerated() { s.view.isHidden = i != index }
        if isOpen { sessions[index].badge = nil }
        if isOpen { panel.makeFirstResponder(current.view) }
        current.refreshDirectory()
        refreshTabBar()
        selectedBlock = nil
        closeFilePicker(refocus: false)
        closePalette(refocus: false)
        scheduleBlocksRefresh()
    }

    /// `end`: chiude anche la sessione tmux (false se la shell è già finita o ci si è scollegati).
    func closeTab(at index: Int, end: Bool = true) {
        guard sessions.indices.contains(index) else { return }
        if sessions.count == 1 {
            // Ultima scheda: si nasconde il pannello e la shell riparte pulita.
            close()
            restartShell()
            return
        }
        let s = sessions.remove(at: index)
        s.onExit = nil
        s.onChange = nil
        s.onActivityChange = nil
        if end { s.endShell(tmuxPath: config.tmux.path) } else { s.terminate() }
        s.view.removeFromSuperview()
        if selectedIndex >= sessions.count || index < selectedIndex { selectedIndex = max(0, selectedIndex - 1) }
        selectTab(selectedIndex)
        if s.runningCommand != nil { onActivityChange?() }
    }

    private func cycleTab(_ delta: Int) {
        guard sessions.count > 1 else { return }
        selectTab((selectedIndex + delta + sessions.count) % sessions.count)
    }

    private func moveTab(_ delta: Int) {
        let to = selectedIndex + delta
        guard sessions.indices.contains(to) else { return }
        sessions.swapAt(selectedIndex, to)
        selectTab(to)
    }

    #if DEBUG
    func debugType(_ text: String) { current.view.send(txt: text) }

    /// Pilota l'assistente dai test: "ask" con un testo, "explain", "insert".
    func debugAI(action: String, text: String) {
        switch action {
        case "ask":
            askAI()
            aiOverlay.input.stringValue = text
            aiOverlay.input.sendAction(aiOverlay.input.action, to: aiOverlay.input.target)
        case "explain": explainAI()
        case "chat":
            chatAI()
            if !text.isEmpty {
                aiOverlay.input.stringValue = text
                aiOverlay.input.sendAction(aiOverlay.input.action, to: aiOverlay.input.target)
            }
        case "close": closeAI()
        case "block-prev": jumpBlock(previous: true)
        case "block-next": jumpBlock(previous: false)
        case "block-copy": copyBlockOutput()
        case "palette":
            openPalette()
            palette.input.stringValue = text
            palette.refresh()
        case "palette-run": palette.input.stringValue = text; palette.runSelected()
        case "preview": showPreview(URL(fileURLWithPath: text))
        case "picker":
            toggleFilePicker()
            filePicker.input.stringValue = text
            filePicker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        case "dump":
            // Stato leggibile dai test dal vivo.
            let s = current
            var lines = ["agente=\(String(describing: s.agent)) scheda=\(s.tabID) ssh=\(s.sshHost ?? "-") palette=\(palette.shown.prefix(6).map(\.title)) anteprima=\(preview.isShowing)",
                         "tmux=\(String(describing: s.tmux)) cwd=\(s.cwd) running=\(s.runningCommand ?? "-") selected=\(String(describing: selectedBlock)) rowH=\(s.view.caretFrame.height) caretY=\(s.view.caretFrame.minY) viewH=\(s.view.bounds.height) viewport=\(s.view.viewport) support=\(s.view.hasBlockSupport)"]
            for b in s.blocks() {
                let st = s.blockStatus[b.id].map { "\($0.exitCode) \($0.command)" } ?? "-"
                lines.append("\(b) status=\(st) out=\(s.view.output(of: b).prefix(80).debugDescription)")
            }
            lines += s.view.debugRows()
            lines.append("testo=" + s.recentOutput(lines: 30).debugDescription)
            lines.append("gutter=\(gutter.items.map { "\($0.rows)" }) picker=\(!filePicker.isHidden)")
            try? lines.joined(separator: "\n").write(toFile: text, atomically: true, encoding: .utf8)
        case "resize":
            // "dw,dh": simula un trascinamento dell'angolo e il rilascio.
            let parts = text.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2 else { return }
            resizeStart = bodySize
            resizeLive(by: CGSize(width: parts[0], height: parts[1]))
            saveSize()
        case "reset-size": resetSize()
        case "detach": toggleDetached()
        default: break
        }
    }

    /// Salva un'immagine del pannello (per controllare l'aspetto senza catturare lo schermo).
    func debugSnapshot(to path: String) {
        if path.contains("-ai") {
            guard let view = aiWindow.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            return
        }
        // Con la finestra macOS si fotografa anche la cornice (semafori compresi).
        guard let view = config.detached ? (panel.contentView?.superview ?? panel.contentView) : panel.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    #endif

    // MARK: - File trascinati

    /// Sull'header (schede): una nuova scheda per ogni cartella (o cartella del file).
    /// Sul terminale: incolla i percorsi, già pronti per la shell.
    private func dropFiles(_ urls: [URL], at point: NSPoint) -> Bool {
        guard config.notchZone.dropFiles else { return false }
        let headerBottom = root.bounds.height - headerHeight - 4
        if point.y >= headerBottom {
            for url in urls {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                newTab(directory: isDir.boolValue ? url.path : url.deletingLastPathComponent().path)
            }
        } else {
            current.view.send(txt: urls.map { Self.shellEscape($0.path) }.joined(separator: " ") + " ")
        }
        panel.makeKey()
        panel.makeFirstResponder(current.view)
        return true
    }

    /// Come Terminal.app: backslash davanti ai caratteri speciali.
    static func shellEscape(_ path: String) -> String {
        let special = Set(" \t\\'\"()[]{}&;|<>*?$`!#~=^,")
        return String(path.flatMap { special.contains($0) ? ["\\", $0] : [$0] })
    }

    // MARK: - Assistente AI

    private var aiSettings: AISettings {
        AISettings(config.ai, key: AIKeychain.key(for: AIProvider.named(config.ai.provider).id))
    }

    private var aiContext: AIPrompts.Context {
        current.refreshDirectory()
        let shell = config.shell.isEmpty ? (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") : config.shell
        return AIPrompts.Context(shell: (shell as NSString).lastPathComponent, directory: current.cwd)
    }

    /// true se l'assistente si può usare; altrimenti mostra il motivo nel riquadro.
    private func checkAI() -> Bool {
        if !config.ai.enabled {
            aiOverlay.setError("L'assistente AI è disattivato.", offerSettings: true)
            return false
        }
        if let problem = aiSettings.problem {
            aiOverlay.setError(problem, offerSettings: true)
            return false
        }
        return true
    }

    private func setUpAIWindow() {
        aiWindow.isOpaque = false
        aiWindow.backgroundColor = .clear
        aiWindow.hasShadow = true
        aiWindow.hidesOnDeactivate = false
        aiWindow.isReleasedWhenClosed = false
        aiWindow.animationBehavior = .none
        aiWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.aiWidth, height: 400))
        aiOverlay.frame = container.bounds
        aiOverlay.autoresizingMask = [.width, .height]
        aiOverlay.fillsHeight = true
        container.addSubview(aiOverlay)
        aiWindow.contentView = container
        aiWindow.keyHandler = { [weak self] in self?.handleAIKey($0) ?? false }
        NotificationCenter.default.addObserver(self, selector: #selector(panelResignedKey),
                                               name: NSWindow.didResignKeyNotification, object: aiWindow)
    }

    /// Mostra la finestra dell'assistente accanto al terminale.
    private func showAI() {
        let wasShown = aiShown
        aiShown = true
        aiWindow.level = panel.level
        layoutAI()
        if !wasShown {
            // Finestra "figlia": segue il terminale quando lo si sposta.
            panel.addChildWindow(aiWindow, ordered: .above)
            aiWindow.alphaValue = 0
            aiWindow.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = config.animation.style == "none" ? 0 : 0.18
                aiWindow.animator().alphaValue = 1
            }
        }
    }

    /// Posizione: subito a destra del terminale, stessa altezza. Se a destra non c'è
    /// spazio la finestra resta dentro lo schermo, sovrapposta al bordo del terminale.
    func layoutAI() {
        guard aiShown else { return }
        let host = panel.frame
        let inset = config.detached ? 0 : ear   // il pannello agganciato ha le "orecchie" ai lati
        let screen = panel.screen ?? targetScreen()
        let vf = screen.visibleFrame
        let top = min(host.maxY, vf.maxY)
        let bottom = max(host.minY, vf.minY)
        var x = host.maxX - inset + Self.aiGap
        x = min(x, screen.frame.maxX - Self.aiWidth - 4)
        aiWindow.setFrame(NSRect(x: x, y: bottom, width: Self.aiWidth, height: max(200, top - bottom)), display: true)
        aiOverlay.needsLayout = true
    }

    func closeAI(refocus: Bool = true) {
        aiTask?.cancel()
        aiTask = nil
        aiRequestID += 1
        guard aiShown else { return }
        aiShown = false
        panel.removeChildWindow(aiWindow)
        aiWindow.orderOut(nil)
        if refocus, isOpen {
            panel.makeKey()
            panel.makeFirstResponder(current.view)
        }
    }

    /// Porta la tastiera nel campo di testo dell'assistente.
    private func focusAIInput() {
        aiWindow.makeKey()
        aiWindow.makeFirstResponder(aiOverlay.input)
    }

    /// Tasti nella finestra dell'assistente: le sue scorciatoie e le modifiche del testo
    /// (l'app non ha un menu Modifica, quindi ⌘C/⌘V/… si inoltrano a mano al campo).
    private func handleAIKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(e.keyCode)
        if code == kVK_Escape, mods.isEmpty { closeAI(); return true }
        if code == kVK_ANSI_J, mods == [.command] {
            if aiOverlay.mode == .chat { closeAI() } else { chatAI() }
            return true
        }
        if code == kVK_ANSI_I, mods == [.command] { askAI(); return true }
        if code == kVK_ANSI_E, mods == [.command, .shift] { explainAI(); return true }
        if code == kVK_ANSI_W, mods == [.command] { closeAI(); return true }
        let edits: [Int: String] = [kVK_ANSI_C: "copy:", kVK_ANSI_V: "paste:", kVK_ANSI_X: "cut:",
                                    kVK_ANSI_A: "selectAll:", kVK_ANSI_Z: "undo:"]
        if mods == [.command], let sel = edits[code] {
            NSApp.sendAction(Selector(sel), to: nil, from: nil)
            return true
        }
        if code == kVK_ANSI_Z, mods == [.command, .shift] {
            NSApp.sendAction(Selector("redo:"), to: nil, from: nil)
            return true
        }
        return false
    }

    // MARK: Chat

    @objc private func aiButtonAction() {
        // Secondo clic: chiude la chat.
        if aiShown, aiOverlay.mode == .chat { closeAI(); return }
        chatAI()
    }

    /// ⌘J o il pulsante ✦: conversazione libera con l'assistente.
    func chatAI() {
        if !isOpen { open() }
        aiTask?.cancel()
        aiRequestID += 1
        aiOverlay.showChat(title: AIProvider.named(config.ai.provider).isClaude ? "Chat con Claude" : "Chat con l'AI",
                           turns: chatTurns)
        showAI()
        if checkAI() { focusAIInput() }
    }

    private func newChat() {
        aiTask?.cancel()
        aiRequestID += 1
        chatHistory = []
        chatTurns = []
        aiOverlay.setChat(turns: [], streaming: nil)
        focusAIInput()
    }

    private func sendChat(_ text: String, attachOutput: Bool) {
        guard checkAI() else { return }
        // Una domanda rimasta senza risposta (errore, chat chiusa a metà) si sostituisce con questa.
        if chatHistory.last?.role == "user" {
            chatHistory.removeLast()
            if chatTurns.last?.role == "user" { chatTurns.removeLast() }
        }
        var content = text
        if attachOutput {
            let output = current.recentOutput(lines: aiSettings.contextLines)
            content += "\n\nUltime righe del mio terminale:\n```\n\(output)\n```"
        }
        chatHistory.append(AIMessage(role: "user", content: content))
        chatTurns.append(.init(role: "user", text: text, attachedOutput: attachOutput))
        aiOverlay.setChat(turns: chatTurns, streaming: "")
        let request = AIPrompts.chat(chatHistory, aiContext)
        run(request) { [weak self] reply, finished in
            guard let self else { return }
            if finished {
                self.chatHistory.append(AIMessage(role: "assistant", content: reply))
                self.chatTurns.append(.init(role: "assistant", text: reply))
                self.aiOverlay.setChat(turns: self.chatTurns, streaming: nil)
            } else {
                self.aiOverlay.setChat(turns: self.chatTurns, streaming: reply)
            }
        }
    }

    /// ⌘I: descrivi cosa vuoi fare, ricevi il comando.
    func askAI() {
        if !isOpen { open() }
        aiTask?.cancel()
        aiOverlay.showAsk(title: "\(AIProvider.named(config.ai.provider).askLabel) un comando")
        showAI()
        if checkAI() { focusAIInput() }
    }

    private func runCommandRequest(_ text: String) {
        guard checkAI() else { return }
        let request = AIPrompts.command(text, aiContext)
        run(request) { [weak self] reply, finished in
            guard finished else { return }
            let (cmd, explanation) = AIPrompts.parseCommand(reply)
            self?.aiOverlay.setCommand(cmd, explanation: explanation, prompt: text)
        }
    }

    /// ⌘⇧E: spiega il testo selezionato o, senza selezione, l'ultimo comando fallito.
    func explainAI() {
        if let text = current.selectedText {
            startExplain(title: "Spiegazione della selezione", request: AIPrompts.explainText(String(text.prefix(12_000)), aiContext))
        } else if let b = selectedBlockValue() {
            explainBlock(b)
        } else if let r = current.lastResult, !r.succeeded {
            explainFailure(r, in: current)
        } else {
            if !isOpen { open() }
            aiOverlay.showExplain(title: "Spiega")
            showAI()
            aiOverlay.setError("Seleziona del testo da spiegare, oppure usa ⌘⇧E dopo un comando fallito.", offerSettings: false)
        }
    }

    /// Spiega l'ultimo comando fallito della scheda di `session` (anche dall'avviso nel notch).
    func explainFailure(_ result: CommandResult, in session: TerminalSession) {
        if let i = sessions.firstIndex(where: { $0 === session }) { selectTab(i) }
        // Con i blocchi si manda solo l'output di quel comando, non quello che c'era intorno.
        let output = session.output(of: result, lines: aiSettings.contextLines)
            ?? session.recentOutput(lines: aiSettings.contextLines)
        let cmd = result.command.isEmpty ? "(sconosciuto)" : result.command
        startExplain(title: "Perché «\(String(cmd.prefix(60)))» non ha funzionato",
                     request: AIPrompts.explainFailure(command: cmd, exitCode: result.exitCode, output: output, aiContext))
    }

    private func startExplain(title: String, request: AIRequest) {
        if !isOpen { open() }
        aiTask?.cancel()
        aiOverlay.showExplain(title: title)
        showAI()
        guard checkAI() else { return }
        run(request) { [weak self] reply, finished in
            self?.aiOverlay.setExplanation(reply, finished: finished)
        }
    }

    /// Esegue una richiesta in streaming; `update` riceve il testo accumulato.
    private func run(_ request: AIRequest, update: @escaping @MainActor (String, Bool) -> Void) {
        let client = AIClient(settings: aiSettings)
        aiTask?.cancel()
        aiRequestID += 1
        let id = aiRequestID
        aiTask = Task { [weak self] in
            var text = ""
            do {
                let full = try await client.stream(request) { chunk in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            text += chunk
                            if self?.aiRequestID == id { update(text, false) }
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                // Il testo finale si usa dopo gli ultimi aggiornamenti in coda.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { if self?.aiRequestID == id { update(full, true) } }
                }
            } catch is CancellationError {
            } catch let e as URLError where e.code == .cancelled {
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                let local = AIProvider.named(self?.config.ai.provider ?? "").needsKey == false
                let hint = local && (error as? URLError)?.code == .cannotConnectToHost
                    ? " Il server locale è avviato?" : ""
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self?.aiRequestID == id else { return }
                        self?.aiOverlay.setError(message + hint, offerSettings: error is AIError)
                    }
                }
            }
        }
    }

    /// Scrive il comando nel prompt senza eseguirlo e chiude l'assistente.
    private func insertCommand(_ cmd: String) {
        closeAI()
        current.view.send(txt: cmd)
    }

    // MARK: - Comandi in corso

    private func isIgnored(_ command: String) -> Bool {
        CommandResult.isIgnored(command, list: config.commandNotify.ignore)
    }

    /// Il comando in esecuzione da più tempo (esclusi i programmi interattivi).
    /// `tab` è il titolo della scheda se ce n'è più di una; `count` quanti comandi girano.
    var activity: Activity? {
        guard let s = activitySession else { return nil }
        let tab = sessions.count > 1 ? s.plainShortTitle : nil
        let count = sessions.filter { isBusy($0) }.count
        if let a = s.agent, a.phase != .done {
            let text = a.phase == .waiting ? a.detail : a.title
            return Activity(command: "Claude" + (text.isEmpty ? "" : ": " + text), since: a.since, tab: tab,
                            count: count, kind: a.phase == .waiting ? .agentWaiting : .agentWorking)
        }
        return Activity(command: s.runningCommand ?? "", since: s.runningSince ?? Date(), tab: tab, count: count)
    }

    private func isBusy(_ s: TerminalSession) -> Bool {
        if let a = s.agent { return a.phase != .done }
        guard let cmd = s.runningCommand else { return false }
        return !isIgnored(cmd)
    }

    /// La scheda da mostrare nell'indicatore: prima chi aspetta l'utente, poi chi lavora da più tempo.
    private var activitySession: TerminalSession? {
        sessions.filter { $0.agent?.phase == .waiting }.min { $0.agent!.since < $1.agent!.since }
            ?? sessions.filter { isBusy($0) }.min { started($0) < started($1) }
    }

    private func started(_ s: TerminalSession) -> Date { s.agent?.since ?? s.runningSince ?? .distantFuture }

    /// Avanzamento del comando mostrato nell'indicatore.
    func activityProgress() -> CommandProgress? {
        guard config.commandNotify.progressBar else { return nil }
        return activitySession?.progress(history: durations)
    }

    /// Apre il terminale sulla scheda del comando in corso da più tempo.
    func openRunningTab() {
        if let s = activitySession, let i = sessions.firstIndex(where: { $0 === s }) { selectTab(i) }
        open()
    }

    // MARK: - Schede salvate

    /// Stato attuale delle schede, con le cartelle lette dal kernel.
    func savedTabs() -> SavedTabs {
        for s in sessions { s.refreshDirectory() }
        let targets = sessions.map(\.tmux)
        return SavedTabs(directories: sessions.map(\.cwd), selected: selectedIndex,
                         tmux: targets.contains { $0 != nil } ? targets : nil)
    }

    /// Ricrea le schede salvate, ricollegando quelle che stavano in tmux.
    private func restoreTabs(_ saved: SavedTabs) {
        let bin = Tmux.binary(config.tmux.path)
        var alive: [TmuxTarget] = []
        if let bin, let targets = saved.tmux?.compactMap({ $0 }), !targets.isEmpty {
            for socket in Set(targets.map(\.socket)) { alive += Tmux.sessions(bin, socket: socket).map(\.target) }
        }
        for (i, dir) in saved.directories.enumerated() {
            if let t = saved.tmuxTarget(i), alive.contains(t) {
                newTab(directory: dir, tmux: t)
            } else {
                newTab(directory: dir)
            }
        }
    }

    // MARK: - tmux

    /// Sessione per una nuova scheda, o nil se le schede sono shell normali.
    private func newTmuxTarget() -> TmuxTarget? {
        guard config.tmux.enabled, let bin = Tmux.binary(config.tmux.path) else { return nil }
        let used = sessions.compactMap(\.tmux).filter { $0.socket == Tmux.socket }.map(\.session)
        let existing = Tmux.sessions(bin, socket: Tmux.socket).map(\.target.session)
        return TmuxTarget(socket: Tmux.socket, session: Tmux.freeName(used: Set(used + existing)))
    }

    /// Sessioni tmux a cui ci si può collegare: quelle dell'utente e le nostre senza scheda.
    func availableTmuxSessions() -> [Tmux.Session] {
        guard let bin = Tmux.binary(config.tmux.path) else { return [] }
        let open = sessions.compactMap(\.tmux)
        return (Tmux.sessions(bin, socket: Tmux.socket) + Tmux.sessions(bin, socket: nil))
            .filter { !open.contains($0.target) }
    }

    // MARK: - Blocchi dei comandi

    /// Ridisegna le barrette, al massimo dieci volte al secondo.
    private func scheduleBlocksRefresh() {
        guard isOpen, !blocksRefreshPending else { return }
        blocksRefreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.blocksRefreshPending = false
            self?.refreshBlocks()
        }
    }

    private func refreshBlocks() {
        guard !sessions.isEmpty else { return }
        let s = current
        let rowH = s.view.caretFrame.height
        guard isOpen, config.commandBlocks, rowH > 1 else {
            gutter.items = []
            blockHighlight.isHidden = true
            return
        }
        let blocks = s.blocks()
        let port = s.view.viewport
        let theme = Themes.resolve(config).ansi
        func ansi(_ i: Int) -> NSColor { theme.indices.contains(i) ? NSColor(hex: theme[i]) ?? foreground : foreground }
        gutter.rowHeight = rowH
        var highlight: Range<Int>?
        gutter.items = blocks.enumerated().compactMap { i, b in
            let status = s.blockStatus[b.id]
            // L'ultimo è il prompt in attesa, a meno che il comando stia girando.
            if i == blocks.count - 1, status == nil, s.runningCommand == nil { return nil }
            let from = max(b.promptRow, port.top) - port.top, to = min(b.endRow, port.top + port.rows) - port.top
            guard from < to else { return nil }
            let chosen = b.id == selectedBlock
            if chosen { highlight = from..<to }
            var tip = ""
            if let st = status {
                tip = "\(st.command)\n" + (st.exitCode == 0 ? "✓ " : "✗ codice \(st.exitCode), ") + CommandResult.format(st.duration)
            }
            let color = status.map { $0.exitCode == 0 ? ansi(2) : ansi(1) } ?? foreground.withAlphaComponent(0.5)
            return .init(id: b.id, rows: from..<to, color: color, selected: chosen, tip: tip)
        }
        blockHighlight.isHidden = highlight == nil
        if let r = highlight {
            let h = CGFloat(r.count) * rowH
            blockHighlight.frame = NSRect(x: terminalFrame.minX - 2, y: terminalFrame.maxY - CGFloat(r.lowerBound) * rowH - h,
                                          width: terminalFrame.width + 4, height: h)
        }
    }

    private func selectedBlockValue() -> CommandBlock? {
        guard let id = selectedBlock else { return nil }
        return current.blocks().first { $0.id == id }
    }

    /// ⌘↑ / ⌘↓: comando precedente o successivo. In tmux si usa la sua cronologia.
    private func jumpBlock(previous: Bool) {
        if let target = current.tmux {
            guard let bin = Tmux.binary(config.tmux.path) else { return }
            DispatchQueue.global(qos: .userInitiated).async { Tmux.jump(bin, target, previous: previous) }
            return
        }
        let done = Array(current.blocks().dropLast(current.runningCommand == nil ? 1 : 0))
        guard !done.isEmpty else { return }
        let now = done.firstIndex { $0.id == selectedBlock }
        if !previous, now == nil || now == done.count - 1 {
            selectedBlock = nil
            current.view.scroll(toPosition: 1)
        } else {
            let b = done[previous ? max(0, (now ?? done.count) - 1) : now! + 1]
            selectedBlock = b.id
            let port = current.view.viewport
            if b.promptRow < port.top || b.endRow > port.top + port.rows { current.view.scrollTo(row: b.promptRow) }
        }
        refreshBlocks()
    }

    /// ⌘⇧C: copia l'output del blocco scelto, o dell'ultimo comando che ne ha prodotto.
    private func copyBlockOutput() {
        guard let b = selectedBlockValue() ?? current.blocks().last(where: { $0.outputRow != nil }) else {
            NSSound.beep()
            return
        }
        copy(current.view.output(of: b))
        selectedBlock = b.id
        refreshBlocks()
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func explainBlock(_ b: CommandBlock) {
        let output = current.view.output(of: b).components(separatedBy: "\n")
            .suffix(aiSettings.contextLines).joined(separator: "\n")
        if let st = current.blockStatus[b.id], st.exitCode != 0 {
            explainFailure(CommandResult(command: st.command, exitCode: st.exitCode, duration: st.duration), in: current)
        } else {
            let text = [current.blockStatus[b.id].map { "$ " + $0.command }, output].compactMap { $0 }.joined(separator: "\n")
            startExplain(title: "Spiegazione del comando",
                         request: AIPrompts.explainText(String(text.suffix(12_000)), aiContext))
        }
    }

    private func gutterClicked(_ id: Int, _ event: NSEvent) {
        selectedBlock = id
        refreshBlocks()
        guard let b = selectedBlockValue() else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ enabled: Bool, _ action: @escaping () -> Void) {
            let item = BlockMenuItem(title: title, run: action)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        // Gli hook riportano al massimo 120 caratteri: un comando tagliato non si ripropone.
        let command = current.blockStatus[id]?.command ?? ""
        let whole = !command.isEmpty && command.count < 120
        add("Copia l'output", b.outputRow != nil) { [weak self] in
            if let self { self.copy(self.current.view.output(of: b)) }
        }
        add("Copia il comando", whole) { [weak self] in self?.copy(command) }
        add("Riscrivi il comando nel prompt", whole && current.runningCommand == nil) { [weak self] in
            self?.insertCommand(command)
        }
        if config.ai.enabled {
            menu.addItem(.separator())
            add("Spiega con l'AI", true) { [weak self] in self?.explainBlock(b) }
        }
        NSMenu.popUpContextMenu(menu, with: event, for: gutter)
    }

    // MARK: - Selettore di file

    private func toggleFilePicker() {
        guard filePicker.isHidden else { closeFilePicker(); return }
        current.refreshDirectory()
        filePicker.isHidden = false
        layoutFilePicker()
        filePicker.open(at: current.cwd.isEmpty ? NSHomeDirectory() : current.cwd)
        panel.makeFirstResponder(filePicker.input)
    }

    private func layoutFilePicker() {
        let w = min(terminalFrame.width, 620), h = min(terminalFrame.height, 340)
        filePicker.frame = NSRect(x: terminalFrame.midX - w / 2, y: terminalFrame.minY, width: w, height: h)
    }

    private func closeFilePicker(refocus: Bool = true) {
        guard !filePicker.isHidden else { return }
        filePicker.isHidden = true
        if refocus, isOpen { panel.makeFirstResponder(current.view) }
    }

    private func insertPath(_ path: String) {
        closeFilePicker()
        current.view.send(txt: Self.shellEscape(FileFinder.insertion(path: path, cwd: current.cwd)) + " ")
    }

    /// Tasti con il selettore aperto: le modifiche del testo vanno al suo campo.
    private func handlePickerKey(_ mods: NSEvent.ModifierFlags, _ code: Int) -> Bool {
        guard mods.contains(.command) else { return false }
        let edits: [Int: String] = [kVK_ANSI_C: "copy:", kVK_ANSI_V: "paste:", kVK_ANSI_X: "cut:",
                                    kVK_ANSI_A: "selectAll:", kVK_ANSI_Z: "undo:"]
        if let sel = edits[code] {
            NSApp.sendAction(Selector(sel), to: nil, from: nil)
        } else if code == kVK_ANSI_Y, !filePicker.isHidden {
            filePicker.previewSelected()
        } else if code == kVK_ANSI_O || code == kVK_ANSI_W {
            closeFilePicker()
            closePalette()
        }
        return true
    }

    // MARK: - Anteprima

    private func showPreview(_ url: URL) { preview.show(url, above: panel) }

    private func previewClosed() {
        guard isOpen else { return }
        panel.makeKey()
        panel.makeFirstResponder(filePicker.isHidden ? current.view : filePicker.input)
    }

    /// ⌥clic su un percorso esistente: anteprima. Altrove il clic resta quello di sempre.
    private func optionClick(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .control, .option, .shift]) == [.option], isOpen,
              filePicker.isHidden, palette.isHidden else { return false }
        let v = current.view
        let p = v.convert(e.locationInWindow, from: nil), cell = v.caretFrame.size
        guard v.bounds.contains(p), cell.width > 1, cell.height > 1 else { return false }
        let row = Int((v.bounds.height - p.y) / cell.height), col = Int(p.x / cell.width)
        current.refreshDirectory()
        guard let text = v.visibleRowsText(row..<(row + 1)).first,
              let token = PreviewController.token(in: text, column: col),
              let url = PreviewController.resolve(token, cwd: current.cwd) else { return false }
        showPreview(url)
        return true
    }

    // MARK: - Palette

    func openPalette() {
        if !isOpen { open() }
        closeFilePicker(refocus: false)
        palette.isHidden = false
        layoutPalette()
        palette.open(paletteItems())
        panel.makeFirstResponder(palette.input)
    }

    private func layoutPalette() {
        let w = min(terminalFrame.width, 680), h = min(terminalFrame.height, 380)
        palette.frame = NSRect(x: terminalFrame.midX - w / 2, y: terminalFrame.maxY - h, width: w, height: h)
    }

    private func closePalette(refocus: Bool = true) {
        guard !palette.isHidden else { return }
        palette.isHidden = true
        if refocus, isOpen { panel.makeFirstResponder(current.view) }
    }

    private func paletteItems() -> [PaletteItem] {
        func item(_ kind: PaletteItem.Kind, _ icon: String, _ title: String, _ detail: String = "", _ run: @escaping () -> Void) -> PaletteItem {
            PaletteItem(kind: kind, icon: icon, title: title, detail: detail) { [weak self] in
                self?.closePalette()
                run()
            }
        }
        var out = config.snippets.map { sn in
            PaletteItem(kind: .snippet, icon: "star", title: sn.command, detail: sn.name ?? "") { [weak self] in
                self?.fillSnippet(sn.command, CommandLibrary.fields(in: sn.command), [:])
            }
        }
        if sessions.count > 1 {
            out += sessions.enumerated().filter { $0.offset != selectedIndex }.map { i, s in
                item(.tab, "rectangle.on.rectangle", s.plainShortTitle, "scheda \(i + 1)" + (s.runningCommand.map { " · " + $0 } ?? "")) { [weak self, weak s] in
                    if let self, let i = self.sessions.firstIndex(where: { $0 === s }) { self.selectTab(i) }
                }
            }
        }
        out += SSH.hosts().map { h in
            item(.host, "network", h.alias, (["ssh", h.detail].filter { !$0.isEmpty }).joined(separator: " · ")) { [weak self] in self?.connect(h) }
        }
        out += availableTmuxSessions().map { t in
            item(.session, "square.stack.3d.up", t.target.session, "sessione tmux") { [weak self] in
                self?.newTab(directory: nil, tmux: t.target)
            }
        }
        out += [
            item(.action, "plus", "Nuova scheda", "⌘T") { [weak self] in self?.newTabAction() },
            item(.action, "folder", "Scegli un file", "⌘O") { [weak self] in self?.toggleFilePicker() },
            item(.action, "magnifyingglass", "Cerca nel terminale", "⌘F") { [weak self] in self?.findAction(.showFindPanel) },
            item(.action, "doc.on.doc", "Copia l'output dell'ultimo comando", "⌘⇧C") { [weak self] in self?.copyBlockOutput() },
            item(.action, config.detached ? "pin" : "macwindow", config.detached ? "Riaggancia in alto" : "Stacca in una finestra") { [weak self] in self?.toggleDetached() },
            item(.action, "arrow.clockwise", "Riavvia la shell della scheda") { [weak self] in self?.restartShell() },
            item(.action, "gearshape", "Impostazioni", "⌘,") { [weak self] in self?.close(); self?.onOpenConfig?() },
        ]
        if config.ai.enabled {
            out += [
                item(.action, "sparkles", "Chiedi un comando all'AI", "⌘I") { [weak self] in self?.askAI() },
                item(.action, "sparkles", "Chat con l'AI", "⌘J") { [weak self] in self?.chatAI() },
            ]
        }
        out += Themes.names.map { name in item(.action, "paintpalette", "Tema: \(name)") { ConfigStore.selectTheme(name) } }
        let shell = config.shell.isEmpty ? (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") : config.shell
        let saved = Set(config.snippets.map(\.command))
        out += CommandLibrary.history(shell: (shell as NSString).lastPathComponent).filter { !saved.contains($0) }.map { cmd in
            item(.history, "clock", cmd) { [weak self] in self?.type(cmd) }
        }
        return out
    }

    /// Scrive nel prompt senza eseguire (incollando, così gli a capo non partono da soli).
    private func type(_ command: String) {
        if command.contains("\n"), current.view.terminalStateSnapshot().bracketedPasteMode {
            current.view.send(txt: "\u{1B}[200~" + command + "\u{1B}[201~")
        } else {
            current.view.send(txt: command.replacingOccurrences(of: "\n", with: " "))
        }
    }

    /// Chiede un campo alla volta, poi scrive il comando.
    private func fillSnippet(_ command: String, _ fields: [String], _ values: [String: String]) {
        guard let next = fields.first else {
            closePalette()
            type(CommandLibrary.fill(command, values))
            return
        }
        palette.ask(next, for: CommandLibrary.fill(command, values)) { [weak self] v in
            self?.fillSnippet(command, Array(fields.dropFirst()), values.merging([next: v]) { _, new in new })
        }
    }

    private func saveSnippet(_ command: String) {
        guard !config.snippets.contains(where: { $0.command == command }) else { return }
        storeSnippets(config.snippets + [Config.Snippet(command: command)])
    }

    private func deleteSnippet(_ command: String) { storeSnippets(config.snippets.filter { $0.command != command }) }

    private func storeSnippets(_ list: [Config.Snippet]) {
        config.snippets = list
        ConfigStore.set("snippets", list.map { ["command": $0.command].merging($0.name.map { ["name": $0] } ?? [:]) { a, _ in a } })
        let query = palette.input.stringValue
        palette.open(paletteItems())
        palette.input.stringValue = query
        palette.refresh()
    }

    // MARK: - Server SSH

    /// Apre una scheda e si collega; uscendo dal server si torna alla shell locale.
    func connect(_ host: SSHHost) {
        newTab(directory: nil)
        if !isOpen { open() }
        let s = current
        // La shell deve essere pronta: il comando si scrive un attimo dopo.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { s.view.send(txt: "ssh \(Self.shellEscape(host.alias))\r") }
    }

    // MARK: - Claude Code

    private func watchAgents() {
        guard config.claudeInNotch, agentWatcher == nil else { return }
        let dir = AgentLink.events(in: AgentLink.directory)
        // Quello che è successo ad app chiusa aggiorna lo stato, senza avvisi.
        for (tab, e) in AgentLink.drain(dir) { apply(e, tab: tab, notify: false) }
        agentWatcher = FolderWatcher(dir) { [weak self] in
            MainActor.assumeIsolated { for (tab, e) in AgentLink.drain(dir) { self?.apply(e, tab: tab, notify: true) } }
        }
        onActivityChange?()
    }

    private func apply(_ e: AgentEvent, tab: String, notify: Bool) {
        guard let i = sessions.firstIndex(where: { $0.tabID == tab }) else { return }
        let s = sessions[i], old = s.agent
        s.agent = e.applied(to: old)
        guard s.agent != old else { return }
        if notify, let a = s.agent, a.phase != .working, a.phase != old?.phase || a.detail != old?.detail {
            let waiting = a.phase == .waiting
            push(title: waiting ? "Claude aspetta te" : "Claude ha finito",
                 message: tabTitle(s).map { "Scheda \($0)." } ?? "Apri NotchTerm per rispondere.", details: a.detail, failed: false)
            if !(isOpen && i == selectedIndex) {
                s.badge = waiting ? "✋" : "✓"
                if !isOpen {
                    onAgentNotify?(a, tabTitle(s)) { [weak self, weak s] in
                        guard let self, let s, let i = self.sessions.firstIndex(where: { $0 === s }) else { return }
                        self.selectTab(i)
                        self.open()
                    }
                }
            }
        }
        refreshTabBar()
        onActivityChange?()
    }

    private func tabTitle(_ s: TerminalSession) -> String? { sessions.count > 1 ? s.plainShortTitle : nil }

    // MARK: - Avvisi sul telefono

    private func push(title: String, message: String, details: String, failed: Bool) {
        let p = config.push
        guard p.enabled, Push.isAway(minutes: p.awayMinutes) else { return }
        Push.send(p, title: title, message: p.details && !details.isEmpty ? details + "\n" + message : message, failed: failed)
    }

    func saveTabs() {
        pendingSave?.cancel()
        pendingSave = nil
        guard config.restoreTabs else { return }
        TabStore.save(savedTabs())
    }

    private func scheduleSave() {
        guard config.restoreTabs else { return }
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveTabs() } }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    // MARK: - Fine comando

    private func commandFinished(_ s: TerminalSession, _ result: CommandResult) {
        if result.succeeded, !result.directory.isEmpty, !isIgnored(result.command) {
            let before = durations
            durations.record(result.command, directory: result.directory, seconds: result.duration)
            if durations != before { durations.save() }
        }
        let cfg = config.commandNotify
        if cfg.enabled, result.duration >= max(cfg.minDuration, 30), cfg.notifyOnSuccess || !result.succeeded, !isIgnored(result.command) {
            let time = CommandResult.format(result.duration)
            push(title: result.succeeded ? "Comando completato" : "Comando fallito",
                 message: result.succeeded ? "Ha impiegato \(time)." : "Errore \(result.exitCode) dopo \(time).",
                 details: result.command, failed: !result.succeeded)
        }
        guard cfg.enabled, result.duration >= cfg.minDuration,
              cfg.notifyOnSuccess || !result.succeeded, !isIgnored(result.command),
              let index = sessions.firstIndex(where: { $0 === s }) else { return }
        // Già sotto gli occhi dell'utente: niente avviso.
        if isOpen && index == selectedIndex { return }
        s.badge = result.succeeded ? "✓" : "✗"
        refreshTabBar()
        if !isOpen {
            let tab = sessions.count > 1 ? s.plainShortTitle : nil
            let show = { [weak self, weak s] in
                guard let self, let s, let i = self.sessions.firstIndex(where: { $0 === s }) else { return }
                self.selectTab(i)
                self.open()
            }
            var ask: (label: String, action: () -> Void)?
            if !result.succeeded, config.ai.enabled {
                ask = (AIProvider.named(config.ai.provider).askLabel, { [weak self, weak s] in
                    guard let self, let s else { return }
                    if !self.isOpen { self.open() }
                    self.explainFailure(result, in: s)
                })
            }
            onCommandNotify?(result, tab, show, ask)
        }
    }

    private func sessionExited(_ s: TerminalSession) {
        guard let index = sessions.firstIndex(where: { $0 === s }) else { return }
        if s.tmuxFailed {
            // tmux non parte: niente tentativi a ripetizione, si apre una shell normale.
            s.tmux = nil
            s.view.resetToInitialState()
            s.start(config: config, directory: s.cwd)
            return
        }
        if sessions.count > 1 {
            closeTab(at: index, end: false)
            return
        }
        // Ultima scheda: la shell riparte sempre, così il pannello non resta "morto".
        if s.tmux != nil { s.tmux = newTmuxTarget() }
        s.view.resetToInitialState()
        s.start(config: config, directory: nil)
        if !config.restartShellOnExit { close() }
    }

    /// Riavvia la shell della scheda corrente.
    func restartShell() {
        let s = current
        if s.isRunning {
            // Si sostituisce temporaneamente onExit per ripartire senza chiudere la scheda.
            s.onExit = { [weak self] session in
                guard let self else { return }
                session.onExit = { [weak self] in self?.sessionExited($0) }
                session.view.resetToInitialState()
                session.tmux = self.newTmuxTarget()
                session.start(config: self.config, directory: nil)
            }
            s.endShell(tmuxPath: config.tmux.path)
        } else {
            s.view.resetToInitialState()
            s.start(config: config, directory: nil)
        }
    }

    private func refreshTabBar() {
        guard !sessions.isEmpty else { return }
        let titles = sessions.count == 1 ? [current.displayTitle] : sessions.map(\.shortTitle)
        let accents = sessions.map { s in config.sshTint ? s.sshHost.flatMap { NSColor(hex: SSH.color(for: $0, custom: config.sshColors)) } : nil }
        tabBar.update(titles: titles, selected: selectedIndex, tint: foreground, accents: accents)
        sshStrip.layer?.backgroundColor = accents[selectedIndex]?.cgColor
        sshStrip.isHidden = accents[selectedIndex] == nil
        terminalWindow.title = current.displayTitle   // Mission Control, menu Finestra
        tabBar.isHidden = !config.showHeader
        newTabButton.isHidden = !config.showHeader
        aiButton.isHidden = !config.showHeader || !config.ai.enabled
        detachButton.isHidden = !config.showHeader
        scheduleSave()
    }

    // MARK: - Geometria

    private func targetScreen() -> NSScreen { NotchMetrics.targetScreen(config) }

    /// Raccordi in alto: solo quando il pannello è agganciato al bordo dello schermo.
    private var ear: CGFloat { config.detached ? 0 : CGFloat(max(0, config.earRadius)) }

    private func layoutForCurrentScreen() {
        let screen = targetScreen()
        metrics = NotchMetrics.of(screen, fallbackWidth: CGFloat(config.fallbackNotchWidth))
        let sf = screen.frame

        func resolve(_ v: Double, _ total: CGFloat) -> CGFloat { v <= 1 ? CGFloat(v) * total : CGFloat(v) }
        ensureHost()
        let detached = config.detached
        let below = config.belowMenuBar && !detached
        // Header senza notch da evitare: sotto la barra dei menu o nella finestra staccata.
        let flat = below || detached
        let bodyW: CGFloat, bodyH: CGFloat, w: CGFloat
        if detached {
            // Finestra macOS: misura e posizione le decide l'utente (e le ricorda il sistema).
            if !windowPlaced {
                windowPlaced = true
                let def = NSSize(width: max(480, resolve(config.width, sf.width)),
                                 height: max(240, resolve(config.height, sf.height)) + 28)
                terminalWindow.placeIfNeeded(defaultSize: def, on: screen)
            }
            let size = root.bounds.size
            bodyW = size.width; bodyH = size.height; w = size.width
        } else {
            // Sotto la barra dei menu il pannello parte dal suo bordo inferiore.
            let topInset = below ? NotchMetrics.menuBarHeight(screen) : 0
            let wantedW = liveSize?.width ?? resolve(config.width, sf.width)
            let wantedH = liveSize?.height ?? resolve(config.height, sf.height)
            bodyW = min(sf.width - 2 * ear, max(metrics.width + 120, wantedW))
            bodyH = min(sf.height - topInset, max(metrics.height + 80, wantedH))
            w = bodyW + 2 * ear
            notchPanel.setFrame(NSRect(x: sf.midX - w / 2, y: sf.maxY - topInset - bodyH, width: w, height: bodyH),
                                display: false)
            root.frame = NSRect(x: 0, y: 0, width: w, height: bodyH)
        }
        bodySize = CGSize(width: bodyW, height: bodyH)
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()

        let pad = CGFloat(max(0, config.padding))
        // Dal notch l'header è alto quanto il notch; sotto la barra dei menu basta una riga.
        let headerH = detached ? terminalWindow.titlebarHeight : flat ? 30 : metrics.height
        headerHeight = headerH
        // Con la barra dei parametri vitali il terminale parte un po' più in alto.
        let showStatus = config.statusBar.enabled && !config.statusBar.items.isEmpty
        let statusY = max(5, pad * 0.4)
        let bottom = showStatus ? statusY + Self.statusBarHeight + 3 : pad * 0.75
        terminalFrame = NSRect(x: ear + pad, y: bottom,
                               width: bodyW - 2 * pad,
                               height: bodyH - headerH - bottom - 6)
        statusBar.isHidden = !showStatus
        gutter.frame = NSRect(x: terminalFrame.minX - 11, y: terminalFrame.minY, width: 10, height: terminalFrame.height)
        sshStrip.frame = NSRect(x: terminalFrame.minX, y: terminalFrame.maxY + 2, width: terminalFrame.width, height: 2)
        layoutFilePicker()
        layoutPalette()
        scheduleBlocksRefresh()
        statusBar.frame = NSRect(x: ear + pad, y: statusY, width: bodyW - 2 * pad, height: Self.statusBarHeight)
        for s in sessions { s.view.frame = terminalFrame }

        // Header: schede a sinistra del notch; a destra il mini-player e, in fondo, il "+".
        // Nella finestra staccata le schede partono dopo i semafori.
        let fullScreen = terminalWindow.styleMask.contains(.fullScreen)
        let leftEdge = detached && !fullScreen ? terminalWindow.trafficLightsMaxX + 14 : ear + pad
        let notchLeft = w / 2 - metrics.width / 2 - 10
        let notchRight = w / 2 + metrics.width / 2 + 12
        let rightEdge = w - ear - pad
        tabBar.frame = NSRect(x: leftEdge, y: bodyH - headerH, width: max(0, notchLeft - leftEdge), height: headerH)
        layoutAI()
        newTabButton.frame = NSRect(x: rightEdge - 20, y: bodyH - headerH + (headerH - 20) / 2, width: 20, height: 20)
        aiButton.frame = NSRect(x: newTabButton.frame.minX - 26, y: newTabButton.frame.minY, width: 20, height: 20)
        let afterAI = aiButton.isHidden ? newTabButton.frame.minX : aiButton.frame.minX
        detachButton.frame = NSRect(x: afterAI - 26, y: newTabButton.frame.minY, width: 20, height: 20)
        let mediaRight = (detachButton.isHidden ? afterAI : detachButton.frame.minX) - 10
        if flat {
            // Niente notch da evitare: schede a sinistra, mini-player a destra.
            let showsMedia = mediaTrack != nil && config.media.enabled && config.media.showInHeader
            let mediaW: CGFloat = showsMedia ? min(280, (mediaRight - leftEdge) * 0.4) : 0
            mediaView.frame = NSRect(x: mediaRight - mediaW, y: bodyH - headerH, width: mediaW, height: headerH)
            let tabsRight = (showsMedia ? mediaView.frame.minX : mediaRight) - 10
            tabBar.frame = NSRect(x: leftEdge, y: bodyH - headerH, width: max(0, tabsRight - leftEdge), height: headerH)
        } else {
            mediaView.frame = NSRect(x: notchRight, y: bodyH - headerH,
                                     width: max(0, mediaRight - notchRight), height: headerH)
        }
        // Maniglie: una striscia lungo il bordo inferiore e un quadrato per angolo.
        let corner: CGFloat = 18
        let cr = max(corner, min(CGFloat(config.cornerRadius), 40))
        resizeHandles[0].frame = NSRect(x: ear + cr, y: 0, width: max(0, bodyW - 2 * cr), height: 6)
        resizeHandles[1].frame = NSRect(x: ear, y: 0, width: corner, height: corner)
        resizeHandles[2].frame = NSRect(x: w - ear - corner, y: 0, width: corner, height: corner)
        for h in resizeHandles {
            h.isHidden = detached   // la finestra si ridimensiona dai suoi bordi
            panel.invalidateCursorRects(for: h)
        }
        refreshTabBar()
        refreshMedia()
    }

    // MARK: - Finestra staccata

    /// Sposta la vista del terminale nella finestra giusta per la modalità attuale.
    private func ensureHost() {
        let want = config.detached
        guard want != rootInWindow || (want ? terminalWindow.contentView !== root : notchPanel.contentView !== root) else { return }
        rootInWindow = want
        if want {
            notchPanel.orderOut(nil)
            notchPanel.contentView = NSView()
            terminalWindow.contentView = root
            root.autoresizingMask = [.width, .height]
        } else {
            terminalWindow.orderOut(nil)
            terminalWindow.contentView = NSView()
            root.autoresizingMask = []
            notchPanel.contentView = root
        }
    }

    @objc private func detachAction() { toggleDetached() }

    /// Stacca il terminale in una finestra macOS, o lo riaggancia in alto.
    func toggleDetached() {
        switchMode(to: !config.detached, save: true)
    }

    private func switchMode(to detached: Bool, save: Bool) {
        let wasOpen = isOpen
        closeAI(refocus: false)   // è figlia della finestra che sta per sparire
        if wasOpen {
            // Si nasconde subito la finestra attuale; si riapre nell'altra.
            panel.orderOut(nil)
            isOpen = false
            if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        }
        config.detached = detached
        if save { ConfigStore.update(set: ["detached": detached], remove: ["detachedPosition"]) }
        ensureHost()
        applyAppearance()
        refreshDetachButton()
        if wasOpen || save { open() } else { onDidClose?() }
    }

    private func refreshDetachButton() {
        let detached = config.detached
        detachButton.image = NSImage(systemSymbolName: detached ? "pin" : "macwindow.badge.plus",
                                     accessibilityDescription: detached ? "Riaggancia" : "Stacca")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        detachButton.toolTip = detached ? "Riaggancia in alto" : "Stacca in una finestra macOS"
    }

    /// Clic sullo sfondo dell'header: con la finestra staccata la si trascina.
    private func headerMouseDown(_ event: NSEvent) -> Bool {
        let p = root.convert(event.locationInWindow, from: nil)
        guard config.detached, p.y >= root.bounds.height - headerHeight else { return false }
        // Come la barra del titolo di una finestra: si trascina, doppio clic ingrandisce.
        if event.clickCount == 2 {
            terminalWindow.performZoom(nil)
        } else {
            terminalWindow.performDrag(with: event)
        }
        return true
    }

    // MARK: - Parametri vitali

    private func startStats() {
        statsTimer?.invalidate()
        statsTimer = nil
        guard config.statusBar.enabled, !config.statusBar.items.isEmpty else { return }
        refreshStats()
        // CPU e rete servono due letture: la seconda arriva poco dopo, non al primo intervallo.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.isOpen else { return }
            self.refreshStats()
        }
        let t = Timer(timeInterval: max(1, config.statusBar.interval), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshStats() }
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        statsTimer = t
    }

    private func stopStats() {
        statsTimer?.invalidate()
        statsTimer = nil
    }

    private func refreshStats() {
        let items = config.statusBar.items
        statusBar.update(systemStats.sample(Set(items)), items: items, tint: foreground)
    }

    // MARK: - Ridimensionamento

    private func resizeLive(by delta: CGSize) {
        liveSize = CGSize(width: resizeStart.width + delta.width, height: resizeStart.height + delta.height)
        layoutForCurrentScreen()
        setPath(expandedPath())
    }

    /// Salva la nuova misura in config.json, come frazione dello schermo.
    private func saveSize() {
        guard liveSize != nil else { return }
        let sf = targetScreen().frame
        let wf = (Double(bodySize.width / sf.width) * 1000).rounded() / 1000
        let hf = (Double(bodySize.height / sf.height) * 1000).rounded() / 1000
        config.width = wf
        config.height = hf
        liveSize = nil
        layoutForCurrentScreen()
        setPath(expandedPath())
        ConfigStore.update(set: ["width": wf, "height": hf], remove: [])
    }

    /// Doppio clic su una maniglia: misura predefinita.
    private func resetSize() {
        liveSize = nil
        config.width = Config().width
        config.height = Config().height
        layoutForCurrentScreen()
        setPath(expandedPath())
        ConfigStore.update(set: [:], remove: ["width", "height"])
    }

    private func expandedPath() -> CGPath {
        let b = root.bounds
        // Finestra macOS: forma, angoli e bordo li dà il sistema.
        if config.detached { return CGPath(rect: b, transform: nil) }
        return NotchShape.path(body: CGRect(x: ear, y: 0, width: b.width - 2 * ear, height: b.height),
                               ear: ear, radius: CGFloat(config.cornerRadius))
    }

    private func collapsedPath() -> CGPath {
        let b = root.bounds
        if config.detached { return CGPath(rect: b, transform: nil) }
        if config.belowMenuBar {
            // Il pannello si srotola dalla barra dei menu: si parte da una striscia sottile.
            let strip = CGRect(x: ear, y: b.height - 2, width: b.width - 2 * ear, height: 2)
            return NotchShape.path(body: strip, ear: ear, radius: CGFloat(config.cornerRadius))
        }
        let body = CGRect(x: b.midX - metrics.width / 2, y: b.height - metrics.height,
                          width: metrics.width, height: metrics.height)
        return NotchShape.path(body: body, ear: min(ear, 6), radius: min(metrics.height * 0.35, 12))
    }

    // MARK: - Apri / chiudi

    func toggle() {
        // Finestra staccata aperta ma coperta da altre: la scorciatoia la porta davanti.
        if config.detached, isOpen, !terminalWindow.isKeyWindow || terminalWindow.isMiniaturized {
            isOpen = false
            open()
            return
        }
        isOpen ? close() : open()
    }

    private var fadingViews: [NSView] { [current.view, tabBar, newTabButton, aiButton, detachButton, mediaView, statusBar, gutter, sshStrip] }

    // MARK: - Musica

    func updateMedia(track: NowPlayingTrack?, artwork: NSImage?) {
        let appeared = (mediaTrack == nil) != (track == nil)
        mediaTrack = track
        // Sotto la barra dei menu lo spazio del mini-player si ricava dalle schede: va ridisposto.
        if appeared, config.belowMenuBar, isOpen {
            layoutForCurrentScreen()
            setPath(expandedPath())
        }
        mediaArtwork = artwork
        refreshMedia()
    }

    private func refreshMedia() {
        guard let track = mediaTrack, config.media.enabled, config.media.showInHeader, config.showHeader else {
            mediaView.isHidden = true
            return
        }
        mediaView.isHidden = false
        mediaView.update(track: track, artwork: mediaArtwork, tint: foreground)
    }

    func open() {
        guard !isOpen else { return }
        onWillOpen?()
        isOpen = true
        startStats()
        scheduleBlocksRefresh()
        if config.detached {
            // Finestra macOS: si mostra come una finestra normale (con l'animazione di sistema).
            layoutForCurrentScreen()
            setPath(expandedPath())
            for v in fadingViews { v.alphaValue = 1 }
            if terminalWindow.isMiniaturized { terminalWindow.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            terminalWindow.makeKeyAndOrderFront(nil)
            terminalWindow.makeFirstResponder(current.view)
            current.refreshDirectory()
            if current.badge != nil { current.badge = nil; refreshTabBar() }
            return
        }
        let reopeningMidClose = panel.isVisible
        if !reopeningMidClose { layoutForCurrentScreen() }

        let from = reopeningMidClose ? (root.maskLayer.presentation()?.path ?? collapsedPath()) : collapsedPath()
        if !reopeningMidClose { setPath(collapsedPath()) }

        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(current.view)
        current.refreshDirectory()
        if current.badge != nil { current.badge = nil; refreshTabBar() }
        animateMask(from: from, to: expandedPath(), opening: true, completion: nil)

        for v in fadingViews { v.alphaValue = 0 }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = config.animation.style == "none" ? 0 : config.animation.duration * 0.6
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for v in fadingViews { v.animator().alphaValue = 1 }
        }

        if config.hideOnFocusLoss, !config.detached, clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.close()
            }
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        stopStats()
        closeFilePicker(refocus: false)
        closePalette(refocus: false)
        preview.close()
        if aiShown { closeAI(refocus: false) }
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        if config.detached {
            terminalWindow.orderOut(nil)
            onDidClose?()
            return
        }

        let from = root.maskLayer.presentation()?.path ?? expandedPath()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = config.animation.style == "none" ? 0 : config.animation.duration * 0.35
            for v in fadingViews { v.animator().alphaValue = 0 }
        }
        animateMask(from: from, to: collapsedPath(), opening: false) { [weak self] in
            guard let self, !self.isOpen else { return }
            self.panel.orderOut(nil)
            self.onDidClose?()
        }
    }

    /// Maschera e bordo condividono sempre lo stesso contorno.
    private var shapeLayers: [CAShapeLayer] { [root.maskLayer, root.borderShape] }

    private func setPath(_ path: CGPath) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in shapeLayers { l.path = path }
        CATransaction.commit()
    }

    private func animateMask(from: CGPath, to: CGPath, opening: Bool, completion: (() -> Void)?) {
        ShapeAnimator.animate(shapeLayers, from: from, to: to, opening: opening,
                              animation: config.animation, completion: completion)
    }

    @objc private func panelResignedKey() {
        // La finestra staccata resta aperta come una finestra normale.
        guard config.hideOnFocusLoss && !config.detached, isOpen else { return }
        // Passare dal terminale alla finestra dell'assistente (o viceversa) non è "andare altrove".
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen else { return }
            let key = NSApp.keyWindow
            if key === self.notchPanel || key === self.aiWindow || key === self.preview.window { return }
            self.close()
        }
    }

    @objc private func screensChanged() {
        if isOpen { layoutForCurrentScreen(); setPath(expandedPath()) }
    }

    // MARK: - Scorciatoie dentro il pannello

    /// Usa la barra di ricerca integrata di SwiftTerm (si chiude con Esc).
    private func findAction(_ action: NSFindPanelAction) {
        let item = NSMenuItem()
        item.tag = Int(action.rawValue)
        current.view.performFindPanelAction(item)
    }

    private static let digitKeyCodes: [Int: Int] = [
        kVK_ANSI_1: 1, kVK_ANSI_2: 2, kVK_ANSI_3: 3, kVK_ANSI_4: 4, kVK_ANSI_5: 5,
        kVK_ANSI_6: 6, kVK_ANSI_7: 7, kVK_ANSI_8: 8, kVK_ANSI_9: 9,
    ]

    private func handleKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(e.keyCode)

        if !palette.isHidden {
            if (panel.firstResponder as? NSTextView)?.delegate === palette.input {
                if mods == [.command], palette.handleCommandKey(code) { return true }
                if mods == [.command], code == kVK_ANSI_P { closePalette(); return true }
                return handlePickerKey(mods, code)
            }
            closePalette(refocus: false)
        }
        if code == kVK_ANSI_P, mods == [.command] { openPalette(); return true }
        if !filePicker.isHidden {
            if (panel.firstResponder as? NSTextView)?.delegate === filePicker.input { return handlePickerKey(mods, code) }
            closeFilePicker(refocus: false)   // si è cliccato altrove: il tasto va dove deve
        }
        if code == kVK_ANSI_O, mods == [.command] { toggleFilePicker(); return true }
        if mods == [.command], code == kVK_UpArrow || code == kVK_DownArrow {
            jumpBlock(previous: code == kVK_UpArrow)
            return true
        }
        if code == kVK_ANSI_C, mods == [.command, .shift] { copyBlockOutput(); return true }
        // Scrivendo si torna al prompt: il blocco non è più scelto (Esc fa solo questo).
        if selectedBlock != nil, !mods.contains(.command) {
            selectedBlock = nil
            scheduleBlocksRefresh()
            if code == kVK_Escape { return true }
        }
        // Esc chiude l'assistente (se è aperto); altrimenti arriva al terminale.
        if code == kVK_Escape, mods.isEmpty, aiShown { closeAI(); return true }
        // ⌘I: comando dal linguaggio naturale. ⌘⇧E: spiega selezione o ultimo errore.
        if code == kVK_ANSI_I, mods == [.command] { askAI(); return true }
        if code == kVK_ANSI_J, mods == [.command] { chatAI(); return true }
        if code == kVK_ANSI_E, mods == [.command, .shift] { explainAI(); return true }

        // ⌃Tab / ⌃⇧Tab: scheda successiva / precedente
        if code == kVK_Tab, mods == [.control] { cycleTab(1); return true }
        if code == kVK_Tab, mods == [.control, .shift] { cycleTab(-1); return true }

        guard mods.contains(.command) else { return false }

        // ⌘1…⌘8 = scheda n, ⌘9 = ultima
        if mods == [.command], let n = Self.digitKeyCodes[code] {
            selectTab(n == 9 ? sessions.count - 1 : n - 1)
            return true
        }
        // ⌘⇧[ / ⌘⇧] (anche ⌘⇧← / ⌘⇧→): scheda precedente / successiva
        if mods == [.command, .shift] {
            switch code {
            case kVK_ANSI_LeftBracket, kVK_LeftArrow: cycleTab(-1); return true
            case kVK_ANSI_RightBracket, kVK_RightArrow: cycleTab(1); return true
            default: break
            }
        }
        // ⌘⌥← / ⌘⌥→: sposta la scheda
        if mods == [.command, .option] {
            if code == kVK_LeftArrow { moveTab(-1); return true }
            if code == kVK_RightArrow { moveTab(1); return true }
        }

        if mods == [.command, .shift], code == kVK_ANSI_G { findAction(.previous); return true }

        guard mods == [.command], let key = e.charactersIgnoringModifiers?.lowercased() else {
            // ⌘⇧= (⌘+ su molte tastiere)
            if mods == [.command, .shift], e.charactersIgnoringModifiers == "+" {
                fontDelta += 1; applyFontToAll(); return true
            }
            return false
        }
        let terminal = current.view
        switch key {
        case "f": findAction(.showFindPanel); return true
        case "g": findAction(.next); return true
        case "t": newTabAction(); return true
        case "w": closeTab(at: selectedIndex); return true
        case "c": terminal.copy(self); return true
        case "v": terminal.paste(self); return true
        case "a": terminal.selectAll(self); return true
        case "k":
            terminal.clearScrollback()
            terminal.send(txt: "\u{0C}")
            return true
        case "=", "+": fontDelta += 1; applyFontToAll(); return true
        case "-": fontDelta -= 1; applyFontToAll(); return true
        case "0": fontDelta = 0; applyFontToAll(); return true
        case ",": close(); onOpenConfig?(); return true
        default: return false
        }
    }
}
