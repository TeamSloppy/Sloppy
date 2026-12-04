#if os(macOS)
import SwiftUI
import SloppyClientUI

struct ChatQuoteAnnotationEditor: View {
    let quote: ChatComposerQuote
    let update: (String) -> Void
    let done: () -> Void
    @State private var comment: String
    @FocusState private var isFocused: Bool

    init(quote: ChatComposerQuote, update: @escaping (String) -> Void, done: @escaping () -> Void) {
        self.quote = quote
        self.update = update
        self.done = done
        _comment = State(initialValue: quote.comment)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Annotation", systemImage: "quote.opening").font(.caption.weight(.semibold))
                Spacer()
                Button("Done", action: done).keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("chat.annotation.done")
            }
            Text(quote.text).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            Divider()
            TextField("Add a comment…", text: $comment, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(3, reservesSpace: true)
                .focused($isFocused)
                .accessibilityLabel("Annotation comment")
                .accessibilityIdentifier("chat.annotation.comment")
                .onChange(of: comment) { _, value in update(value) }
        }
        .padding(14)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            isFocused = true
        }
        .onExitCommand(perform: done)
    }
}

import AppKit
import Textual

@MainActor
final class ChatQuoteAnnotationPresenter: NSObject, NSPopoverDelegate {
    var anchors: [UUID: TextSelectionContext] = [:]
    private(set) var popover: NSPopover?
    private var onClose: (() -> Void)?

    @discardableResult
    func present(quote: ChatComposerQuote, context: TextSelectionContext,
                 update: @escaping (String) -> Void, finish: @escaping () -> Void) -> Bool {
        close()
        guard self.popover == nil else { return false }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        let scheme: ColorScheme = context.sourceView?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        let controller = NSHostingController(rootView:
            ChatQuoteAnnotationEditor(quote: quote, update: update, done: { [weak self] in self?.close() })
                .preferredColorScheme(scheme))
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        self.popover = popover
        onClose = finish
        guard context.show(popover) else {
            self.popover = nil
            onClose = nil
            return false
        }
        return true
    }

    func close() { popover?.performClose(nil) }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        let finish = onClose
        onClose = nil
        popover = nil
        finish?()
    }
}

extension ChatScreenViewModel {
    func addAnchoredQuoteToComposer(_ context: TextSelectionContext, messageID: String, segmentIndex: Int) {
        quoteAnnotationPresenter.close()
        let quote = ChatComposerQuote(text: context.text, source: .init(
            messageID: messageID, segmentIndex: segmentIndex, location: context.location))
        if activeComposerDraftKey == nil { pendingComposerQuotes.append(quote) }
        composerQuotes.append(quote)
        saveActiveComposerDraft()
        editAnchoredComposerQuote(id: quote.id, context: context)
    }

    func editAnchoredComposerQuote(id: UUID, context: TextSelectionContext) {
        quoteAnnotationPresenter.anchors[id] = context
        if !editComposerQuote(id: id) { composerQuoteFallbackID = id }
    }

    @discardableResult
    func editComposerQuote(id: UUID) -> Bool {
        composerQuoteFallbackID = nil
        quoteAnnotationPresenter.close()
        guard let quote = composerQuotes.first(where: { $0.id == id }) else { return false }
        editingComposerQuoteID = id
        guard let context = quoteAnnotationPresenter.anchors[id] else { return false }
        return quoteAnnotationPresenter.present(quote: quote, context: context,
            update: { [weak self] in self?.updateComposerQuote(id: id, comment: $0) },
            finish: { [weak self] in self?.finishComposerQuoteEditing(id: id) })
    }
}
#endif
