import Foundation
import SloppyClientCore
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif


#if canImport(UIKit) && !os(macOS)
struct UIKitChatComposerTextEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: TextSelection?
    @Binding var isFocused: Bool
    @Binding var measuredHeight: CGFloat

    let placeholder: String
    let fontSize: CGFloat
    let primaryColor: Color
    let placeholderColor: Color
    let commandColor: Color
    let mentionColor: Color
    let tagColor: Color
    let maximumVisibleLines: Int
    var tracksUncappedHeight = false
    let textContainerInset: EdgeInsets
    let lineFragmentPadding: CGFloat
    let cursorOffsetChanged: @MainActor (Int?) -> Void
    let moveSuggestionSelection: @MainActor (ChatComposerSuggestionSelectionDirection) -> Bool
    let applySelectedSuggestion: @MainActor () -> Bool
    let submit: @MainActor () -> Void
    let pasteItemProviders: @MainActor ([NSItemProvider]) -> Bool
    var references: [ChatComposerReference] = []
    var synchronizeReferences: (@MainActor ([ChatComposerReference]) -> Void)? = nil
    var onCommittedText: (@MainActor (String) -> Void)? = nil
    var acceptPromptSuggestion: (@MainActor () -> Bool)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ComposerUITextView {
        let textView = ComposerUITextView(frame: .zero, textContainer: nil)
        context.coordinator.textView = textView
        textView.delegate = context.coordinator
        textView.onLayout = { [weak coordinator = context.coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            coordinator.updateHeight(textView)
        }
        textView.onMoveSuggestionSelection = { [weak coordinator = context.coordinator] direction in
            coordinator?.parent.moveSuggestionSelection(direction) ?? false
        }
        textView.onApplySelectedSuggestion = { [weak coordinator = context.coordinator] in
            coordinator?.parent.applySelectedSuggestion() ?? false
        }
        textView.onAcceptPromptSuggestion = { [weak coordinator = context.coordinator] in
            coordinator?.parent.acceptPromptSuggestion?() ?? false
        }
        textView.onPasteItemProviders = { [weak coordinator = context.coordinator] providers in
            coordinator?.parent.pasteItemProviders(providers) ?? false
        }

        configure(textView, style: nativeStyle)
        textView.setStyledText(text, style: nativeStyle, references: references)
        textView.selectedRange = textView.projection.displayRange(
            ChatComposerNativeSelection.nativeRange(from: selection, in: text)
                ?? NSRange(location: text.utf16.count, length: 0)
        )
        context.coordinator.updateHeight(textView)
        return textView
    }

    func updateUIView(_ textView: ComposerUITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.isApplyingUpdate = true
        defer { coordinator.isApplyingUpdate = false }

        let style = nativeStyle
        configure(textView, style: style)

        let canReplaceText = textView.markedTextRange == nil || text.isEmpty
        if canReplaceText {
            let projection = textView.projection
            let expectedReferences = references.filter { $0.isMessageReference && $0.range(in: text) != nil }
                .sorted { ($0.location ?? 0) < ($1.location ?? 0) }
            let didReplaceText = projection.rawText != text || projection.references != expectedReferences
                || !textView.matchesStyle(style)
            if didReplaceText {
                textView.setStyledText(text, style: style, references: expectedReferences)
            }

            let rawSelection = ChatComposerNativeSelection.nativeRange(
                from: selection,
                in: text
            ) ?? (didReplaceText
                ? NSRange(location: (text as NSString).length, length: 0)
                : projection.rawRange(textView.selectedRange))
            let targetSelection = textView.projection.displayRange(rawSelection)
            if textView.selectedRange != targetSelection {
                textView.selectedRange = targetSelection
            }
        }

        coordinator.synchronizeFocus(textView)
        coordinator.updateHeight(textView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerUITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        // A draft's intrinsic width must not widen the SwiftUI editor past its visible bounds.
        let height = proposal.height ?? uiView.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)
        ).height
        return CGSize(width: width, height: height)
    }

    static func dismantleUIView(
        _ textView: ComposerUITextView,
        coordinator: Coordinator
    ) {
        textView.delegate = nil
        textView.onLayout = nil
        textView.onMoveSuggestionSelection = nil
        textView.onApplySelectedSuggestion = nil
        textView.onAcceptPromptSuggestion = nil
        textView.onPasteItemProviders = nil
    }

    private var nativeStyle: UIKitComposerTextStyle {
        UIKitComposerTextStyle(
            font: .systemFont(ofSize: fontSize),
            primaryColor: UIColor(primaryColor),
            placeholderColor: UIColor(placeholderColor),
            commandColor: UIColor(commandColor),
            mentionColor: UIColor(mentionColor),
            tagColor: UIColor(tagColor)
        )
    }

    private func configure(
        _ textView: ComposerUITextView,
        style: UIKitComposerTextStyle
    ) {
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(
            top: textContainerInset.top,
            left: textContainerInset.leading,
            bottom: textContainerInset.bottom,
            right: textContainerInset.trailing
        )
        textView.textContainer.lineFragmentPadding = lineFragmentPadding
        textView.placeholder = placeholder
        textView.placeholderLabel.textColor = style.placeholderColor
        textView.placeholderLabel.font = style.font
        textView.tintColor = .white
        // Return belongs to native text editing on mobile; sending is an explicit button action.
        textView.returnKeyType = .default
        #if !os(visionOS)
        textView.keyboardDismissMode = .interactive
        #endif
        textView.adjustsFontForContentSizeCategory = false
        textView.accessibilityLabel = placeholder
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: UIKitChatComposerTextEditor
        weak var textView: ComposerUITextView?
        var isApplyingUpdate = false
        private var pendingHeight: CGFloat?
        private var isHeightUpdateScheduled = false

        init(parent: UIKitChatComposerTextEditor) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingUpdate,
                  let textView = textView as? ComposerUITextView else { return }

            if textView.markedTextRange == nil {
                textView.applyStyle(parent.nativeStyle, force: true)
            }
            let projection = textView.projection
            let updatedText = projection.rawText
            let updatedRange = projection.rawRange(textView.selectedRange)
            parent.cursorOffsetChanged(
                ChatComposerNativeSelection.characterOffset(
                    forUTF16Location: updatedRange.location,
                    in: updatedText
                )
            )
            parent.text = updatedText
            parent.synchronizeReferences?(projection.references)
            parent.selection = ChatComposerNativeSelection.textSelection(
                from: updatedRange,
                in: updatedText
            )
            updateHeight(textView)
            if textView.markedTextRange == nil {
                parent.onCommittedText?(updatedText)
                // Restyling and resizing can invalidate UIKit's initial caret scroll.
                DispatchQueue.main.async { [weak textView] in
                    guard let textView, textView.isFirstResponder,
                          textView.isScrollEnabled, textView.markedTextRange == nil else { return }
                    textView.layoutIfNeeded()
                    textView.scrollRangeToVisible(textView.selectedRange)
                }
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingUpdate, let textView = textView as? ComposerUITextView else { return }
            let projection = textView.projection
            let updatedText = projection.rawText
            let range = projection.rawRange(textView.selectedRange)
            parent.selection = ChatComposerNativeSelection.textSelection(
                from: range,
                in: updatedText
            )
            parent.cursorOffsetChanged(
                ChatComposerNativeSelection.characterOffset(
                    forUTF16Location: range.location,
                    in: updatedText
                )
            )
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        func synchronizeFocus(_ textView: ComposerUITextView) {
            if parent.isFocused, !textView.isFirstResponder {
                if !textView.becomeFirstResponder() {
                    DispatchQueue.main.async { [weak self, weak textView] in
                        guard let self, let textView, self.parent.isFocused else { return }
                        textView.becomeFirstResponder()
                    }
                }
            } else if !parent.isFocused, textView.isFirstResponder {
                textView.resignFirstResponder()
            }
        }

        func updateHeight(_ textView: ComposerUITextView) {
            let width = textView.bounds.width
            guard width > 0 else { return }

            let style = parent.nativeStyle
            let fittingHeight = textView.sizeThatFits(
                CGSize(width: width, height: .greatestFiniteMagnitude)
            ).height
            let verticalInsets = textView.textContainerInset.top
                + textView.textContainerInset.bottom
            let minimumHeight = ceil(style.font.lineHeight + verticalInsets)
            let maximumHeight = ceil(
                style.font.lineHeight * CGFloat(parent.maximumVisibleLines)
                    + verticalInsets
            )
            let clampedHeight = min(max(fittingHeight, minimumHeight), maximumHeight)
            let viewportHeight = textView.bounds.height
            let visibleHeight = viewportHeight > 0
                ? (parent.tracksUncappedHeight ? viewportHeight : min(maximumHeight, viewportHeight))
                : maximumHeight
            let shouldScroll = fittingHeight > visibleHeight + 0.5
            if textView.isScrollEnabled != shouldScroll {
                textView.isScrollEnabled = shouldScroll
                textView.showsVerticalScrollIndicator = shouldScroll
            }
            scheduleHeightUpdate(parent.tracksUncappedHeight ? max(fittingHeight, minimumHeight) : clampedHeight)
        }

        private func scheduleHeightUpdate(_ height: CGFloat) {
            pendingHeight = height
            guard !isHeightUpdateScheduled else { return }
            isHeightUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isHeightUpdateScheduled = false
                guard let height = self.pendingHeight else { return }
                self.pendingHeight = nil
                if abs(self.parent.measuredHeight - height) > 0.5 {
                    self.parent.measuredHeight = height
                }
            }
        }
    }
}

