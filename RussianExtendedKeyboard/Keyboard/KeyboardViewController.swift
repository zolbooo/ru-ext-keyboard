import NaturalLanguage
import UIKit

final class KeyboardViewController: UIInputViewController {
    private enum BackspaceTiming {
        static let initialRepeatDelay: TimeInterval = 0.5
        static let characterRepeatInterval: TimeInterval = 0.1
        static let wordRepeatInterval: TimeInterval = 0.3
        static let characterRepeatsBeforeWords = 20
    }

    private enum Page {
        case letters
        case symbols
        case moreSymbols
    }

    private let letterRows = [
        ["й", "ц", "у", "к", "е", "н", "г", "ш", "щ", "з", "х"],
        ["ф", "ы", "в", "а", "п", "р", "о", "л", "д", "ж", "э"],
        ["я", "ч", "с", "м", "и", "т", "ь", "б", "ю"]
    ]

    private let symbolRows = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "₽", "&", "@", "\""] ,
        [".", ",", "?", "!", "'"]
    ]

    private let moreSymbolRows = [
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
        ["_", "\\", "|", "~", "<", ">", "$", "€", "£", "•"],
        [".", ",", "?", "!", "'"]
    ]

    private let keyboardContent = UIView()
    private let touchRouter = KeyboardTouchRouterView()
    private weak var layoutContainer: UIView?
    private var page: Page = .letters
    private var symbolPageReturn = SymbolPageReturnPolicy()
    private var symbolPageDocumentIdentifier: UUID?
    private var shifted = false
    private var characterKeys: [(button: KeyboardButton, character: String)] = []
    private var keyboardRows: [UIView] = []
    private var appliedMetrics: KeyboardMetrics?
    private var appliedLayoutWidth: CGFloat?
    private var keyboardHeightConstraint: NSLayoutConstraint!
    private var variantPresentationFeedback: UIImpactFeedbackGenerator?
    private var variantSelectionFeedback: UISelectionFeedbackGenerator?
    private var variantPopup: VariantPopup?
    private var backspaceRepeatTimer: Timer?
    private var backspaceRepeatCount = 0
    // Word deletion starts only after a sustained backspace hold.
    private lazy var backspaceWordTokenizer = NLTokenizer(unit: .word)
    private weak var returnKey: KeyboardButton?
    private var appliedReturnKeyType: UIReturnKeyType?
    // Devices without the system globe bar (iPad, Touch ID iPhones) need an
    // in-keyboard switcher. Read in viewWillAppear, alongside the other host traits.
    private var showsInputModeSwitchKey = false
    private var cursorDocumentIdentifier: UUID?
    private var cursorActivationFeedback: UIImpactFeedbackGenerator?
    private var cursorSelectionFeedback: UISelectionFeedbackGenerator?
    private var lastCursorFeedbackTime: TimeInterval = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        configureRootView()
        rebuildKeyboard()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateLayoutMetrics()
        if let layoutContainer {
            layoutContainer.bringSubviewToFront(touchRouter)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateInputModeSwitchKey()
        updateReturnKey()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Fallback in case the host settles the switch-key requirement after appearance.
        updateInputModeSwitchKey()
    }

    private func updateInputModeSwitchKey() {
        guard needsInputModeSwitchKey != showsInputModeSwitchKey else { return }
        showsInputModeSwitchKey = needsInputModeSwitchKey
        rebuildKeyboard()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        touchRouter.cancelAllTouches()
        endBackspace()
        dismissVariantPopup()
    }

    deinit {
        touchRouter.cancelAllTouches()
        backspaceRepeatTimer?.invalidate()
    }

    private func configureRootView() {
        view.backgroundColor = .clear
        view.isOpaque = false
        view.clipsToBounds = false
        inputView?.backgroundColor = .clear
        inputView?.isOpaque = false
        inputView?.clipsToBounds = false

        guard let container = inputView ?? view else { return }
        layoutContainer = container

        // Keep an Auto Layout boundary for the system's input-view sizing. The
        // rows inside it use frames, but must not leave the host with a detached
        // content area and its initial, oversized keyboard height.
        keyboardContent.translatesAutoresizingMaskIntoConstraints = false
        touchRouter.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(keyboardContent)
        container.addSubview(touchRouter)
        touchRouter.cursorModeChanged = { [weak self] enabled in
            guard let self else { return }
            self.endBackspace()
            self.dismissVariantPopup()
            if enabled {
                guard let identifier = self.currentDocumentIdentifier else {
                    self.touchRouter.cancelAllTouches()
                    return
                }
                self.cursorDocumentIdentifier = identifier
            } else {
                self.cursorDocumentIdentifier = nil
            }
            self.touchRouter.buttons.forEach { $0.setCursorMode(enabled) }
        }
        touchRouter.cursorBegan = { [weak self] in
            self?.playCursorActivationFeedback()
        }
        touchRouter.moveCursor = { [weak self] offset in
            guard let self else { return }
            guard let identifier = self.currentDocumentIdentifier,
                  self.cursorDocumentIdentifier == identifier else {
                self.touchRouter.cancelAllTouches()
                return
            }
            let context = offset < 0
                ? self.textDocumentProxy.documentContextBeforeInput
                : self.textDocumentProxy.documentContextAfterInput
            let documentOffset = SpaceCursorMotion.documentOffset(for: offset, context: context)
            if documentOffset != 0 {
                self.textDocumentProxy.adjustTextPosition(byCharacterOffset: documentOffset)
                self.playCursorMovementFeedback()
            }
        }
        keyboardHeightConstraint = container.heightAnchor.constraint(equalToConstant: 216)
        NSLayoutConstraint.activate([
            keyboardHeightConstraint,
            keyboardContent.topAnchor.constraint(equalTo: container.topAnchor),
            keyboardContent.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            keyboardContent.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            keyboardContent.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            touchRouter.topAnchor.constraint(equalTo: container.topAnchor),
            touchRouter.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            touchRouter.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            touchRouter.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    private var currentDocumentIdentifier: UUID? {
        // UIKit can return nil while the proxy is disconnected, despite this
        // public getter's nonnull annotation. Read the Objective-C result before
        // bridging: direct Swift access traps in UUID._unconditionallyBridgeFromObjectiveC.
        textDocumentProxy.perform(#selector(getter: UITextDocumentProxy.documentIdentifier))?
            .takeUnretainedValue() as? UUID
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        if let cursorDocumentIdentifier,
           cursorDocumentIdentifier != currentDocumentIdentifier {
            touchRouter.cancelAllTouches()
        }
        updateReturnKey()
    }

    private func rebuildKeyboard() {
        touchRouter.cancelAllTouches()
        dismissVariantPopup()
        characterKeys.removeAll()
        touchRouter.buttons.removeAll()
        keyboardRows.forEach { $0.removeFromSuperview() }
        keyboardRows.removeAll(keepingCapacity: true)

        let rows: [[String]]
        switch page {
        case .letters:
            rows = letterRows
        case .symbols:
            rows = symbolRows
        case .moreSymbols:
            rows = moreSymbolRows
        }
        keyboardContent.addSubview(makeCharacterRow(rows[0]))
        keyboardContent.addSubview(makeCharacterRow(rows[1]))
        keyboardContent.addSubview(makeThirdRow(rows[2]))
        keyboardContent.addSubview(makeBottomRow())
        touchRouter.buttons = keyboardRows.flatMap { $0.subviews.compactMap { $0 as? KeyboardButton } }
        updateLayoutMetrics(force: true)
    }

    private func makeCharacterRow(_ characters: [String]) -> UIView {
        let row = makeRow()
        characters.forEach { row.addSubview(makeCharacterKey($0)) }
        return row
    }

    private func makeThirdRow(_ characters: [String]) -> UIView {
        let row = makeRow()

        let leading: KeyboardButton
        switch page {
        case .letters:
            leading = makeIconKey("shift", accessibilityLabel: "Сдвиг")
        case .symbols:
            leading = makeKey(title: "#+=", action: nil)
            leading.accessibilityLabel = "Дополнительные символы"
        case .moreSymbols:
            leading = makeKey(title: "123", action: nil)
            leading.accessibilityLabel = "Цифры"
        }
        if page != .letters {
            leading.setNativeUtilityTextStyle()
        }
        leading.tapAction = { [weak self, weak leading] in
            guard let self else { return }
            switch self.page {
            case .letters:
                self.shifted.toggle()
                leading?.setImage(
                    UIImage(systemName: self.shifted ? "shift.fill" : "shift"),
                    for: .normal
                )
                self.updateCharacterKeys()
            case .symbols:
                self.page = .moreSymbols
                self.rebuildKeyboard()
            case .moreSymbols:
                self.page = .symbols
                self.rebuildKeyboard()
            }
        }
        row.addSubview(leading)
        characters.forEach { row.addSubview(makeCharacterKey($0)) }

        let delete = makeIconKey("delete.left", accessibilityLabel: "Удалить")
        delete.pressBeganAction = { [weak self] in
            self?.beginBackspace()
        }
        delete.pressEndedAction = { [weak self] in
            self?.endBackspace()
        }
        row.addSubview(delete)
        return row
    }

    private func beginBackspace() {
        endBackspace()
        textDocumentProxy.deleteBackward()
        scheduleBackspaceRepeat(after: BackspaceTiming.initialRepeatDelay)
    }

    private func scheduleBackspaceRepeat(after delay: TimeInterval) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }

            if self.backspaceRepeatCount < BackspaceTiming.characterRepeatsBeforeWords {
                self.textDocumentProxy.deleteBackward()
                self.backspaceRepeatCount += 1
                let nextDelay = self.backspaceRepeatCount
                    == BackspaceTiming.characterRepeatsBeforeWords
                    ? BackspaceTiming.wordRepeatInterval
                    : BackspaceTiming.characterRepeatInterval
                self.scheduleBackspaceRepeat(after: nextDelay)
            } else {
                let deletedWord = self.deletePreviousWord()
                self.scheduleBackspaceRepeat(
                    after: deletedWord
                        ? BackspaceTiming.wordRepeatInterval
                        : BackspaceTiming.characterRepeatInterval
                )
            }
        }
        backspaceRepeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @discardableResult
    private func deletePreviousWord() -> Bool {
        guard let context = textDocumentProxy.documentContextBeforeInput,
              !context.isEmpty else {
            textDocumentProxy.deleteBackward()
            return false
        }

        backspaceWordTokenizer.string = context
        defer { backspaceWordTokenizer.string = nil }
        guard let tokenRange = backspaceWordTokenizer
            .tokens(for: context.startIndex..<context.endIndex)
            .last else {
            textDocumentProxy.deleteBackward()
            return false
        }
        let characterCount = context[tokenRange.lowerBound..<context.endIndex].count
        for _ in 0..<characterCount {
            textDocumentProxy.deleteBackward()
        }
        return true
    }

    private func endBackspace() {
        backspaceRepeatTimer?.invalidate()
        backspaceRepeatTimer = nil
        backspaceRepeatCount = 0
    }

    private func makeBottomRow() -> UIView {
        let row = makeRow()

        let pageKey = makeKey(
            title: page == .letters ? "123" : "АБВ"
        ) { [weak self] in
            guard let self else { return }
            self.symbolPageReturn.reset()
            self.symbolPageDocumentIdentifier = self.currentDocumentIdentifier
            self.page = self.page == .letters ? .symbols : .letters
            self.shifted = false
            self.rebuildKeyboard()
        }
        pageKey.accessibilityLabel = page == .letters ? "Цифры" : "Буквы"
        pageKey.setNativeUtilityTextStyle()
        row.addSubview(pageKey)

        if showsInputModeSwitchKey {
            let nextKeyboard = makeIconKey(
                "globe",
                accessibilityLabel: "Следующая клавиатура"
            ) { [weak self] in
                self?.advanceToNextInputMode()
            }
            row.addSubview(nextKeyboard)
        }

        let space = makeKey(title: "") { [weak self] in
            self?.insert(" ")
        }
        space.accessibilityLabel = "Пробел"
        space.accessibilityHint = "Удерживайте и двигайте пальцем влево или вправо для перемещения курсора"
        space.isCursorKey = true
        space.pressBeganAction = { [weak self] in
            self?.prepareCursorFeedback()
        }
        row.addSubview(space)

        let enter = KeyboardButton()
        enter.setPreferredSymbolConfiguration(Self.symbolConfiguration, forImageIn: .normal)
        enter.tapAction = { [weak self] in
            self?.insert("\n")
        }
        row.addSubview(enter)
        returnKey = enter
        appliedReturnKeyType = nil
        // Reading a proxy trait before the host sends its text state makes UIKit build
        // a placeholder state by enumerating input modes. viewWillAppear sets the first icon.
        if view.window != nil { updateReturnKey() }
        return row
    }

    private func updateReturnKey() {
        guard let returnKey else { return }

        let returnKeyType = textDocumentProxy.returnKeyType ?? .default
        guard returnKeyType != appliedReturnKeyType else { return }
        appliedReturnKeyType = returnKeyType
        switch returnKeyType {
        case .search:
            returnKey.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
            returnKey.accessibilityLabel = "Найти"
        case .done:
            returnKey.setImage(UIImage(systemName: "checkmark"), for: .normal)
            returnKey.accessibilityLabel = "Готово"
        case .go:
            returnKey.setImage(UIImage(systemName: "arrow.right"), for: .normal)
            returnKey.accessibilityLabel = "Перейти"
        case .next:
            returnKey.setImage(UIImage(systemName: "arrow.right.to.line"), for: .normal)
            returnKey.accessibilityLabel = "Далее"
        case .send:
            returnKey.setImage(UIImage(systemName: "paperplane.fill"), for: .normal)
            returnKey.accessibilityLabel = "Отправить"
        default:
            returnKey.setImage(UIImage(systemName: "return"), for: .normal)
            returnKey.accessibilityLabel = "Ввод"
        }
    }

    private func makeCharacterKey(_ character: String) -> KeyboardButton {
        let key = KeyboardButton()
        key.tapAction = { [weak self] in
            guard let self else { return }
            self.insert(self.shifted ? character.uppercased() : character)
            self.resetShiftIfNeeded()
        }
        characterKeys.append((key, character))
        key.isRoutableCharacter = true

        if !variants(for: character).isEmpty {
            key.pressBeganAction = { [weak self] in
                self?.prepareVariantFeedback()
            }
            key.longPressBeganAction = { [weak self, weak key] location in
                guard let self, let key else { return }
                self.beginVariantSelection(
                    character: character,
                    from: key,
                    at: self.view.convert(location, from: self.touchRouter)
                )
            }
            key.longPressMovedAction = { [weak self] location in
                guard let self else { return }
                self.updateVariantSelection(
                    at: self.view.convert(location, from: self.touchRouter),
                    emitFeedback: true
                )
            }
            key.longPressEndedAction = { [weak self] location in
                guard let self else { return }
                self.endVariantSelection(at: self.view.convert(location, from: self.touchRouter))
            }
            key.longPressCancelledAction = { [weak self] in
                self?.dismissVariantPopup()
            }
        }
        updateCharacterKey(key, character: character)
        return key
    }

    private func updateCharacterKeys() {
        characterKeys.forEach { updateCharacterKey($0.button, character: $0.character) }
    }

    private func updateCharacterKey(_ key: KeyboardButton, character: String) {
        let displayed = shifted ? character.uppercased() : character
        if page == .letters {
            key.setNativeLetterStyle(shifted: shifted)
        } else {
            key.setNativeSymbolStyle()
        }
        key.setTitle(displayed, for: .normal)
        key.accessibilityLabel = displayed
        let alternates = variants(for: character)
        key.accessibilityHint = alternates.isEmpty
            ? nil
            : "Удерживайте для \(alternates.joined(separator: ", "))"
    }

    private func variants(for character: String) -> [String] {
        switch character {
        case "е": return [shifted ? "Ё" : "ё"]
        case "о": return [shifted ? "Ө" : "ө"]
        case "у": return [shifted ? "Ү" : "ү"]
        case "ь": return [shifted ? "Ъ" : "ъ"]
        case "0": return ["°"]
        case "-": return ["–", "—", "•"]
        case "/": return ["\\"]
        case "₽": return ["$", "€", "£", "¥", "₮"]
        case "&": return ["§"]
        case "\"": return ["«", "»", "„", "“", "”"]
        case ".": return ["…"]
        case "?": return ["¿"]
        case "!": return ["¡"]
        case "'": return ["’", "‘", "`"]
        case "#": return ["№"]
        case "%": return ["‰"]
        case "=": return ["≠", "≈"]
        default: return []
        }
    }

    private func resetShiftIfNeeded() {
        guard shifted else { return }
        shifted = false
        updateCharacterKeys()
    }

    private func beginVariantSelection(
        character: String,
        from key: KeyboardButton,
        at location: CGPoint
    ) {
        let displayed = shifted ? character.uppercased() : character
        let alternates = variants(for: character)
        guard !alternates.isEmpty else { return }
        showVariants([displayed] + alternates, from: key)
        playVariantPresentationFeedback(at: location)
        variantSelectionFeedback?.prepare()
    }

    private func endVariantSelection(at location: CGPoint) {
        updateVariantSelection(at: location, emitFeedback: true)
        if let value = variantPopup?.selectedValue {
            insert(value)
            resetShiftIfNeeded()
        }
        dismissVariantPopup()
    }

    private func showVariants(_ variants: [String], from key: UIView) {
        dismissVariantPopup()

        let keyFrame = key.convert(key.bounds, to: view)
        let optionWidth = max(42, keyFrame.width)
        let size = VariantPopup.preferredSize(optionCount: variants.count, optionWidth: optionWidth)
        let opensLeft = keyFrame.midX > view.bounds.midX
        let orderedVariants = opensLeft ? Array(variants.reversed()) : variants
        let baseIndex = opensLeft ? orderedVariants.count - 1 : 0
        let desiredX = keyFrame.midX
            - VariantPopup.horizontalPadding
            - (CGFloat(baseIndex) + 0.5) * optionWidth
        let x = min(max(4, desiredX), view.bounds.width - size.width - 4)
        let y = max(2, keyFrame.minY - size.height - 2)
        let popup = VariantPopup(
            values: orderedVariants,
            selectedIndex: baseIndex,
            optionWidth: optionWidth
        )
        popup.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        popup.layer.zPosition = 10
        view.addSubview(popup)
        view.bringSubviewToFront(popup)
        variantPopup = popup
    }

    private func updateVariantSelection(at location: CGPoint, emitFeedback: Bool) {
        guard let popup = variantPopup else { return }
        let localLocation = view.convert(location, to: popup)
        guard popup.selectValue(at: localLocation) else { return }
        if emitFeedback, popup.selectedValue != nil {
            if #available(iOS 17.5, *) {
                variantSelectionFeedback?.selectionChanged(at: location)
            } else {
                variantSelectionFeedback?.selectionChanged()
            }
            variantSelectionFeedback?.prepare()
        }
    }

    private func configureVariantFeedback(for feedbackView: UIView) {
        if #available(iOS 17.5, *) {
            variantPresentationFeedback = UIImpactFeedbackGenerator(style: .rigid, view: feedbackView)
            variantSelectionFeedback = UISelectionFeedbackGenerator(view: feedbackView)
        } else {
            variantPresentationFeedback = UIImpactFeedbackGenerator(style: .rigid)
            variantSelectionFeedback = UISelectionFeedbackGenerator()
        }
    }

    private func prepareVariantFeedback() {
        guard hasFullAccess else { return }
        if variantPresentationFeedback == nil, let container = layoutContainer {
            configureVariantFeedback(for: container)
        }
        variantPresentationFeedback?.prepare()
        variantSelectionFeedback?.prepare()
    }

    private func playVariantPresentationFeedback(at location: CGPoint) {
        if #available(iOS 17.5, *) {
            variantPresentationFeedback?.impactOccurred(intensity: 0.85, at: location)
        } else {
            variantPresentationFeedback?.impactOccurred(intensity: 0.85)
        }
    }

    private func prepareCursorFeedback() {
        guard hasFullAccess else { return }
        if cursorActivationFeedback == nil {
            if #available(iOS 17.5, *), let container = layoutContainer {
                cursorActivationFeedback = UIImpactFeedbackGenerator(style: .light, view: container)
                cursorSelectionFeedback = UISelectionFeedbackGenerator(view: container)
            } else {
                cursorActivationFeedback = UIImpactFeedbackGenerator(style: .light)
                cursorSelectionFeedback = UISelectionFeedbackGenerator()
            }
        }
        cursorActivationFeedback?.prepare()
        cursorSelectionFeedback?.prepare()
    }

    private func playCursorActivationFeedback() {
        lastCursorFeedbackTime = 0
        guard hasFullAccess else { return }
        prepareCursorFeedback()
        cursorActivationFeedback?.impactOccurred(intensity: 0.7)
    }

    private func playCursorMovementFeedback() {
        guard hasFullAccess else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Coalesced touch samples and fast scrubs can request many cursor steps.
        // Give one light selection tick per update, at most twenty times a second.
        guard now - lastCursorFeedbackTime >= 0.05 else { return }
        lastCursorFeedbackTime = now
        cursorSelectionFeedback?.selectionChanged()
        cursorSelectionFeedback?.prepare()
    }

    private func dismissVariantPopup() {
        variantPopup?.removeFromSuperview()
        variantPopup = nil
    }

    private func makeRow() -> UIView {
        let row = UIView()
        keyboardRows.append(row)
        return row
    }

    private func updateLayoutMetrics(force: Bool = false) {
        let containerWidth = layoutContainer?.bounds.width ?? view.bounds.width
        let width = containerWidth > 0 ? containerWidth : 320
        let metrics = KeyboardMetrics(width: width, traits: traitCollection)
        // Width can change without changing portrait spacing or height.
        guard force || metrics != appliedMetrics || appliedLayoutWidth != width else { return }
        touchRouter.cancelAllTouches()
        appliedMetrics = metrics
        appliedLayoutWidth = width
        keyboardHeightConstraint.constant = metrics.keyboardHeight

        // The keyboard has four fixed rows; direct frames avoid creating and solving
        // a stack-view constraint graph every time the extension opens or changes page.
        let rowWidth = width - 2 * metrics.horizontalInset
        let rowHeight = (metrics.keyboardHeight - metrics.topInset - metrics.bottomInset
            - 3 * metrics.rowSpacing) / 4
        for (rowIndex, row) in keyboardRows.enumerated() {
            row.frame = CGRect(x: metrics.horizontalInset,
                               y: metrics.topInset + CGFloat(rowIndex) * (rowHeight + metrics.rowSpacing),
                               width: rowWidth, height: rowHeight)
            let keys = row.subviews
            let availableWidth = rowWidth - CGFloat(keys.count - 1) * metrics.keySpacing
            var x: CGFloat = 0
            for (index, key) in keys.enumerated() {
                let keyWidth: CGFloat
                if rowIndex == 3 {
                    // Utility keys (123, optional globe), then space, then return.
                    let utilityCount = keys.count - 2
                    if index < utilityCount {
                        keyWidth = metrics.bottomUtilityKeyWidth
                    } else if index == keys.count - 1 {
                        keyWidth = metrics.bottomSideKeyWidth
                    } else {
                        keyWidth = availableWidth - CGFloat(utilityCount) * metrics.bottomUtilityKeyWidth
                            - metrics.bottomSideKeyWidth
                    }
                } else {
                    keyWidth = availableWidth / CGFloat(keys.count)
                }
                key.frame = CGRect(x: x, y: 0, width: keyWidth, height: rowHeight)
                x += keyWidth + metrics.keySpacing
            }
        }
    }

    private static let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)

    private func makeIconKey(
        _ systemName: String,
        accessibilityLabel: String,
        action: (() -> Void)? = nil
    ) -> KeyboardButton {
        let key = KeyboardButton()
        key.setPreferredSymbolConfiguration(Self.symbolConfiguration, forImageIn: .normal)
        key.setImage(UIImage(systemName: systemName), for: .normal)
        key.accessibilityLabel = accessibilityLabel
        key.tapAction = action
        return key
    }

    private func makeKey(title: String, action: (() -> Void)?) -> KeyboardButton {
        let key = KeyboardButton()
        key.setTitle(title, for: .normal)
        key.tapAction = action
        return key
    }

    private func insert(_ text: String) {
        let identifier = currentDocumentIdentifier
        if symbolPageDocumentIdentifier != identifier {
            symbolPageReturn.reset()
            symbolPageDocumentIdentifier = identifier
        }
        let shouldReturn: Bool
        if page == .letters {
            shouldReturn = false
        } else {
            // Numeric fields prefer their symbols page. Other field types can
            // return to letters after a completed symbol entry.
            let prefersSymbols: Bool
            switch textDocumentProxy.keyboardType ?? .default {
            case .numbersAndPunctuation, .numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad:
                prefersSymbols = true
            default:
                prefersSymbols = false
            }
            shouldReturn = symbolPageReturn.didInsert(text, prefersSymbols: prefersSymbols)
        }
        textDocumentProxy.insertText(text)
        if shouldReturn {
            page = .letters
            shifted = false
            symbolPageReturn.reset()
            rebuildKeyboard()
        }
    }

}

