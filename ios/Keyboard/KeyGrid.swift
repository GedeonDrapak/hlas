import UIKit

private extension UIColor {
    static func keyboard(light: CGFloat, dark: CGFloat) -> UIColor {
        UIColor { appearance in
            UIColor(white: appearance.userInterfaceStyle == .dark ? dark : light, alpha: 1)
        }
    }
}

private enum Tone {
    static let key = UIColor.keyboard(light: 0.98, dark: 0.267)
    static let function = UIColor.keyboard(light: 0.75, dark: 0.235)
    static let label = UIColor.keyboard(light: 0.075, dark: 0.965)
    static let down = UIColor.keyboard(light: 0.79, dark: 0.42)
    static let accent = UIColor(red: 0.09, green: 0.9, blue: 0.56, alpha: 1)
}

/// Each key owns its entire cell including the gap. Reuse the same small set
/// of controls when a shift or a symbol page changes the visible legends.
@MainActor private final class Keycap: UIControl {
    private let face = UIView()
    private let legend = UILabel()
    private let icon = UIImageView()
    private let corner = UILabel()
    fileprivate var item: KeyGrid.Item = .space
    fileprivate weak var grid: KeyGrid?
    private var normal = Tone.key

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = [.keyboardKey]
        for sub in [face, legend, icon, corner] {
            sub.isUserInteractionEnabled = false
            addSubview(sub)
        }
        face.layer.cornerCurve = .continuous
        face.layer.cornerRadius = 8
        legend.textAlignment = .center
        legend.adjustsFontSizeToFitWidth = true
        legend.minimumScaleFactor = 0.64
        icon.contentMode = .center
        corner.font = .systemFont(ofSize: 10, weight: .medium)
        corner.textColor = .secondaryLabel
        corner.textAlignment = .right
    }
    required init?(coder: NSCoder) { fatalError() }

    fileprivate func show(_ item: KeyGrid.Item, selected: Bool = false) {
        self.item = item
        var title = ""
        var symbol: String?
        var small = true
        var name: String?
        var function = true
        switch item {
        case .character(let value):
            title = value
            small = false
            function = false
            if value == "´" { name = "Čárka, poklepáním háček" }
        case .shift(let locked):
            symbol = locked ? "capslock.fill" : selected ? "shift.fill" : "shift"
            name = locked ? "Vypnout velká písmena" : "Velká písmena"
        case .backspace: symbol = "delete.left"; name = "Smazat znak"
        case .space: name = "mezera"; function = false
        case .returnKey(let text):
            if text.isEmpty { symbol = "return"; name = "Nový řádek" } else { title = text }
        case .numbers: title = "123"
        case .letters: title = "ABC"
        case .symbols: title = "#+="
        case .emoji: symbol = "face.smiling"; name = "Emoji"
        }
        accessibilityLabel = name ?? title
        normal = selected ? Tone.accent : function ? Tone.function : Tone.key
        face.backgroundColor = normal
        legend.text = title
        legend.font = .systemFont(ofSize: small ? 17 : 24, weight: small ? .medium : .regular)
        legend.textColor = selected ? UIColor(white: 0.07, alpha: 1) : Tone.label
        icon.image = symbol.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)) }
        icon.tintColor = legend.textColor
        corner.text = item == .space ? "CZ EN" : nil
        accessibilityHint = item == .space ? "Tažením posuneš kurzor." : nil
        accessibilityCustomActions = nil
        if case .character(let value) = item {
            let alternatives = KeyLayout.alternatives(value)
            if !alternatives.isEmpty {
                accessibilityCustomActions = alternatives.map { variant in
                    UIAccessibilityCustomAction(name: variant) { [weak self] _ in
                        self?.grid?.commit(.character(variant))
                        return true
                    }
                }
            }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        face.frame = bounds.insetBy(dx: 2.7, dy: 3.6)
        icon.frame = face.frame
        legend.frame = face.frame.insetBy(dx: 1, dy: 0)
        corner.frame = CGRect(x: face.frame.minX + 4, y: face.frame.maxY - 16,
                              width: max(0, face.frame.width - 11), height: 13)
    }

    override var isHighlighted: Bool {
        didSet { face.backgroundColor = isHighlighted ? Tone.down : normal }
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        isHighlighted = true
        grid?.begin(self, touch: touch)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        grid?.move(self, touch: touch)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        isHighlighted = false
        grid?.end(self, touch: touch)
    }

    override func cancelTracking(with event: UIEvent?) {
        isHighlighted = false
        grid?.cancel(self)
    }

    override func accessibilityActivate() -> Bool {
        grid?.commit(item)
        return true
    }
}