struct UIKitComposerTextStyle: Equatable {
    let font: UIFont
    let primaryColor: UIColor
    let placeholderColor: UIColor
    let commandColor: UIColor
    let mentionColor: UIColor
    let tagColor: UIColor

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.font.isEqual(rhs.font)
            && lhs.primaryColor.isEqual(rhs.primaryColor)
            && lhs.placeholderColor.isEqual(rhs.placeholderColor)
            && lhs.commandColor.isEqual(rhs.commandColor)
            && lhs.mentionColor.isEqual(rhs.mentionColor)
            && lhs.tagColor.isEqual(rhs.tagColor)
    }

    var baseAttributes: [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: primaryColor,
        ]
    }
}

@MainActor
final class ComposerUITextView: UITextView {
    static func pasteboardContainsAttachment(_ pasteboard: UIPasteboard) -> Bool {
        pasteboard.itemProviders.contains {
            ChatComposerPasteboard.containsAttachmentType($0.registeredTypeIdentifiers)
        }
    }

    static func shouldEnableAttachmentPaste(
        action: Selector?,
        pasteboard: UIPasteboard
    ) -> Bool {
        action == #selector(paste(_:)) && pasteboardContainsAttachment(pasteboard)
    }

    let placeholderLabel = UILabel()
    var placeholder: String? {
        didSet {
            placeholderLabel.text = placeholder
            updatePlaceholderVisibility()
        }
    }
    var onLayout: (@MainActor () -> Void)?
    var onMoveSuggestionSelection: (@MainActor (ChatComposerSuggestionSelectionDirection) -> Bool)?
    var onApplySelectedSuggestion: (@MainActor () -> Bool)?
    var onAcceptPromptSuggestion: (@MainActor () -> Bool)?
    var onPasteItemProviders: (@MainActor ([NSItemProvider]) -> Bool)?