private struct KeyboardMetrics: Equatable {
    let keyboardHeight: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat
    let horizontalInset: CGFloat
    let rowSpacing: CGFloat
    let keySpacing: CGFloat
    let bottomSideKeyWidth: CGFloat
    let bottomUtilityKeyWidth: CGFloat

    init(width: CGFloat, traits: UITraitCollection) {
        let isCompact = traits.verticalSizeClass == .compact || width >= 560

        if isCompact {
            // Preserve the existing key area while adding clearance below it.
            topInset = 2
            bottomInset = 8
            keyboardHeight = 159 + topInset + bottomInset
            rowSpacing = 5
            keySpacing = Self.clamp(width * 0.007, minimum: 3, maximum: 5)
            horizontalInset = keySpacing
            bottomSideKeyWidth = (width - 2 * horizontalInset) * 0.18
            bottomUtilityKeyWidth = Self.clamp(width * 0.08, minimum: 42, maximum: 60)
            return
        }

        // Four native 43-pt rows separated by three 11-pt gaps.
        topInset = 7
        bottomInset = 4
        keyboardHeight = 4 * 43 + 3 * 11 + topInset + bottomInset
        rowSpacing = 11
        keySpacing = 6
        horizontalInset = 20 / 3
        bottomSideKeyWidth = (width - 2 * horizontalInset) * 0.24
        bottomUtilityKeyWidth = 42
    }