@MainActor final class KeyGrid: UIView {
    enum Item: Equatable {
        case character(String), shift(Bool), backspace, space, returnKey(String)
        case numbers, letters, symbols, emoji
    }
    var insert: ((String) -> Void)?
    var remove: (() -> Void)?
    var adjust: ((Int) -> Void)?
    var returnTitle = "" { didSet { if returnTitle != oldValue { rebuild() } } }
    var requiresGlobe = false { didSet { if requiresGlobe != oldValue { rebuild() } } }
    let globe = UIButton(type: .system)
    private var caps = [Keycap]()
    private var rows = [[Keycap]]()
    private var page: KeyLayout.Page = .letters
    private var uppercase = false
    private var locked = false
    private var lastShift = -Double.infinity
    private var mark: KeyLayout.Mark?
    private var delayed: Timer?
    private weak var held: Keycap?
    private var variants = [String]()
    private var selected = 0
    private var sliding = false
    private var startX: CGFloat = 0
    private var lastX: CGFloat = 0
    private let menu = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        for _ in 0..<34 {
            let key = Keycap()
            key.grid = self
            caps.append(key)
            addSubview(key)
        }
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.accessibilityLabel = "Další klávesnice"
        globe.backgroundColor = Tone.function
        globe.layer.cornerRadius = 8
        globe.tintColor = Tone.label
        addSubview(globe)
        menu.isHidden = true
        menu.isUserInteractionEnabled = false
        menu.distribution = .fillEqually
        menu.layer.cornerRadius = 11
        menu.backgroundColor = Tone.key
        menu.layer.shadowOpacity = 0.28
        menu.layer.shadowRadius = 5
        menu.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(menu)
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func rebuild() {
        let texts = KeyLayout.rows(page)
        var used = 0
        rows = []
        func add(_ items: [Item]) {
            var row = [Keycap]()
            for item in items {
                let key = caps[used]
                key.isHidden = false
                var highlight = false
                if case .shift = item { highlight = uppercase }
                if case .character("´") = item { highlight = mark != nil }
                key.show(item, selected: highlight)
                row.append(key)
                used += 1
            }
            rows.append(row)
        }
        func map(_ values: [String]) -> [Item] {
            values.map { .character(uppercase && page == .letters ? $0.uppercased() : $0) }
        }
        add(map(texts[0]))
        add(map(texts[1]))
        let left: Item = page == .letters ? .shift(locked) : page == .numbers ? .symbols : page == .emoji ? .character("🥳") : .numbers
        add([left] + map(texts[2]) + [.backspace])
        var footer: [Item] = [page == .letters || page == .emoji ? .numbers : .letters]
        if !requiresGlobe { footer.append(page == .emoji ? .letters : .emoji) }
        footer += [.space, .returnKey(returnTitle)]
        add(footer)
        for key in caps.dropFirst(used) { key.isHidden = true }
        globe.isHidden = !requiresGlobe
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height / 4
        guard w > 0, h > 0 else { return }
        let key = w / 10
        for (r, row) in rows.enumerated() {
            var x: CGFloat = 0
            let y = CGFloat(r) * h
            for (i, cap) in row.enumerated() {
                let width: CGFloat
                if r == 3 {
                    if i == 0 { width = w * 0.126 }
                    else if cap.item == .emoji || cap.item == .letters { width = w * 0.126 }
                    else if cap.item == .space { width = w * 0.505 }
                    else { width = w - x }
                } else if r == 2 {
                    width = i == 0 || i == row.count - 1 ? key * 1.5 : 7 * key / CGFloat(row.count - 2)
                } else { width = w / CGFloat(row.count) }
                cap.frame = CGRect(x: x, y: y, width: width, height: h)
                x += width
                if r == 3 && i == 0 && requiresGlobe {
                    globe.frame = CGRect(x: x, y: y, width: w * 0.126, height: h).insetBy(dx: 2.7, dy: 3.6)
                    x += w * 0.126
                }
            }
        }
    }

    func resetTouch() {
        delayed?.invalidate()
        delayed = nil
        held = nil
        variants = []
        menu.isHidden = true
        sliding = false
    }

