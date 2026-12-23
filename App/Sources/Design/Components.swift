import AppKit
import SwiftUI

// The shared building blocks of the native window: the window material, the top bar and its capsule controls,
// compact sidebar rows, the inspector panel, status badges and empty-state messages. Each screen composes these
// instead of styling its own, so spacing and shapes stay the same everywhere.

// MARK: - Window frame

/// The translucent surface behind the sidebar and the container's margins.
struct WindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The opaque rounded container that holds a screen's top bar and content.
struct ContentContainer<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.containerRadius, style: .continuous)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.container, in: shape)
            .clipShape(shape)
            .shadow(color: .black.opacity(0.02), radius: 5, y: 1)
    }
}

// MARK: - Top bar

/// The bar at the top of each screen, inside the container: leading navigation or title, then trailing groups.
struct TopBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GlassEffectContainer(spacing: Metrics.barSpacing) {
            HStack(spacing: Metrics.barSpacing) { content }
        }
        .padding(.horizontal, Metrics.barInsetSides)
        .padding(.top, Metrics.barInsetTop)
        .padding(.bottom, Metrics.barInsetBottom)
        .frame(maxWidth: .infinity)
    }
}

/// A screen title with an optional subtitle, for screens without navigation.
struct BarTitle: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.headline).lineLimit(1)
            if let subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Related bar buttons in one glass capsule.
struct BarGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(.horizontal, Metrics.barGroupInset)
            .frame(height: Metrics.barControlHeight)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// A button inside a bar capsule: a capsule hover surface inset equally from the capsule's edge.
struct BarButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        BarButtonBody(configuration: configuration, isOn: isOn)
    }
}

private struct BarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isOn: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(isOn ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.primary))
            .padding(.horizontal, 8)
            .frame(minWidth: 32, minHeight: Metrics.barControlHeight - 2 * Metrics.barGroupInset)
            .opacity(isEnabled ? 1 : 0.35)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }

    private var fill: Color {
        guard isEnabled else { return .clear }
        if configuration.isPressed { return Palette.hover.opacity(1.4) }
        if isOn || hovering { return Palette.hover }
        return .clear
    }
}

/// An icon-only bar button with its tooltip and VoiceOver label.
struct BarIconButton: View {
    let glyph: Glyph
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: glyph.symbolName)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(BarButtonStyle(isOn: isOn))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The search field in the top bar. Escape clears it; ⌘F focuses it through the Find command.
struct BarSearchField: View {
    @Binding var text: String
    var prompt: String
    var focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: Glyph.search.symbolName)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused(focus)
                .onExitCommand { text = ""; focus.wrappedValue = false }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Metrics.barControlHeight)
        .frame(minWidth: 150, idealWidth: 240, maxWidth: 280)
        .glassEffect(.regular, in: .capsule)
    }
}

// MARK: - Sidebar

/// A sidebar section heading.
struct SidebarHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, Metrics.sidebarRowPadding)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One compact sidebar row: 14 pt symbol in an 18 pt column, 13 pt label, optional trailing detail. 28 pt tall.
/// Used by the main window and the Settings categories.
struct SidebarRow<Trailing: View>: View {
    let glyph: Glyph
    let title: String
    let isSelected: Bool
    var tint: Color?
    let action: () -> Void
    @ViewBuilder var trailing: Trailing
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Metrics.sidebarIconGap) {
                Image(systemName: glyph.symbolName)
                    .font(.system(size: Metrics.sidebarSymbolSize))
                    .foregroundStyle(tint.map(AnyShapeStyle.init) ?? (isSelected ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.secondary)))
                    .frame(width: Metrics.sidebarIconColumn)
                Text(title)
                    .font(isSelected ? .body.weight(.semibold) : .body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Status and counts are essential: they keep their width and the title truncates instead.
                trailing
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
                    .layoutPriority(1)
            }
            .padding(.horizontal, Metrics.sidebarRowPadding)
            .frame(height: Metrics.sidebarRowHeight)
            .background {
                let shape = RoundedRectangle(cornerRadius: Metrics.sidebarRowRadius, style: .continuous)
                if isSelected {
                    Color.clear.glassEffect(.regular, in: shape)
                } else if hovering {
                    shape.fill(Palette.hover.opacity(0.6))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

extension SidebarRow where Trailing == EmptyView {
    init(glyph: Glyph, title: String, isSelected: Bool, tint: Color? = nil, action: @escaping () -> Void) {
        self.init(glyph: glyph, title: title, isSelected: isSelected, tint: tint, action: action) { EmptyView() }
    }
}

// MARK: - Inspector

/// The Macloving inspector: one inset, rounded, flat panel beside the content, below the top bar.
struct InspectorPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: Metrics.inspectorWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Palette.inspectorFill, in: RoundedRectangle(cornerRadius: Metrics.inspectorRadius, style: .continuous))
    }
}

// MARK: - Badges, progress, messages

/// A small state label ("Paused", "Done", "Locked"), always a word and a colour together.
struct StatusBadge: View {
    enum Tone { case neutral, ok, warning, danger, accent }
    let text: String
    var tone: Tone = .neutral

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }

    private var color: Color {
        switch tone {
        case .neutral: Palette.secondaryLabel
        case .ok: Palette.ok
        case .warning: Palette.warning
        case .danger: Palette.danger
        case .accent: Palette.accent
        }
    }
}

/// Storage used, as a thin capacity bar.
struct CapacityBar: View {
    var fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.hover)
                Capsule().fill(fraction > 0.9 ? Palette.warning : Palette.accent)
                    .frame(width: max(3, proxy.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// A message in an empty or failed area: symbol, title, one or two sentences, optional actions. Leading-aligned.
struct InlineMessage<Actions: View>: View {
    let glyph: Glyph
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            GlyphView(glyph, size: 20, color: Palette.secondaryLabel)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(message).font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                actions.padding(.top, 4)
            }
        }
        .padding(24)
        .frame(maxWidth: 440, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }
}

/// Waiting with no measurable progress: a spinner and why.
struct LoadingFolder: View {
    var title: String
    var message: String

    init(waiting: Bool) {
        title = waiting ? "Waiting for the phone" : "Listing the folder"
        message = waiting ? "The phone does one thing at a time, and a transfer is using it. The list follows in a moment." : "Large folders take a moment over USB."
    }

    init(title: String, message: String) {
        self.title = title
        self.message = message
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(message).font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(maxWidth: 440, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}