    private static func clamp(_ value: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
        min(max(value, minimum), maximum)
    }
}

// Touch routing is handled by KeyboardTouchRouterView. Keep keys to a control
// plus the label or image they actually display, without UIButton's content layout.
private final class KeyboardButton: UIControl {
    private var storedTitleLabel: UILabel?
    private var storedImageView: UIImageView?
    private var symbolConfiguration: UIImage.SymbolConfiguration?
    private var keyTitle: String?

    private var titleLabel: UILabel? {
        if storedTitleLabel == nil {
            let label = UILabel()
            label.textAlignment = .center
            label.textColor = .label
            label.isAccessibilityElement = false
            addSubview(label)
            storedTitleLabel = label
        }
        return storedTitleLabel
    }

    func setTitle(_ title: String?, for state: UIControl.State) {
        keyTitle = title
        if let title, !title.isEmpty { titleLabel?.text = title }
        else { storedTitleLabel?.text = title }
        setNeedsLayout()
    }

    func title(for state: UIControl.State) -> String? { keyTitle }

    func setPreferredSymbolConfiguration(_ configuration: UIImage.SymbolConfiguration, forImageIn state: UIControl.State) {
        symbolConfiguration = configuration
    }

    func setImage(_ image: UIImage?, for state: UIControl.State) {
        if storedImageView == nil, image != nil {
            let imageView = UIImageView()
            imageView.isAccessibilityElement = false
            addSubview(imageView)
            storedImageView = imageView
        }
        storedImageView?.image = (symbolConfiguration.flatMap { image?.applyingSymbolConfiguration($0) } ?? image)?.withRenderingMode(.alwaysTemplate)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let label = storedTitleLabel {
            let size = label.sizeThatFits(bounds.size)
            let width = min(size.width, bounds.width)
            label.frame = CGRect(x: (bounds.width - width) / 2 + titleHorizontalOffset,
                                 y: (bounds.height - size.height) / 2 + titleVerticalOffset,
                                 width: width, height: size.height)
        }
        if let imageView = storedImageView, let image = imageView.image {
            imageView.frame = CGRect(x: (bounds.width - image.size.width) / 2,
                                     y: (bounds.height - image.size.height) / 2,
                                     width: image.size.width, height: image.size.height)
        }
    }