    fileprivate func begin(_ cap: Keycap, touch: UITouch) {
        resetTouch()
        held = cap
        startX = touch.location(in: self).x
        lastX = startX
        switch cap.item {
        case .backspace:
            remove?()
            let timer = Timer(timeInterval: 0.085, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    if self?.held?.item == .backspace { self?.remove?() }
                }
            }
            timer.fireDate = Date().addingTimeInterval(0.42)
            RunLoop.main.add(timer, forMode: .common)
            delayed = timer
        case .character(let value):
            let options = KeyLayout.alternatives(value)
            guard !options.isEmpty else { return }
            let timer = Timer(timeInterval: 0.32, repeats: false) { [weak self, weak cap] _ in
                Task { @MainActor in
                    guard let self, let cap, self.held === cap else { return }
                    self.presentVariants(options, key: cap)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            delayed = timer
        default: break
        }
    }

    private func presentVariants(_ values: [String], key: Keycap) {
        variants = values
        for view in menu.arrangedSubviews { view.removeFromSuperview() }
        let width = min(bounds.width - 8, CGFloat(values.count) * 41)
        let x = max(4, min(bounds.width - width - 4, key.frame.midX - 20))
        menu.frame = CGRect(x: x, y: key.frame.minY - 44, width: width, height: 46)
        for value in values {
            let title = UILabel()
            title.text = value
            title.textColor = Tone.label
            title.font = .systemFont(ofSize: 23, weight: .medium)
            title.textAlignment = .center
            title.layer.cornerRadius = 9
            title.clipsToBounds = true
            menu.addArrangedSubview(title)
        }
        selectVariant(0)
        menu.isHidden = false
    }

    private func selectVariant(_ index: Int) {
        selected = index
        for (position, view) in menu.arrangedSubviews.enumerated() {
            view.backgroundColor = position == index ? Tone.accent : .clear
            (view as? UILabel)?.textColor = position == index ? UIColor(white: 0.07, alpha: 1) : Tone.label
        }
    }

    fileprivate func move(_ cap: Keycap, touch: UITouch) {
        guard held === cap else { return }
        let point = touch.location(in: self)
        if cap.item == .space {
            let offset = Int((point.x - lastX) / 9)
            if abs(point.x - startX) > 10 { sliding = true }
            if sliding && offset != 0 { adjust?(offset); lastX += CGFloat(offset * 9) }
        } else if !variants.isEmpty {
            let width = menu.frame.width / CGFloat(variants.count)
            guard width > 0 else { return }
            if abs(point.x - startX) >= 9 || point.y < cap.frame.minY {
                let index = Int((point.x - menu.frame.minX) / width)
                selectVariant(min(variants.count - 1, max(0, index)))
            }
        }
    }

    fileprivate func end(_ cap: Keycap, touch: UITouch?) {
        // Overlapping finger events still commit each key once.
        guard held === cap else {
            if case .character = cap.item { commit(cap.item) }
            return
        }
        defer { resetTouch() }
        if cap.item == .backspace || sliding { return }
        if !variants.isEmpty { commit(.character(variants[selected])); return }
        if let touch, !cap.bounds.insetBy(dx: -14, dy: -16).contains(touch.location(in: cap)) { return }
        commit(cap.item)
    }

    fileprivate func cancel(_ cap: Keycap) {
        if held === cap { resetTouch() }
    }

    fileprivate func commit(_ item: Item) {
        switch item {
        case .numbers: page = .numbers
        case .letters: page = .letters
        case .symbols: page = .symbols
        case .emoji: page = .emoji
        case .shift:
            let now = ProcessInfo.processInfo.systemUptime
            locked = now - lastShift < 0.35 && !locked
            uppercase = locked || !uppercase
            lastShift = locked ? -.infinity : now
        case .character("´"): mark = mark == .acute ? .caron : .acute
        case .character("ˇ"): mark = .caron
        case .character("°"): mark = .ring
        case .character(let value):
            insert?(KeyLayout.marked(value, with: mark))
            if mark == nil && (!uppercase || locked) { return }
            mark = nil
            if !locked { uppercase = false }
        case .space:
            insert?(" ")
            if page != .numbers && page != .symbols && mark == nil { return }
            page = .letters
            mark = nil
        case .returnKey: insert?("\n"); return
        case .backspace: remove?(); return
        }
        rebuild()
    }
}
