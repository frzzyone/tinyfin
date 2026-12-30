import AppKit
import JellyfinKit
import SwiftUI

// The Mac's own controls. They never take the keyboard: the page has the arrows, Return and Space
// (`KeyMonitor`), and with keyboard navigation on the system's focus ring would sit on one for good.

/// A segmented control. Unlike SwiftUI's picker it also reports a click on the segment already
/// chosen, which leads back to a tab from a page above it.
struct Segments: NSViewRepresentable {
    let labels: [String]
    /// Nil: none, as while search results are showing.
    let selected: Int?
    /// Segments of one width, so `keyRing` can find them.
    var equalWidths = false
    let accessibilityLabel: String
    let onSelect: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.trackingMode = .selectOne
        control.controlSize = .large
        control.segmentDistribution = equalWidths ? .fillEqually : .fit
        control.refusesFirstResponder = true
        control.target = context.coordinator
        control.action = #selector(Coordinator.pressed(_:))
        control.setAccessibilityLabel(accessibilityLabel)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        if control.segmentCount != labels.count { control.segmentCount = labels.count }
        for (index, label) in labels.enumerated() where control.label(forSegment: index) != label {
            control.setLabel(label, forSegment: index)
        }
        let wanted = selected ?? -1
        if control.selectedSegment != wanted { control.selectedSegment = wanted }
    }

    final class Coordinator: NSObject {
        var parent: Segments
        init(_ parent: Segments) { self.parent = parent }

        @objc func pressed(_ control: NSSegmentedControl) { parent.onSelect(control.selectedSegment) }
    }
}

/// A pop-up button: the choice shows on it, the rest are in its menu.
struct PopUp: NSViewRepresentable {
    struct Item: Equatable {
        let id: String
        let title: String
        /// Shown at the row's trailing edge ("Watched").
        var badge: String? = nil
    }

    let items: [Item]
    let selected: String?
    let accessibilityLabel: String
    /// Counts the keyboard's asks to open the menu.
    var opens = 0
    let onSelect: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .large
        button.refusesFirstResponder = true
        button.target = context.coordinator
        button.action = #selector(Coordinator.picked(_:))
        button.setAccessibilityLabel(accessibilityLabel)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.shown != items {
            coordinator.shown = items
            button.removeAllItems()
            for item in items {
                // Through the menu: `addItem(withTitle:)` drops an earlier item of the same name.
                let row = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                if let badge = item.badge { row.badge = NSMenuItemBadge(string: badge) }
                button.menu?.addItem(row)
            }
        }
        button.selectItem(at: items.firstIndex { $0.id == selected } ?? -1)
        if coordinator.opens != opens {
            coordinator.opens = opens
            // The menu runs its own event loop; not from inside a view update.
            DispatchQueue.main.async { button.performClick(nil) }
        }
    }

    final class Coordinator: NSObject {
        var parent: PopUp
        var shown: [Item] = []
        var opens: Int
        init(_ parent: PopUp) { self.parent = parent; opens = parent.opens }

        @objc func picked(_ button: NSPopUpButton) {
            guard parent.items.indices.contains(button.indexOfSelectedItem) else { return }
            parent.onSelect(parent.items[button.indexOfSelectedItem].id)
        }
    }
}

/// The search field's keyboard: the page hands it what is typed.
@MainActor
final class SearchFocus {
    fileprivate(set) weak var field: NSSearchField?

    func take() { field?.window?.makeFirstResponder(field) }

    func leave() {
        guard let field, field.currentEditor() != nil else { return }
        field.window?.makeFirstResponder(nil)
    }

    /// Types `text` at the end. Taking focus selects what the field holds, which typing would replace.
    func type(_ text: String) {
        guard let field else { return }
        if field.currentEditor() == nil { take() }
        guard let editor = field.currentEditor() as? NSTextView else { return }
        let end = NSRange(location: (editor.string as NSString).length, length: 0)
        editor.setSelectedRange(end)
        editor.insertText(text, replacementRange: end)
    }
}

struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let focus: SearchFocus

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.controlSize = .large
        field.placeholderString = "Search"
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        focus.field = field
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        focus.field = field
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchField
        init(_ parent: SearchField) { self.parent = parent }

        // Also sent by the field's own clear button.
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        /// Return: the page has the keys again.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            control.window?.makeFirstResponder(nil)
            return true
        }
    }
}

/// The outline on the control, or the segment, the arrow keys are on.
struct KeyRing: ViewModifier {
    let on: Bool
    var segment = 0
    var of = 1

    func body(content: Content) -> some View {
        content.overlay {
            if on {
                GeometryReader { geo in
                    let width = geo.size.width / CGFloat(max(1, of))
                    Capsule().stroke(BrowserStyle.accent, lineWidth: 3)
                        .frame(width: width)
                        .padding(-3)
                        .offset(x: width * CGFloat(segment))
                }
                .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// The amber action (Play, Resume) or a quiet one beside it.
    @ViewBuilder
    func actionStyle(primary: Bool = false) -> some View {
        if primary {
            modifier(PrimaryAction())
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
        }
    }

    func roundButton() -> some View {
        buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
    }
}

private struct PrimaryAction: ViewModifier {
    @Environment(\.controlActiveState) private var window

    func body(content: Content) -> some View {
        content.buttonStyle(.borderedProminent).tint(BrowserStyle.accent)
            // Behind another window the system takes the amber away; dark text would vanish on the grey.
            .foregroundStyle(window == .inactive ? BrowserStyle.text : BrowserStyle.ground)
            .fontWeight(.semibold).buttonBorderShape(.capsule).controlSize(.large)
    }
}

struct BackButton: View {
    @Environment(BrowserModel.self) private var browser

    var body: some View {
        Button { browser.goBack() } label: { Image(systemName: "chevron.left").fontWeight(.semibold) }
            .roundButton()
            .help("Back")
            .accessibilityLabel("Back")
    }
}

/// Links in running text, separated by commas: the system wraps them, shows the hand and reads
/// them out as links. `BrowserView` opens the ones that are pages.
struct LinkLine: View {
    /// Plain text before the links ("1942 · 1 h 45 min").
    var lead = ""
    let links: [TitleLink]
    var separator = ", "

    var body: some View {
        Text(text).tint(BrowserStyle.accent).foregroundStyle(BrowserStyle.dim)
    }

    private var text: AttributedString {
        var text = AttributedString(lead + (lead.isEmpty || links.isEmpty ? "" : " · "))
        for (index, link) in links.enumerated() {
            if index > 0 { text += AttributedString(separator) }
            var word = AttributedString(link.text)
            word.link = link.url
            text += word
        }
        return text
    }
}

/// Director, cast and See also: a label and its links; a line with none is left out.
struct CreditLines: View {
    let item: BaseItem

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
            line(item.directorLinks.count > 1 ? "Directors" : "Director", item.directorLinks)
            line("Cast", item.castLinks)
            line("See also", item.seeAlsoLinks, separator: "     ")
        }
        .font(.system(size: 13))
    }

    @ViewBuilder
    private func line(_ label: String, _ links: [TitleLink], separator: String = ", ") -> some View {
        if !links.isEmpty {
            GridRow {
                Text(label).foregroundStyle(BrowserStyle.muted)
                LinkLine(links: links, separator: separator)
            }
        }
    }
}