    override func accessibilityActivate() -> Bool {
        sendActions(for: .touchDown)
        sendActions(for: .touchUpInside)
        return true
    }

    var tapAction: (() -> Void)?
    var pressBeganAction: (() -> Void)?
    var pressEndedAction: (() -> Void)?
    var longPressBeganAction: ((CGPoint) -> Void)?
    var longPressMovedAction: ((CGPoint) -> Void)?
    var longPressEndedAction: ((CGPoint) -> Void)?
    var longPressCancelledAction: (() -> Void)?
    var isRoutableCharacter = false
    var isCursorKey = false

    private var routedHighlightCount = 0
    private var titleHorizontalOffset: CGFloat = 0
    private var titleVerticalOffset: CGFloat = 0

    init() {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
        layer.cornerRadius = 6
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 0
        layer.shadowOffset = CGSize(width: 0, height: 1)
        applyAppearance()
        addTarget(self, action: #selector(pressed), for: .touchDown)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        addTarget(
            self,
            action: #selector(pressEnded),
            for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
        )

    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            if isHighlighted {
                layer.removeAllAnimations()
                applyAppearance()
            } else {
                UIView.animate(
                    withDuration: 0.08,
                    delay: 0,
                    options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]
                ) { [weak self] in
                    self?.applyAppearance()
                }
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyAppearance()
    }

