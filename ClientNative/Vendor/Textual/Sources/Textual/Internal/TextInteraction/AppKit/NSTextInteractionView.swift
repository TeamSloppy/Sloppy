#if TEXTUAL_ENABLE_TEXT_SELECTION && canImport(AppKit) && !targetEnvironment(macCatalyst)
  import SwiftUI

  // MARK: - Overview
  //
  // `NSTextInteractionView` implements selection and link interaction on macOS.
  //
  // The view sits in an overlay above one or more rendered `Text` fragments. It uses
  // `TextSelectionModel` for hit testing and range manipulation, and it respects `exclusionRects`
  // so embedded scrollable regions continue to receive input events. Link taps are forwarded to
  // `openURL`.

  final class NSTextInteractionView: NSView {
    var model: TextSelectionModel
    var exclusionRects: [CGRect]
    var openURL: OpenURLAction
    var commandLinkAction: (@MainActor @Sendable (URL) -> Bool)?
    var selectionActions: [TextSelectionAction]
    var annotationScope = "root"
    var annotations: [TextAnnotation] = [] {
      didSet {
        needsDisplay = true
        for annotation in annotations {
          if let context = annotationContext(for: annotation.location) { annotation.resolve(context) }
        }
      }
    }
    private var clickedAnnotation: TextAnnotation?

    func annotationRange(for location: TextAnnotationLocation) -> TextRange? {
      guard location.scope == annotationScope,
        location.content == model.text(in: TextRange(start: model.startPosition, end: model.endPosition)),
        location.range.location >= 0, location.range.length > 0,
        location.range.location <= (location.content as NSString).length,
        location.range.length <= (location.content as NSString).length - location.range.location,
        let start = model.position(from: model.startPosition, offset: location.range.location),
        let end = model.position(from: start, offset: location.range.length)
      else { return nil }
      return TextRange(start: start, end: end)
    }

    func annotationContext(for location: TextAnnotationLocation) -> TextSelectionContext? {
      guard let range = annotationRange(for: location) else { return nil }
      return TextSelectionContext(text: model.text(in: range), location: location, sourceView: self) { [weak self] in
        guard let self, let range = annotationRange(for: location) else { return .zero }
        return model.firstRect(for: range)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      for annotation in annotations {
        guard let range = annotationRange(for: annotation.location) else { continue }
        for selection in model.selectionRects(for: range) {
          NSColor.selectedTextBackgroundColor.withAlphaComponent(0.2).setFill()
          NSBezierPath(roundedRect: selection.rect, xRadius: 2, yRadius: 2).fill()
          NSColor.secondaryLabelColor.withAlphaComponent(0.65).setFill()
          NSRect(x: selection.rect.minX, y: selection.rect.maxY - 1,
                 width: selection.rect.width, height: 1).fill()
        }
      }
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var dragStart: TextPosition?
    private var selectionAnchor: TextPosition?
    private var didDragSelection = false
    let selectionToolbar = TextSelectionToolbar()

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { selectionToolbar.close() }
    }

    init(
      model: TextSelectionModel,
      exclusionRects: [CGRect],
      openURL: OpenURLAction,
      selectionActions: [TextSelectionAction]
    ) {
      self.model = model
      self.exclusionRects = exclusionRects
      self.openURL = openURL
      self.selectionActions = selectionActions

      super.init(frame: .zero)
      self.wantsLayer = false
    }

    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let localPoint = convert(point, from: superview)
      let isExcluded = exclusionRects.contains {
        $0.contains(localPoint)
      }

      if isExcluded {
        return nil
      } else {
        return super.hitTest(point)
      }
    }

    override func mouseDown(with event: NSEvent) {
      selectionToolbar.close()
      window?.makeFirstResponder(self)
      didDragSelection = false
      let location = convert(event.locationInWindow, from: nil)
      clickedAnnotation = event.clickCount == 1 ? annotations.first { annotation in
        guard let range = annotationRange(for: annotation.location) else { return false }
        return model.selectionRects(for: range).contains { $0.rect.contains(location) }
      } : nil
      if clickedAnnotation != nil {
        dragStart = model.closestPosition(to: location)
        return
      }

      switch event.clickCount {
      case 1:
        if let url = model.url(for: location) {
          if event.modifierFlags.contains(.command), commandLinkAction?(url) == true { return }
          openURL(url)
        } else {
          resetSelection()
        }
        dragStart = model.closestPosition(to: location)
      case 2:
        if let position = model.closestPosition(to: location) {
          model.selectedRange = model.wordRange(for: position)
        }
        dragStart = nil
      case 3:
        if let position = model.closestPosition(to: location) {
          model.selectedRange = model.blockRange(for: position)
        }
        dragStart = nil
      default:
        break
      }
    }

    override func mouseDragged(with event: NSEvent) {
      clickedAnnotation = nil
      guard let dragStart else {
        return
      }

      let location = convert(event.locationInWindow, from: nil)

      guard let currentPosition = model.closestPosition(to: location) else {
        return
      }

      model.selectedRange = TextRange(from: dragStart, to: currentPosition)
      didDragSelection = true
      autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) {
      dragStart = nil
      if let annotation = clickedAnnotation,
        let context = annotationContext(for: annotation.location) {
        clickedAnnotation = nil
        annotation.activate(context)
        return
      }
      if didDragSelection || event.clickCount > 1 { showSelectionToolbar() }
    }

    private func selectionContext() -> TextSelectionContext? {
      guard let range = model.selectedRange, !range.isCollapsed else { return nil }
      let location = TextAnnotationLocation(scope: annotationScope,
        content: model.text(in: TextRange(start: model.startPosition, end: model.endPosition)),
        range: NSRange(location: model.offset(from: model.startPosition, to: range.start),
                       length: model.offset(from: range.start, to: range.end)))
      return annotationContext(for: location)
    }

    func showSelectionToolbar() {
      guard let context = selectionContext() else { selectionToolbar.close(); return }
      selectionToolbar.show(actions: selectionActions, context: context)
    }

    override func rightMouseDown(with event: NSEvent) {
      selectionToolbar.close()
      let location = convert(event.locationInWindow, from: nil)
      updateSelectionForContextMenu(at: location)

      NSMenu.popUpContextMenu(makeContextMenu(), with: event, for: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      selectionToolbar.close()
      let location = convert(event.locationInWindow, from: nil)
      updateSelectionForContextMenu(at: location)

      return makeContextMenu()
    }

    override func selectAll(_ sender: Any?) {
      model.selectedRange = TextRange(start: model.startPosition, end: model.endPosition)
      showSelectionToolbar()
    }

    override func keyDown(with event: NSEvent) {
      interpretKeyEvents([event])
    }

    override func moveRightAndModifySelection(_ sender: Any?) {
      modifySelection { position, _ in
        model.position(from: position, offset: 1)
      }
    }

    override func moveLeftAndModifySelection(_ sender: Any?) {
      modifySelection { position, _ in
        model.position(from: position, offset: -1)
      }
    }

    override func moveUpAndModifySelection(_ sender: Any?) {
      modifySelection { position, anchor in
        model.positionAbove(position, anchor: anchor)
      }
    }

    override func moveDownAndModifySelection(_ sender: Any?) {
      modifySelection { position, anchor in
        model.positionBelow(position, anchor: anchor)
      }
    }

    override func moveWordRightAndModifySelection(_ sender: Any?) {
      modifySelection { position, _ in
        model.nextWord(from: position)
      }
    }

    override func moveWordLeftAndModifySelection(_ sender: Any?) {
      modifySelection { position, _ in
        model.previousWord(from: position)
      }
    }

    override func moveParagraphBackwardAndModifySelection(_ sender: Any?) {
      modifySelection { position, _ in
        model.blockStart(for: position)
      }
    }

    override func moveParagraphForwardAndModifySelection(_ sender: Any?) {
      modifySelection { position, _ in
        model.blockEnd(for: position)
      }
    }

    private func updateSelectionForContextMenu(at location: CGPoint) {
      guard let position = model.closestPosition(to: location) else {
        resetSelection()
        return
      }

      if let selectedRange = model.selectedRange, selectedRange.contains(position) {
        // do nothing
        return
      }

      model.selectedRange = model.wordRange(for: position)
    }

    private func makeContextMenu() -> NSMenu {
      let contextMenu = NSMenu()

      guard let selectedRange = model.selectedRange, !selectedRange.isCollapsed else {
        return contextMenu
      }

      for (index, selectionAction) in selectionActions.enumerated() {
        let item = NSMenuItem(
          title: selectionAction.title,
          action: #selector(performSelectionAction(_:)),
          keyEquivalent: ""
        )
        item.target = self
        item.tag = index
        contextMenu.addItem(item)
      }
      if !selectionActions.isEmpty {
        contextMenu.addItem(.separator())
      }

      // Get the localized title for the share action
      let sharingPicker = NSSharingServicePicker(items: [])
      let shareActionTitle = sharingPicker.standardShareMenuItem.title

      // Get the localized title for the copy action
      let copyActionTitle =
        if let defaultMenu = NSTextView.defaultMenu,
          let copyAction = defaultMenu.items.first(where: { $0.action == #selector(copy(_:)) })
        {
          copyAction.title
        } else {
          NSLocalizedString("Copy", bundle: .main, comment: "")
        }

      contextMenu.addItem(
        .init(
          title: shareActionTitle,
          action: #selector(share(_:)),
          keyEquivalent: ""
        )
      )
      contextMenu.addItem(.separator())
      contextMenu.addItem(
        .init(
          title: copyActionTitle,
          action: #selector(copy(_:)),
          keyEquivalent: ""
        )
      )

      return contextMenu
    }

    @objc private func performSelectionAction(_ sender: NSMenuItem) {
      guard selectionActions.indices.contains(sender.tag),
        let selectedRange = model.selectedRange,
        !selectedRange.isCollapsed
      else {
        return
      }

      guard let context = selectionContext() else { return }
      selectionActions[sender.tag].perform(with: context)
    }

    private func modifySelection(
      _ transform: (_ position: TextPosition, _ anchor: TextPosition) -> TextPosition?
    ) {
      guard let selectedRange = model.selectedRange else {
        return
      }

      // set anchor on first move
      selectionAnchor = selectionAnchor ?? selectedRange.start

      guard let selectionAnchor else {
        return
      }

      // modify the non-anchor end of the selection
      let position =
        selectionAnchor == selectedRange.start
        ? selectedRange.end
        : selectedRange.start

      guard let newPosition = transform(position, selectionAnchor) else {
        return
      }
      model.selectedRange = TextRange(from: selectionAnchor, to: newPosition)

      // scroll to make the new position visible
      let caretRect = model.caretRect(for: newPosition)
      scrollToVisible(caretRect)
      showSelectionToolbar()
    }

    private func resetSelection() {
      model.selectedRange = nil
      selectionAnchor = nil
    }

    @objc private func share(_ sender: Any?) {
      guard let selectedRange = model.selectedRange else {
        return
      }

      let attributedText = model.attributedText(in: selectedRange)
      let transferableText = TransferableText(attributedString: attributedText)
      let itemProvider = NSItemProvider(object: transferableText)

      let sharingPicker = NSSharingServicePicker(items: [itemProvider])
      let rect =
        model.selectionRects(for: selectedRange)
        .last?.rect.integral ?? .zero

      sharingPicker.show(relativeTo: rect, of: self, preferredEdge: .maxY)
    }

    @objc private func copy(_ sender: Any?) {
      guard let selectedRange = model.selectedRange else {
        return
      }

      let attributedText = model.attributedText(in: selectedRange)

      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()

      let formatter = Formatter(attributedText)
      pasteboard.setString(formatter.plainText(), forType: .string)
      pasteboard.setString(formatter.html(), forType: .html)
    }
  }

  extension NSTextInteractionView: NSUserInterfaceValidations {
    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
      switch item.action {
      case #selector(selectAll(_:)):
        return model.hasText
      case #selector(copy(_:)):
        guard let selectedRange = model.selectedRange else {
          return false
        }
        return !selectedRange.isCollapsed
      case #selector(moveRightAndModifySelection(_:)),
        #selector(moveLeftAndModifySelection(_:)),
        #selector(moveUpAndModifySelection(_:)),
        #selector(moveDownAndModifySelection(_:)),
        #selector(moveWordRightAndModifySelection(_:)),
        #selector(moveWordLeftAndModifySelection(_:)),
        #selector(moveParagraphBackwardAndModifySelection(_:)),
        #selector(moveParagraphForwardAndModifySelection(_:)):
        return model.selectedRange != nil
      default:
        return true
      }
    }
  }
#endif
