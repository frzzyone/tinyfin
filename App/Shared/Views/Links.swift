#if !os(tvOS)
import JellyfinKit
import SwiftUI

/// Links in running text, separated by commas: the system wraps them, shows the hand and reads
/// them out as links. The window (on the iPhone, the tabs) opens the ones that are pages.
struct LinkLine: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var underlines
    /// Plain text before the links ("1942 · 1 h 45 min").
    var lead = ""
    let links: [TitleLink]
    var separator = ", "
    /// Plain text after them ("Episode 4 · 34 min").
    var tail = ""

    var body: some View {
        Text(text).tint(BrowserStyle.accent).foregroundStyle(BrowserStyle.dim)
    }

    private var text: AttributedString {
        var text = AttributedString(lead + (lead.isEmpty || links.isEmpty ? "" : " · "))
        for (index, link) in links.enumerated() {
            if index > 0 { text += AttributedString(separator) }
            var word = AttributedString(link.text)
            word.link = link.url
            if underlines { word.underlineStyle = .single }
            text += word
        }
        if !tail.isEmpty { text += AttributedString((text.characters.isEmpty ? "" : " · ") + tail) }
        return text
    }
}

/// Director, cast and See also: a label and its links; a line with none is left out.
struct CreditLines: View {
    let item: BaseItem
    var labelSize: CGFloat = 13
    var spacing: CGFloat = 6
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            // With very large text the labels would leave the links a narrow column: above them instead.
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: spacing) { lines }
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: spacing) { lines }
            }
        }
        .scaledFont(size: labelSize)
    }

    @ViewBuilder
    private var lines: some View {
        line(item.directorLinks.count > 1 ? "Directors" : "Director", item.directorLinks)
        line("Cast", item.castLinks)
        line("See also", item.seeAlsoLinks, separator: "     ")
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
#endif