    func setNativeLetterStyle(shifted: Bool) {
        let fontSize: CGFloat = shifted ? 22 : 25
        // Native keyboard legends sit slightly above the button's geometric
        // center. Lowercase glyphs need the larger optical correction.
        let verticalOffset: CGFloat = shifted ? -2 : -8 / 3
        setTextStyle(fontSize: fontSize, verticalOffset: verticalOffset)
    }

    func setNativeSymbolStyle() {
        setTextStyle(fontSize: 21, verticalOffset: -2)
    }

    func setNativeUtilityTextStyle() {
        setTextStyle(fontSize: 18, verticalOffset: -1, horizontalOffset: 0.75)
    }

    private func setTextStyle(
        fontSize: CGFloat,
        verticalOffset: CGFloat,
        horizontalOffset: CGFloat = 0.25
    ) {
        titleLabel?.font = .systemFont(ofSize: fontSize, weight: .regular)
        titleLabel?.adjustsFontSizeToFitWidth = true
        titleLabel?.minimumScaleFactor = 0.72
        titleHorizontalOffset = horizontalOffset
        titleVerticalOffset = verticalOffset
        setNeedsLayout()
    }

    func setCursorMode(_ enabled: Bool) {
        // Leave the key surfaces and hit regions intact; hide only the legends.
        storedTitleLabel?.alpha = enabled ? 0 : 1
        storedImageView?.alpha = enabled ? 0 : 1
        isAccessibilityElement = !enabled
    }

    func beginRoutedHighlight() {
        routedHighlightCount += 1
        isHighlighted = true
    }

    func endRoutedHighlight() {
        routedHighlightCount = max(0, routedHighlightCount - 1)
        isHighlighted = routedHighlightCount > 0
    }

    private static let normalColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.34, alpha: 0.82) : .white
    }
    private static let pressedColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.52, alpha: 0.96)
            : UIColor(white: 0.72, alpha: 0.96)
    }

    private func applyAppearance() {
        backgroundColor = isHighlighted ? Self.pressedColor : Self.normalColor
        storedTitleLabel?.textColor = .label
        tintColor = .label
    }

    @objc private func tapped() {
        tapAction?()
    }

    @objc private func pressed() {
        pressBeganAction?()
    }

    @objc private func pressEnded() {
        pressEndedAction?()
    }

}