    private var appliedStyle: UIKitComposerTextStyle?
    private var placeholderTopConstraint: NSLayoutConstraint?
    private var placeholderLeadingConstraint: NSLayoutConstraint?
    private var placeholderTrailingConstraint: NSLayoutConstraint?
    private var previousLayoutSize: CGSize = .zero
    private var previousContentSize: CGSize = .zero

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    override var textContainerInset: UIEdgeInsets {
        didSet {
            updatePlaceholderConstraints()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if previousLayoutSize != bounds.size || previousContentSize != contentSize {
            previousLayoutSize = bounds.size
            previousContentSize = contentSize
            onLayout?()
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.count == 1,
              let key = presses.first?.key else {
            super.pressesBegan(presses, with: event)
            return
        }

        switch key.charactersIgnoringModifiers {
        case "\t" where text.isEmpty && markedTextRange == nil
            && key.modifierFlags.intersection([.shift, .control, .alternate, .command]).isEmpty:
            if onAcceptPromptSuggestion?() == true { return }
        case UIKeyCommand.inputUpArrow:
            if onMoveSuggestionSelection?(.previous) == true { return }
        case UIKeyCommand.inputDownArrow:
            if onMoveSuggestionSelection?(.next) == true { return }
        default:
            break
        }

        super.pressesBegan(presses, with: event)
    }

    override func paste(_ sender: Any?) {
        let attachmentProviders = UIPasteboard.general.itemProviders.filter {
            ChatComposerPasteboard.containsAttachmentType($0.registeredTypeIdentifiers)
        }
        if !attachmentProviders.isEmpty,
           onPasteItemProviders?(attachmentProviders) == true {
            return
        }
        super.paste(sender)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if Self.shouldEnableAttachmentPaste(action: action, pasteboard: .general) {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    var projection: ComposerReferenceProjection { ComposerReferenceProjection(textStorage) }

    func matchesStyle(_ style: UIKitComposerTextStyle) -> Bool { appliedStyle == style }

    func setStyledText(_ text: String, style: UIKitComposerTextStyle, references: [ChatComposerReference] = []) {
        let rawSelection = projection.rawRange(selectedRange)
        let result = NSMutableAttributedString(string: text, attributes: style.baseAttributes)
        let spans = references.compactMap { reference -> (NSRange, ChatComposerReference)? in
            guard reference.isMessageReference, let span = reference.range(in: text) else { return nil }
            return (NSRange(span, in: text), reference)
        }
        var upperBound = text.utf16.count
        for (range, reference) in spans.sorted(by: { $0.0.location > $1.0.location }) {
            guard NSMaxRange(range) <= upperBound else { continue }
            result.replaceCharacters(in: range, with: NSAttributedString(attachment: ComposerReferenceAttachment(reference: reference, style: style)))
            upperBound = range.location
        }
        attributedText = result
        applyStyle(style, force: true)
        selectedRange = projection.displayRange(clamped(rawSelection, for: text))
        updatePlaceholderVisibility()
    }

    func applyStyle(_ style: UIKitComposerTextStyle, force: Bool = false) {
        guard force || appliedStyle != style else { return }
        let selectedRange = selectedRange
        let text = self.text ?? ""
        textStorage.beginEditing()
        let snapshot = NSAttributedString(attributedString: textStorage)
        snapshot.enumerateAttribute(.attachment, in: NSRange(location: 0, length: snapshot.length)) { attachment, range, _ in
            var attributes = style.baseAttributes
            attributes[.attachment] = attachment
            textStorage.setAttributes(attributes, range: range)
        }
        applyTokenColors(to: textStorage, text: text, style: style)
        textStorage.endEditing()
        appliedStyle = style
        typingAttributes = style.baseAttributes
        self.selectedRange = clamped(selectedRange, for: text)
        updatePlaceholderVisibility()
    }

    private func setUp() {
        backgroundColor = .clear
        isScrollEnabled = false
        showsVerticalScrollIndicator = false
        alwaysBounceVertical = false
        textContainer.widthTracksTextView = true
        textContainer.lineBreakMode = .byWordWrapping
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textAlignment = .natural

        placeholderLabel.numberOfLines = 1
        placeholderLabel.backgroundColor = .clear
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.isUserInteractionEnabled = false
        addSubview(placeholderLabel)

        placeholderTopConstraint = placeholderLabel.topAnchor.constraint(
            equalTo: topAnchor,
            constant: textContainerInset.top
        )
        placeholderLeadingConstraint = placeholderLabel.leadingAnchor.constraint(
            equalTo: leadingAnchor,
            constant: textContainerInset.left + textContainer.lineFragmentPadding
        )
        placeholderTrailingConstraint = placeholderLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: trailingAnchor,
            constant: -(textContainerInset.right + textContainer.lineFragmentPadding)
        )
        NSLayoutConstraint.activate([
            placeholderTopConstraint,
            placeholderLeadingConstraint,
            placeholderTrailingConstraint,
        ].compactMap { $0 })
    }

    private func updatePlaceholderConstraints() {
        placeholderTopConstraint?.constant = textContainerInset.top
        placeholderLeadingConstraint?.constant = textContainerInset.left
            + textContainer.lineFragmentPadding
        placeholderTrailingConstraint?.constant = -(
            textContainerInset.right + textContainer.lineFragmentPadding
        )
    }

    private func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty
    }

    private func applyTokenColors(
        to result: NSMutableAttributedString,
        text: String,
        style: UIKitComposerTextStyle
    ) {
        for token in ChatComposerToken.parseAll(in: text) {
            let color: UIColor = switch token.kind {
            case .command: style.commandColor
            case .mention, .machine: style.mentionColor
            case .tag: style.tagColor
            }
            result.addAttribute(
                .foregroundColor,
                value: color,
                range: NSRange(token.range, in: text)
            )
        }
    }

    private func clamped(_ range: NSRange, for text: String) -> NSRange {
        let length = (text as NSString).length
        let location = min(max(range.location, 0), length)
        return NSRange(
            location: location,
            length: min(max(range.length, 0), length - location)
        )
    }
}
#endif
