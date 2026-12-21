import UIKit

/// No microphone, provider, Keychain or network code is linked into this
/// extension. Commands go to the session already enabled by the user.
final class KeyboardController: UIInputViewController {
    private let green = UIColor(red: 0.07, green: 0.90, blue: 0.52, alpha: 1)
    private let dark = UIColor(white: 0.08, alpha: 1)
    private let grid = KeyGrid()
    private let bar = UIStackView()
    private let heading = UILabel()
    private let hint = UILabel()
    private let voice = UIButton(type: .system)
    private let secondary = UIButton(type: .system)
    private var bridge: KeyboardBridge?
    private var watch: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var status: VoiceStatus?
    private var active = false
    private var lastPresence = Date.distantPast
    private var waiting: UUID?
    private var origin: UUID?
    private var began: TimeInterval?
    private var pendingStop: VoiceCommand.Action?
    private var inserted: UUID?
    private var prompt: String?
    private var height: NSLayoutConstraint?
    private var failureTimer: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        setup()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        active = true
        grid.requiresGlobe = needsInputModeSwitchKey
        updateReturnKey()
        bridge = hasFullAccess ? KeyboardBridge.shared : nil
        watch?.cancel()
        watch = bridge?.observe { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        timer?.invalidate()
        refresh(force: true)
        guard bridge != nil else { return }
        let tick = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    override func viewWillDisappear(_ animated: Bool) {
        active = false
        if status?.phase == .listening || (waiting != nil && status?.phase == .ready) {
            send(.pause, request: waiting)
        }
        timer?.invalidate()
        watch?.cancel()
        grid.resetTouch()
        failureTimer?.cancel()
        waiting = nil
        origin = nil
        began = nil
        pendingStop = nil
        status = nil
        prompt = nil
        bridge = nil
        super.viewWillDisappear(animated)
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        if origin != nil && origin != textDocumentProxy.documentIdentifier { origin = nil }
        updateReturnKey()
    }

    override func selectionWillChange(_ textInput: UITextInput?) {
        super.selectionWillChange(textInput)
        origin = nil
    }

    private func updateReturnKey() {
        switch textDocumentProxy.returnKeyType {
        case .search, .google, .yahoo: grid.returnTitle = "Hledat"
        case .done: grid.returnTitle = "Hotovo"
        case .send: grid.returnTitle = "Odeslat"
        case .next: grid.returnTitle = "Další"
        case .go: grid.returnTitle = "Přejít"
        default: grid.returnTitle = ""
        }
    }

    private func setup() {
        view.backgroundColor = UIColor { traits in
            UIColor(white: traits.userInterfaceStyle == .dark ? 0.138 : 0.885, alpha: 1)
        }
        let h = view.heightAnchor.constraint(equalToConstant: 266)
        h.priority = .defaultHigh
        height = h
        grid.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.axis = .horizontal
        bar.spacing = 6
        bar.alignment = .center
        view.addSubview(bar)
        view.addSubview(grid)
        grid.globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        grid.insert = { [weak self] value in
            self?.origin = nil
            self?.textDocumentProxy.insertText(value)
        }
        grid.remove = { [weak self] in
            self?.origin = nil
            self?.textDocumentProxy.deleteBackward()
        }
        grid.adjust = { [weak self] offset in
            self?.origin = nil
            self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        }

        let info = UIStackView(arrangedSubviews: [heading, hint])
        info.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(changeLanguage)))
        info.axis = .vertical
        info.alignment = .leading
        info.spacing = 1
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        hint.font = .systemFont(ofSize: 12, weight: .medium)
        for label in [heading, hint] {
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.78
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        hint.textColor = .secondaryLabel
        hint.numberOfLines = 2
        bar.addArrangedSubview(info)
        secondary.accessibilityIdentifier = "KeyboardSecondary"
        secondary.tintColor = .secondaryLabel
        secondary.addTarget(self, action: #selector(secondaryAction), for: .touchUpInside)
        bar.addArrangedSubview(secondary)
        voice.accessibilityIdentifier = "KeyboardMic"
        voice.backgroundColor = green
        voice.tintColor = dark
        voice.setTitleColor(dark, for: .normal)
        voice.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        voice.titleLabel?.adjustsFontSizeToFitWidth = true
        voice.titleLabel?.minimumScaleFactor = 0.76
        voice.setPreferredSymbolConfiguration(.init(pointSize: 18, weight: .semibold), forImageIn: .normal)
        voice.layer.cornerRadius = 21
        voice.layer.cornerCurve = .continuous
        voice.addTarget(self, action: #selector(startTouch), for: .touchDown)
        voice.addTarget(self, action: #selector(endTouch), for: .touchUpInside)
        voice.addTarget(self, action: #selector(cancelTouch), for: [.touchCancel, .touchUpOutside])
        bar.addArrangedSubview(voice)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            h, bar.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 13),
            bar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -7),
            bar.heightAnchor.constraint(equalToConstant: 48),
            secondary.widthAnchor.constraint(equalToConstant: 44),
            secondary.heightAnchor.constraint(equalToConstant: 44),
            voice.heightAnchor.constraint(equalToConstant: 44),
            voice.widthAnchor.constraint(equalToConstant: 139),
            grid.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 1),
            grid.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 3),
            grid.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -3),
            grid.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -3)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let target: CGFloat = traitCollection.verticalSizeClass == .compact ? 214 : 266
        if height?.constant != target { height?.constant = target }
    }

    private func refresh(force: Bool = false) {
        guard active else { return }
        if !hasFullAccess { bridge = nil }
        let current = bridge?.read()
        let changed = current?.phase != status?.phase || current?.session != status?.session
            || current?.request != status?.request || current?.engine != status?.engine || current?.message != status?.message
        if changed { prompt = nil }
        // An unclaimed transcript can expire while the keyboard stays open.
        // Clear its request only on return to ready, never while waiting
        // for the original start command to be acknowledged.
        let returnedToIdle = changed && current?.phase == .ready
        status = current
        if changed || force { hasDictationKey = current != nil }
        if let current, current.request == waiting, waiting != nil {
            if current.phase == .listening, let pendingStop {
                self.pendingStop = nil
                send(pendingStop)
            } else if current.phase == .result, let origin,
                      origin == textDocumentProxy.documentIdentifier {
                insertResult()
            }
        }
        if let current, current.phase == .listening, let id = current.request,
           -lastPresence.timeIntervalSinceNow > 1 {
            lastPresence = Date()
            bridge?.markPresent(id, at: lastPresence)
        }
        if current == nil || returnedToIdle {
            failureTimer?.cancel()
            origin = nil
            waiting = nil
            pendingStop = nil
            began = nil
        }
        if changed || force || current?.phase == .listening {
            UIView.performWithoutAnimation { render() }
        }
    }

    @objc private func changeLanguage() {
        guard status?.phase == .ready, status?.engine.hasPrefix("iPhone") == true, waiting == nil else { return }
        send(.language)
    }

    private func render() {
        let state = status
        heading.text = state?.engine ?? "Hlas"
        secondary.isHidden = state == nil
        let discard = state?.phase == .listening || state?.phase == .failed || state?.phase == .transcribing
        secondary.setImage(UIImage(systemName: discard ? "xmark.circle" : "power"), for: .normal)
        secondary.accessibilityLabel = discard ? "Zahodit diktát" : "Vypnout mikrofon"
        var title = "Diktovat"
        var symbol = "mic.fill"
        var detail = hasFullAccess ? "Zapni mikrofon v Hlasu" : "Pro hlas povol plný přístup"
        switch state?.phase {
        case .ready:
            if state?.engine.hasPrefix("iPhone") == true {
                heading.text = (state?.engine ?? "") + " ⇄"
                detail = state?.message ?? "Klepni pro CS / EN"
            } else { detail = "Podrž nebo klepni" }
        case .listening:
            let elapsed = max(0, Int(Date().timeIntervalSince(state?.started ?? Date())))
            title = "Zastavit"
            symbol = "stop.fill"
            detail = state?.message ?? ("Poslouchám  " + String(format: "%d:%02d", elapsed / 60, elapsed % 60))
        case .transcribing:
            symbol = "waveform"
            title = "Přepisuju…"
            detail = "Text vložím za chvíli"
        case .result:
            title = "Vložit text"
            symbol = "text.insert"
            detail = "Přepis je připravený"
        case .failed:
            title = "Zkusit znovu"
            symbol = "arrow.clockwise"
            detail = state?.message ?? "Diktát čeká v Hlasu"
        case .none: break
        }
        voice.setImage(UIImage(systemName: symbol), for: .normal)
        voice.setTitle("  " + title, for: .normal)
        voice.accessibilityLabel = title
        voice.accessibilityHint = prompt ?? detail
        heading.isHidden = prompt != nil
        hint.text = prompt ?? detail
    }

    private func send(_ action: VoiceCommand.Action, request: UUID? = nil) {
        guard let bridge, let status, hasFullAccess else { return }
        do {
            try bridge.send(VoiceCommand(action: action, session: status.session,
                request: request ?? status.request, created: Date()))
        } catch { prompt = "Příkaz neprošel. Zkontroluj plný přístup."; render() }
    }

    @objc private func startTouch() {
        guard status?.phase == .ready, waiting == nil else { return }
        let id = UUID()
        waiting = id
        origin = textDocumentProxy.documentIdentifier
        began = ProcessInfo.processInfo.systemUptime
        prompt = nil
        send(.start, request: id)
        failureTimer?.cancel()
        failureTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.waiting == id,
                self.status?.phase == .ready else { return }
            self.waiting = nil
            self.origin = nil
            self.began = nil
            self.pendingStop = nil
            self.prompt = "Znovu zapni režim klávesnice v Hlasu."
            self.render()
        }
    }

    @objc private func endTouch() {
        if let began {
            self.began = nil
            if ProcessInfo.processInfo.systemUptime - began >= 0.35 {
                if status?.phase == .listening { send(.stop) } else { pendingStop = .stop }
            }
            return
        }
        switch status?.phase {
        case .listening: send(.stop)
        case .result: insertResult()
        case .failed:
            waiting = status?.request
            origin = textDocumentProxy.documentIdentifier
            send(.retry)
        case .none:
            prompt = hasFullAccess ? "Hlas → Klávesnice → Zapnout mikrofon" :
                "Nastavení → Obecné → Klávesnice → Klávesnice → Hlas → Povolit plný přístup."
            render()
        default: break
        }
    }

    @objc private func cancelTouch() {
        guard began != nil else { return }
        began = nil
        origin = nil
        if status?.phase == .listening { send(.cancel) } else { pendingStop = .cancel }
    }

    @objc private func secondaryAction() {
        guard let status else { return }
        origin = nil
        waiting = nil
        pendingStop = nil
        began = nil
        send(status.phase == .ready || status.phase == .result ? .close : .cancel)
    }

    private func insertResult() {
        guard active, let state = status, state.phase == .result, let id = state.request,
              inserted != id, let text = state.text, !text.isEmpty,
              let verified = bridge?.read(), verified.request == id, verified.session == state.session,
              verified.phase == .result else { return }
        inserted = id
        waiting = nil
        origin = nil
        // Use only the immediate boundary, locally. Never send surrounding
        // text to the host or add spaces to URLs, email or numeric input.
        let kind = textDocumentProxy.keyboardType ?? .default
        let prose = kind == .default || kind == .twitter || kind == .webSearch
        let beginsWord = text.first.map { $0.isLetter || $0.isNumber } ?? false
        let separate = prose && beginsWord && textDocumentProxy.documentContextBeforeInput?.last.map {
            $0.isLetter || $0.isNumber || ".,!?)]}".contains($0)
        } == true
        textDocumentProxy.insertText(separate ? " " + text : text)
        send(.consume)
    }
}