// Native gain operates on per-sample translation, not velocity. The 8-point
// character spacing is our extension's tuning: the proxy exposes no editor geometry.
private struct SpaceCursorMotion {
    static let holdDuration: TimeInterval = 0.375
    static let allowableMovement: CGFloat = 16
    static let regrabDuration: TimeInterval = 0.5
    static let pointsPerCharacter: CGFloat = 8

    private struct Sample {
        let point: CGPoint
        let time: TimeInterval
    }
    private var previous: CGPoint
    private var remainder: CGFloat = 0
    private var history: [Sample]

    init(origin: CGPoint, time: TimeInterval) {
        previous = origin
        history = [Sample(point: origin, time: time)]
    }

    mutating func move(to point: CGPoint, time: TimeInterval) -> Int {
        let dx = point.x - previous.x
        let dy = point.y - previous.y
        let distance = hypot(dx, dy)
        let gain: CGFloat
        if distance <= 2 { gain = 0.04 * distance * distance }
        else if distance <= 5 { gain = 0.16 * distance - 0.16 }
        else { gain = sqrt(0.2048 * distance - 0.6144) }
        previous = point
        record(point, time: time)
        return consume(dx * (1 + gain))
    }

    mutating func finish(at point: CGPoint, time: TimeInterval) -> (offset: Int, careful: Bool) {
        record(point, time: time)
        let careful = isCareful(at: time)
        // No host caret position is available to safely rewind earlier proxy calls.
        // Stabilize a careful lift by keeping the last delivered position instead.
        let offset = careful ? 0 : consume(point.x - previous.x)
        return (offset, careful)
    }

    static func documentOffset(for steps: Int, context: String?) -> Int {
        // UIKit's proxy uses UTF-16 offsets. Count whole graphemes in the available
        // context so a step never deliberately lands inside an emoji or accent.
        // Hosts may withhold context; in that case only the proxy's raw units exist.
        guard let context else { return steps }
        if steps < 0 { return -context.suffix(-steps).utf16.count }
        return context.prefix(steps).utf16.count
    }

    private mutating func consume(_ distance: CGFloat) -> Int {
        remainder += distance
        let offset = Int(remainder / Self.pointsPerCharacter)
        remainder -= CGFloat(offset) * Self.pointsPerCharacter
        return offset
    }

    private mutating func record(_ point: CGPoint, time: TimeInterval) {
        history.append(Sample(point: point, time: time))
        // Keep one sample before the window, including across a stationary pause.
        while history.count > 2 && history[1].time <= time - 0.2 { history.removeFirst() }
    }

    private func isCareful(at time: TimeInterval) -> Bool {
        guard let first = history.first, first.time <= time - 0.2 else { return false }
        var distance: CGFloat = 0
        for index in 1..<history.count {
            let a = history[index - 1]
            let b = history[index]
            let segment = hypot(b.point.x - a.point.x, b.point.y - a.point.y)
            // Only the part of a segment inside the last 0.2 seconds contributes.
            let fraction = b.time > a.time ? min(1, max(0, (b.time - (time - 0.2)) / (b.time - a.time))) : 1
            distance += segment * fraction
        }
        return distance < 15
    }
}

private final class KeyboardTouchRouterView: UIView {
    private enum TrackingMode {
        case character
        case control
    }

    private final class ActiveTouch {
        let mode: TrackingMode
        let initialKey: KeyboardButton
        var currentKey: KeyboardButton?
        var latestLocation: CGPoint
        var longPressOrigin: CGPoint
        var longPressTimer: Timer?
        var isShowingVariants = false
        var isHighlighted = true
        var controlPressIsActive = false
        var isMovingCursor = false

        init(mode: TrackingMode, key: KeyboardButton, location: CGPoint) {
            self.mode = mode
            initialKey = key
            currentKey = key
            latestLocation = location
            longPressOrigin = location
        }
    }

    var buttons: [KeyboardButton] = []
    var cursorModeChanged: ((Bool) -> Void)?
    var cursorBegan: (() -> Void)?
    var moveCursor: ((Int) -> Void)?

    private weak var cursorTouch: UITouch?
    private var cursorMotion: SpaceCursorMotion?
    private var continuationTimer: Timer?
    private var continuationDeadline: TimeInterval?
    private var cursorModeEnabled = false

    private func setCursorMode(_ enabled: Bool) {
        guard cursorModeEnabled != enabled else { return }
        cursorModeEnabled = enabled
        cursorModeChanged?(enabled)
    }

    private func endCursorMode() {
        continuationTimer?.invalidate()
        continuationTimer = nil
        continuationDeadline = nil
        cursorMotion = nil
        cursorTouch = nil
        setCursorMode(false)
    }

