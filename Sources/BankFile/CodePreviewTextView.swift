import AppKit
import SwiftUI

/// Native macOS `NSScrollView` + `NSTextView` wrapper for smooth 120fps preview of large
/// JSON, CSV, YAML, and Markdown exports without SwiftUI `Text` layout freezes or Metal texture clipping.
struct CodePreviewTextView: NSViewRepresentable {
    let text: String
    let wrapLines: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = !wrapLines
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = wrapLines
        layoutManager.addTextContainer(textContainer)

        let textView = NSTextView(frame: .zero, textContainer: textContainer)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.allowsUndo = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .textColor
        textView.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false

        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = !wrapLines
        textView.autoresizingMask = wrapLines ? [.width] : []

        scrollView.documentView = textView
        context.coordinator.textView = textView
        applyText(text, to: textView, coordinator: context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }

        if context.coordinator.lastWrapLines != wrapLines {
            context.coordinator.lastWrapLines = wrapLines
            scrollView.hasHorizontalScroller = !wrapLines
            textView.isHorizontallyResizable = !wrapLines
            textView.autoresizingMask = wrapLines ? [.width] : []
            textView.textContainer?.widthTracksTextView = wrapLines
            if wrapLines {
                let width = max(200, scrollView.contentSize.width)
                textView.frame.size.width = width
                textView.textContainer?.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            } else {
                textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            }
        }

        applyText(text, to: textView, coordinator: context.coordinator)
    }

    private func applyText(_ newText: String, to textView: NSTextView, coordinator: Coordinator) {
        guard coordinator.lastText != newText else { return }
        coordinator.lastText = newText

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
            .foregroundColor: NSColor.textColor,
        ]
        textView.textStorage?.setAttributedString(NSAttributedString(string: newText, attributes: attrs))
        textView.scrollToBeginningOfDocument(nil)
    }

    final class Coordinator {
        weak var textView: NSTextView?
        var lastText: String?
        var lastWrapLines: Bool?
    }
}