    private static let longPressDuration: TimeInterval = 0.42
    private static let longPressMovement: CGFloat = 22
    private var activeTouches: [UITouch: ActiveTouch] = [:]
    private weak var variantTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // A fully transparent hosted-extension view does not contribute a remote
        // hit-test region in the empty space between its opaque button siblings.
        // Keep a visually imperceptible fill so those gaps still receive touches.
        backgroundColor = UIColor(white: 0, alpha: 0.001)
        isOpaque = false
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01, self.point(inside: point, with: event) else {
            return nil
        }
        return self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        for touch in touches {
            beginTouch(touch, at: touch.location(in: self), time: touch.timestamp)
        }
    }

    private func beginTouch(_ touch: UITouch, at location: CGPoint, time: TimeInterval) {
        // Extra fingers cannot type or begin another gesture while scrubbing.
        guard cursorTouch == nil, let key = nearestButton(at: location) else { return }
        let canRegrab = key.isCursorKey && continuationDeadline.map { time < $0 } == true
        if !canRegrab { endCursorMode() }
        let mode: TrackingMode = key.isRoutableCharacter ? .character : .control
        let active = ActiveTouch(mode: mode, key: key, location: location)
        activeTouches[touch] = active
        key.beginRoutedHighlight()
        key.pressBeganAction?()
        if mode == .control {
            active.controlPressIsActive = true
            if key.isCursorKey {
                if canRegrab {
                    activateCursor(touch, active: active, time: time)
                } else {
                    let timer = Timer(timeInterval: SpaceCursorMotion.holdDuration, repeats: false) {
                        [weak self, weak touch, weak active] _ in
                        guard let self, let touch, let active else { return }
                        self.activateCursor(touch, active: active, time: ProcessInfo.processInfo.systemUptime)
                    }
                    active.longPressTimer = timer
                    RunLoop.main.add(timer, forMode: .common)
                }
            }
        } else {
            scheduleLongPress(for: touch, active: active, key: key)
        }
    }

    private func activateCursor(_ touch: UITouch, active: ActiveTouch, time: TimeInterval) {
        guard activeTouches[touch] === active, cursorTouch == nil,
              active.initialKey.isCursorKey else { return }
        active.longPressTimer?.invalidate()
        active.longPressTimer = nil
        continuationTimer?.invalidate()
        continuationTimer = nil
        continuationDeadline = nil
        for otherTouch in Array(activeTouches.keys) where otherTouch !== touch {
            cancel(otherTouch)
        }
        endHighlightIfNeeded(active, key: active.initialKey)
        if active.controlPressIsActive {
            active.initialKey.pressEndedAction?()
            active.controlPressIsActive = false
        }
        active.isMovingCursor = true
        cursorTouch = touch
        cursorMotion = SpaceCursorMotion(origin: active.latestLocation, time: time)
        setCursorMode(true)
        // The controller may reject activation when its editor has disconnected.
        guard cursorModeEnabled, cursorTouch === touch else { return }
        cursorBegan?()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        for touch in touches {
            // Keep the same sample stream regardless of event coalescing.
            for sample in event?.coalescedTouches(for: touch) ?? [touch] {
                moveTouch(touch, to: sample.location(in: self), time: sample.timestamp)
            }
        }
    }

    private func moveTouch(_ touch: UITouch, to location: CGPoint, time: TimeInterval) {
        guard let active = activeTouches[touch] else { return }
        active.latestLocation = location
        if active.isMovingCursor {
            let offset = cursorMotion?.move(to: location, time: time) ?? 0
            if offset != 0 { moveCursor?(offset) }
            return
        }
        if active.isShowingVariants {
            active.currentKey?.longPressMovedAction?(location)
            return
        }
        switch active.mode {
        case .character:
            updateCharacterTouch(touch, active: active, at: location)
        case .control:
            if active.initialKey.isCursorKey,
               hypot(location.x - active.longPressOrigin.x, location.y - active.longPressOrigin.y)
                > SpaceCursorMotion.allowableMovement {
                active.longPressTimer?.invalidate()
                active.longPressTimer = nil
            }
            updateControlTouch(active, at: location)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        for touch in touches {
            endTouch(touch, at: touch.location(in: self), time: touch.timestamp)
        }
    }

    private func endTouch(_ touch: UITouch, at location: CGPoint, time: TimeInterval) {
        guard let active = activeTouches.removeValue(forKey: touch) else { return }
        active.longPressTimer?.invalidate()
        active.longPressTimer = nil
        if active.isMovingCursor {
            let finish = cursorMotion?.finish(at: location, time: time)
            if let offset = finish?.offset, offset != 0 { moveCursor?(offset) }
            // A document switch in moveCursor cancels the entire session.
            guard cursorModeEnabled else { return }
            cursorTouch = nil
            cursorMotion = nil
            let frame = active.initialKey.convert(active.initialKey.bounds, to: self)
            let region = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height * 1.5)
            if finish?.careful == true, region.contains(location) {
                continuationDeadline = time + SpaceCursorMotion.regrabDuration
                let timer = Timer(timeInterval: SpaceCursorMotion.regrabDuration, repeats: false) { [weak self] _ in
                    self?.endCursorMode()
                }
                continuationTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            } else {
                endCursorMode()
            }
            return
        }
        if active.isShowingVariants {
            active.currentKey?.longPressEndedAction?(location)
            if variantTouch === touch { variantTouch = nil }
            return
        }
        switch active.mode {
        case .character:
            if let key = active.currentKey {
                key.tapAction?()
                endHighlightIfNeeded(active, key: key)
            }
        case .control:
            let isInside = nearestButton(at: location) === active.initialKey
            if isInside { active.initialKey.tapAction?() }
            if active.controlPressIsActive { active.initialKey.pressEndedAction?() }
            endHighlightIfNeeded(active, key: active.initialKey)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        for touch in touches { cancel(touch) }
    }

    func cancelAllTouches() {
        for touch in Array(activeTouches.keys) { cancel(touch) }
        endCursorMode()
    }

    private func updateCharacterTouch(_ touch: UITouch, active: ActiveTouch, at location: CGPoint) {
        let nextKey = nearestButton(at: location).flatMap { key in
            key.isRoutableCharacter ? key : nil
        }

        if nextKey !== active.currentKey {
            active.longPressTimer?.invalidate()
            active.longPressTimer = nil
            if let currentKey = active.currentKey {
                endHighlightIfNeeded(active, key: currentKey)
            }
            active.currentKey = nextKey
            active.longPressOrigin = location
            if let nextKey {
                nextKey.beginRoutedHighlight()
                active.isHighlighted = true
                nextKey.pressBeganAction?()
                scheduleLongPress(for: touch, active: active, key: nextKey)
            }
            return
        }

        let movement = hypot(location.x - active.longPressOrigin.x, location.y - active.longPressOrigin.y)
        if movement > Self.longPressMovement {
            active.longPressTimer?.invalidate()
            active.longPressTimer = nil
        }
    }

    private func updateControlTouch(_ active: ActiveTouch, at location: CGPoint) {
        let isInside = nearestButton(at: location) === active.initialKey
        guard isInside != active.isHighlighted else { return }
        if isInside {
            active.initialKey.beginRoutedHighlight()
            active.isHighlighted = true
        } else {
            endHighlightIfNeeded(active, key: active.initialKey)
            if active.controlPressIsActive {
                active.initialKey.pressEndedAction?()
                active.controlPressIsActive = false
            }
        }
    }

    private func scheduleLongPress(for touch: UITouch, active: ActiveTouch, key: KeyboardButton) {
        guard key.longPressBeganAction != nil else { return }
        let timer = Timer(timeInterval: Self.longPressDuration, repeats: false) {
            [weak self, weak touch, weak active] _ in
            guard let self, let touch, let active,
                  self.variantTouch == nil,
                  let tracked = self.activeTouches[touch],
                  tracked === active,
                  tracked.currentKey === key else { return }
            tracked.longPressTimer = nil
            tracked.isShowingVariants = true
            self.variantTouch = touch
            self.endHighlightIfNeeded(tracked, key: key)
            key.longPressBeganAction?(tracked.latestLocation)
        }
        active.longPressTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancel(_ touch: UITouch) {
        guard let active = activeTouches.removeValue(forKey: touch) else { return }
        active.longPressTimer?.invalidate()
        active.longPressTimer = nil
        if active.isMovingCursor { endCursorMode() }
        if active.isShowingVariants {
            active.currentKey?.longPressCancelledAction?()
            if variantTouch === touch { variantTouch = nil }
        } else if active.mode == .control, active.controlPressIsActive {
            active.initialKey.pressEndedAction?()
        }
        if let key = active.currentKey {
            endHighlightIfNeeded(active, key: key)
        }
    }

    private func endHighlightIfNeeded(_ active: ActiveTouch, key: KeyboardButton) {
        guard active.isHighlighted else { return }
        key.endRoutedHighlight()
        active.isHighlighted = false
    }

    private func nearestButton(at location: CGPoint) -> KeyboardButton? {
        guard !buttons.isEmpty else { return nil }
        var nearest: KeyboardButton?
        var nearestDistance = CGFloat.greatestFiniteMagnitude

        for button in buttons where !button.isHidden && button.alpha > 0.01 {
            let frame = button.convert(button.bounds, to: self)
            let dx = max(frame.minX - location.x, 0, location.x - frame.maxX)
            let dy = max(frame.minY - location.y, 0, location.y - frame.maxY)
            let distance = dx * dx + dy * dy
            if distance < nearestDistance {
                nearest = button
                nearestDistance = distance
            }
        }
        return nearest
    }
}

private final class VariantPopup: UIView {
    static let horizontalPadding: CGFloat = 8

    private static let bodyHeight: CGFloat = 44
    private static let verticalContentInset: CGFloat = 2
    private static let selectionCornerRadius: CGFloat = 9

    private let values: [String]
    private let labels: [UILabel]
    private let optionWidth: CGFloat
    private let selectionView = UIView()
    private let backgroundLayer = CAShapeLayer()
    private var selectedIndex: Int?

    var selectedValue: String? {
        guard let selectedIndex, values.indices.contains(selectedIndex) else { return nil }
        return values[selectedIndex]
    }

    static func preferredSize(optionCount: Int, optionWidth: CGFloat) -> CGSize {
        CGSize(
            width: horizontalPadding * 2 + CGFloat(optionCount) * optionWidth,
            height: bodyHeight
        )
    }

    init(values: [String], selectedIndex: Int, optionWidth: CGFloat) {
        self.values = values
        self.selectedIndex = values.indices.contains(selectedIndex) ? selectedIndex : nil
        self.optionWidth = optionWidth
        self.labels = values.map { value in
            let label = UILabel()
            label.text = value
            label.font = .systemFont(ofSize: 22)
            label.textAlignment = .center
            label.textColor = .label
            label.isAccessibilityElement = true
            label.accessibilityLabel = value
            return label
        }
        super.init(frame: .zero)

        backgroundColor = .clear
        isOpaque = false
        layer.insertSublayer(backgroundLayer, at: 0)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.24
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)

        selectionView.layer.cornerRadius = Self.selectionCornerRadius
        addSubview(selectionView)
        labels.forEach(addSubview)
        applyAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bodyBounds = CGRect(x: 0, y: 0, width: bounds.width, height: Self.bodyHeight)
        let contentBounds = CGRect(
            x: Self.horizontalPadding,
            y: Self.verticalContentInset,
            width: CGFloat(labels.count) * optionWidth,
            height: Self.bodyHeight - Self.verticalContentInset * 2
        )
        if let selectedIndex {
            selectionView.frame = CGRect(
                x: contentBounds.minX + CGFloat(selectedIndex) * optionWidth,
                y: contentBounds.minY,
                width: optionWidth,
                height: contentBounds.height
            )
        }
        for (index, label) in labels.enumerated() {
            label.frame = CGRect(
                x: contentBounds.minX + CGFloat(index) * optionWidth,
                y: contentBounds.minY,
                width: optionWidth,
                height: contentBounds.height
            )
        }

        let path = UIBezierPath(roundedRect: bodyBounds, cornerRadius: 11)
        backgroundLayer.frame = bounds
        backgroundLayer.path = path.cgPath
        layer.shadowPath = path.cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyAppearance()
    }

    @discardableResult
    func selectValue(at location: CGPoint) -> Bool {
        let interactionBounds = CGRect(
            x: -18,
            y: -24,
            width: bounds.width + 36,
            height: bounds.height + 88
        )
        guard interactionBounds.contains(location) else {
            return setSelectedIndex(nil)
        }

        let contentMinX = Self.horizontalPadding
        let contentMaxX = contentMinX + CGFloat(labels.count) * optionWidth
        guard location.x >= contentMinX - optionWidth / 2,
              location.x <= contentMaxX + optionWidth / 2 else {
            return setSelectedIndex(nil)
        }
        let index = min(
            max(Int((location.x - contentMinX) / optionWidth), 0),
            labels.count - 1
        )
        return setSelectedIndex(index)
    }

    private func setSelectedIndex(_ index: Int?) -> Bool {
        guard index != selectedIndex else { return false }
        selectedIndex = index
        updateHighlight()
        setNeedsLayout()
        return true
    }

    private func updateHighlight() {
        for (index, label) in labels.enumerated() {
            label.textColor = .label
            label.font = .systemFont(ofSize: 22, weight: index == selectedIndex ? .semibold : .regular)
        }
        selectionView.isHidden = selectedIndex == nil
    }

    private func applyAppearance() {
        let popupColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.31, alpha: 0.99)
                : UIColor(white: 0.98, alpha: 0.99)
        }
        let selectionColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.47, alpha: 0.96)
                : UIColor(white: 0.82, alpha: 0.96)
        }
        backgroundLayer.fillColor = popupColor.resolvedColor(with: traitCollection).cgColor
        selectionView.backgroundColor = selectionColor
        updateHighlight()
    }
}

// Public-API approximation of native page return. Native per-key metadata is
// private; apostrophe membership is our policy, not a verified native table.
struct SymbolPageReturnPolicy {
    private(set) var hasSymbolInput = false

    mutating func reset() {
        hasSymbolInput = false
    }

    mutating func didInsert(_ text: String, prefersSymbols: Bool) -> Bool {
        guard !text.isEmpty else { return false }
        let isSeparator = text == " " || text == "\n"
        let shouldReturn = !prefersSymbols && (
            text == "'" || text == "’" || (isSeparator && hasSymbolInput)
        )
        if !isSeparator { hasSymbolInput = true }
        return shouldReturn
    }
}
