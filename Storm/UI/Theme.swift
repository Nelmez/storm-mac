import SwiftUI
import AppKit

// Storm's look on the Mac. The colours are the same Material 3 tonal schemes the phone uses
// (android: ui/ThemeColors.kt, TonalSpot from each seed), so a theme picked on either device looks
// like the same app. The shapes and controls stay native macOS: sidebar, SF Symbols, system materials.
// Flat colour only, no gradients.

/// The colour themes offered in Settings > Appearance. Same list and order as on the phone, with the
/// Mac's own accent colour in place of the phone's wallpaper colours.
enum StormPalette: String, CaseIterable, Identifiable {
    case system, indigo, ocean, forest, sunset, rose, grape, graphite
    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "Mac accent"
        default: return rawValue.capitalized
        }
    }
}

/// Light, dark, or whatever the Mac is set to.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "Follow Mac"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

enum ThemeKeys {
    static let palette = "theme.palette"
    static let mode = "theme.mode"
    static let pureBlack = "theme.pureBlack"
}

/// The colour roles the screens use. Names follow Material 3 so they map 1:1 to the phone.
struct StormTokens: Equatable {
    var primary: Color
    var onPrimary: Color
    var primaryContainer: Color
    var onPrimaryContainer: Color
    /// Page background.
    var surface: Color
    /// Cards.
    var surfaceContainer: Color
    /// Hovered rows, chips and fields inside cards.
    var surfaceContainerHigh: Color
    var onSurfaceVariant: Color
    var outlineVariant: Color
    /// Amber: needs attention (overdue chips, waiting changes). Same in every theme.
    var amber: Color
    var amberContainer: Color
    /// Mint: done / synced. Same in every theme.
    var mint: Color
    var mintContainer: Color
    var danger: Color

    static func resolve(_ palette: StormPalette, dark: Bool, pureBlack: Bool) -> StormTokens {
        var t: StormTokens
        if palette == .system {
            let accent = Color.accentColor
            t = StormTokens(
                primary: accent, onPrimary: .white,
                primaryContainer: accent.opacity(dark ? 0.28 : 0.16),
                onPrimaryContainer: .primary,
                surface: Color(nsColor: .windowBackgroundColor),
                surfaceContainer: Color.primary.opacity(dark ? 0.06 : 0.045),
                surfaceContainerHigh: Color.primary.opacity(dark ? 0.10 : 0.075),
                onSurfaceVariant: .secondary,
                outlineVariant: Color.primary.opacity(0.12),
                amber: .clear, amberContainer: .clear, mint: .clear, mintContainer: .clear, danger: .clear)
        } else {
            let s = Self.schemes[palette]!
            let v = dark ? s.dark : s.light
            t = StormTokens(
                primary: Color(hex: v[0]), onPrimary: Color(hex: v[1]),
                primaryContainer: Color(hex: v[2]), onPrimaryContainer: Color(hex: v[3]),
                surface: Color(hex: v[4]), surfaceContainer: Color(hex: v[5]), surfaceContainerHigh: Color(hex: v[6]),
                onSurfaceVariant: Color(hex: v[7]), outlineVariant: Color(hex: v[8]),
                amber: .clear, amberContainer: .clear, mint: .clear, mintContainer: .clear, danger: .clear)
        }
        if dark {
            t.amber = Color(hex: "#F5BC6F"); t.amberContainer = Color(hex: "#633F00")
            t.mint = Color(hex: "#8AD6B7"); t.mintContainer = Color(hex: "#00513C")
            t.danger = Color(hex: "#FFB4AB")
        } else {
            t.amber = Color(hex: "#805611"); t.amberContainer = Color(hex: "#FFDDB5")
            t.mint = Color(hex: "#1A6B51"); t.mintContainer = Color(hex: "#A6F2D2")
            t.danger = Color(hex: "#BA1A1A")
        }
        if dark && pureBlack {
            t.surface = .black
            t.surfaceContainer = Color(hex: "#111113")
            t.surfaceContainerHigh = Color(hex: "#1C1C1F")
        }
        return t
    }

    /// primary, onPrimary, primaryContainer, onPrimaryContainer, surface, surfaceContainer,
    /// surfaceContainerHigh, onSurfaceVariant, outlineVariant. Copied from the phone's ThemeColors.kt.
    private static let schemes: [StormPalette: (light: [String], dark: [String])] = [
        .indigo: (["545A92", "FFFFFF", "DFE0FF", "3C4279", "FBF8FF", "EFEDF4", "EAE7EF", "46464F", "C7C5D0"],
                  ["BDC2FF", "252B61", "3C4279", "DFE0FF", "131318", "1F1F25", "29292F", "C7C5D0", "46464F"]),
        .ocean: (["39608F", "FFFFFF", "D3E4FF", "1D4875", "F8F9FF", "ECEDF4", "E7E8EE", "43474E", "C3C6CF"],
                 ["A3C9FE", "00315B", "1D4875", "D3E4FF", "111418", "1D2024", "272A2F", "C3C6CF", "43474E"]),
        .forest: (["2D6A45", "FFFFFF", "B0F1C2", "0F512F", "F6FBF3", "EAEFE8", "E5EAE2", "414942", "C0C9BF"],
                  ["95D5A8", "00391D", "0F512F", "B0F1C2", "0F1511", "1C211C", "262B27", "C0C9BF", "414942"]),
        .sunset: (["8F4B39", "FFFFFF", "FFDBD1", "723524", "FFF8F6", "FCEAE5", "F7E4E0", "53433F", "D8C2BC"],
                  ["FFB5A1", "561F10", "723524", "FFDBD1", "1A110F", "271D1B", "322825", "D8C2BC", "53433F"]),
        .rose: (["8C4A5E", "FFFFFF", "FFD9E1", "703347", "FFF8F8", "FBEAEC", "F5E4E7", "514346", "D6C2C5"],
                ["FFB1C6", "551D31", "703347", "FFD9E1", "191113", "261D1F", "31282A", "D6C2C5", "514346"]),
        .grape: (["705289", "FFFFFF", "F1DAFF", "573A70", "FFF7FE", "F4EBF3", "EEE6ED", "4B454D", "CDC4CE"],
                 ["DCB9F8", "3F2358", "573A70", "F1DAFF", "151217", "221E24", "2C292E", "CDC4CE", "4B454D"]),
        .graphite: (["5D5D6C", "FFFFFF", "E2E1F3", "454654", "FCF8FA", "F1EDEF", "EBE7E9", "474648", "C9C6C7"],
                    ["C6C5D6", "2E2F3D", "454654", "E2E1F3", "131315", "201F21", "2A2A2B", "C9C6C7", "474648"]),
    ]

    /// Two-tone swatch for the theme picker: primary over its container.
    static func swatch(_ palette: StormPalette, dark: Bool) -> (Color, Color) {
        let t = resolve(palette, dark: dark, pureBlack: false)
        return (t.primary, t.primaryContainer)
    }
}

private struct StormTokensKey: EnvironmentKey {
    static let defaultValue = StormTokens.resolve(.indigo, dark: false, pureBlack: false)
}

extension EnvironmentValues {
    var storm: StormTokens {
        get { self[StormTokensKey.self] }
        set { self[StormTokensKey.self] = newValue }
    }
}

/// Puts the chosen theme on a window's content: colour tokens, accent tint and light/dark.
struct StormThemed: ViewModifier {
    @AppStorage(ThemeKeys.palette) private var palette = StormPalette.indigo.rawValue
    @AppStorage(ThemeKeys.mode) private var mode = AppearanceMode.system.rawValue
    @AppStorage(ThemeKeys.pureBlack) private var pureBlack = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let p = StormPalette(rawValue: palette) ?? .indigo
        let tokens = StormTokens.resolve(p, dark: scheme == .dark, pureBlack: pureBlack)
        content
            .environment(\.storm, tokens)
            .tint(tokens.primary)
            .onAppear { Self.applyAppearance(mode) }
            .onChange(of: mode) { _, m in Self.applyAppearance(m) }
    }

    /// App-wide, so Settings and the menu bar follow too. NSApp.appearance is the reliable way on
    /// macOS (SwiftUI's preferredColorScheme doesn't switch back to "follow" cleanly).
    static func applyAppearance(_ raw: String) {
        switch AppearanceMode(rawValue: raw) ?? .system {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

extension View {
    func stormThemed() -> some View { modifier(StormThemed()) }
}

// MARK: - Motion

/// One set of curves for the whole app: quick and settled, no bounce on layout changes.
enum Motion {
    static let quick = Animation.snappy(duration: 0.22)
    static let standard = Animation.smooth(duration: 0.3)
}

// MARK: - Building blocks

/// A flat filled card: no border, no shadow, continuous corners.
struct StormCard<Content: View>: View {
    @Environment(\.storm) var t
    var padding: CGFloat = 14
    var fill: Color?
    var radius: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill ?? t.surfaceContainer, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// Scrolling page with a readable width, on the theme's surface colour.
struct StormPage<Content: View>: View {
    @Environment(\.storm) var t
    var maxWidth: CGFloat = 780
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: maxWidth, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.top, 18)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .background(t.surface)
    }
}

/// "Overdue (2)        Calendar" style section heading.
struct SectionTitle<Trailing: View>: View {
    @Environment(\.storm) var t
    let title: String
    var count: Int?
    var color: Color?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(color ?? .primary)
            if let count, count > 0 {
                Text("\(count)")
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(t.surfaceContainerHigh, in: Capsule())
                    .foregroundStyle(t.onSurfaceVariant)
                    .contentTransition(.numericText())
            }
            Spacer()
            trailing
        }
        .padding(.top, 22)
        .padding(.bottom, 8)
    }
}

extension SectionTitle where Trailing == EmptyView {
    init(_ title: String, count: Int? = nil, color: Color? = nil) {
        self.init(title: title, count: count, color: color) { EmptyView() }
    }
}

/// A plain text button in the accent colour ("Calendar", "All tasks").
struct TextLink: View {
    @Environment(\.storm) var t
    let title: String
    let action: () -> Void
    @State var hover = false

    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }

    var body: some View {
        Button(action: action) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(t.primary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(hover ? t.primaryContainer.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.quick) { hover = h } }
    }
}

/// Small rounded label: "4 events", "● 1 overdue", "High".
struct Chip: View {
    @Environment(\.storm) var t
    let text: String
    var systemImage: String?
    var dot: Color?
    var fg: Color?
    var bg: Color?

    var body: some View {
        HStack(spacing: 4) {
            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .foregroundStyle(fg ?? t.onSurfaceVariant)
        .background(bg ?? t.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// The round tick used for tasks and steps. Fills with mint and bounces when done.
struct CheckCircle: View {
    @Environment(\.storm) var t
    let done: Bool
    var ring: Color?
    var size: CGFloat = 18
    let action: () -> Void
    @State var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(done ? t.mint : (ring ?? t.onSurfaceVariant.opacity(0.7)), lineWidth: 1.6)
                if done {
                    Circle().fill(t.mint)
                    Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(t.surface)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                } else if hover {
                    Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .bold))
                        .foregroundStyle((ring ?? t.onSurfaceVariant).opacity(0.6))
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .animation(Motion.quick, value: done)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(done ? "Mark as not done" : "Mark as done")
    }
}

/// Progress ring for the Today card.
struct ProgressRing: View {
    @Environment(\.storm) var t
    let progress: Double
    var track: Color
    var fill: Color
    var label: Color

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: 6)
            Circle().trim(from: 0, to: max(0.001, progress))
                .stroke(fill, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int((progress * 100).rounded()))%")
                .font(.callout.weight(.semibold)).monospacedDigit()
                .foregroundStyle(label)
                .contentTransition(.numericText())
        }
        .frame(width: 64, height: 64)
        .animation(Motion.standard, value: progress)
    }
}

/// Rounded square with an SF Symbol, for empty states inside cards.
struct IconTile: View {
    let systemImage: String
    let color: Color
    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 34, height: 34)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Row highlight on hover, as in Finder and Mail.
struct HoverHighlight: ViewModifier {
    @Environment(\.storm) var t
    var radius: CGFloat = 10
    @State var hover = false
    func body(content: Content) -> some View {
        content
            .background(hover ? t.surfaceContainerHigh : .clear, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

extension View {
    func hoverHighlight(radius: CGFloat = 10) -> some View { modifier(HoverHighlight(radius: radius)) }

    /// For the screens that stay as native lists (Drive, Timetable, Photos): the theme's surface behind them.
    func stormListBackground() -> some View { modifier(StormListBackground()) }
}

private struct StormListBackground: ViewModifier {
    @Environment(\.storm) var t
    func body(content: Content) -> some View {
        content.scrollContentBackground(.hidden).background(t.surface)
    }
}

/// "Good morning" etc. for the Today header.
func greeting(_ date: Date = Date()) -> String {
    switch Calendar.current.component(.hour, from: date) {
    case 5..<12: return "Good morning"
    case 12..<18: return "Good afternoon"
    case 18..<23: return "Good evening"
    default: return "Good night"
    }
}

/// Same wording as the phone (TodayScreen.kt todayHeadline): tasks first, then lessons, then events.
/// "All done for today" only once today's tasks are ticked and the last lesson is over;
/// "Nothing planned" only when the day was empty.
func todayHeadline(open: Int, done: Int, eventsLeft: Int, eventsTotal: Int, lessonsLeft: Int = 0, lessonsTotal: Int = 0) -> String {
    func events(_ n: Int) -> String { n == 1 ? "1 event" : "\(n) events" }
    func lessons(_ n: Int) -> String { n == 1 ? "1 lesson" : "\(n) lessons" }
    if open == 1 { return "1 task left" }
    if open > 1 { return "\(open) tasks left" }
    if done > 0 && lessonsLeft > 0 { return "Tasks done, \(lessons(lessonsLeft)) to go" }
    if lessonsLeft > 0 && lessonsLeft == lessonsTotal { return "\(lessons(lessonsLeft)) today" }
    if lessonsLeft > 0 { return "\(lessons(lessonsLeft)) left" }
    if done > 0 && eventsLeft > 0 { return "Tasks done, \(events(eventsLeft)) to go" }
    if done > 0 { return "All done for today" }
    if eventsLeft > 0 && eventsLeft == eventsTotal { return "\(events(eventsLeft)) today" }
    if eventsLeft > 0 { return "\(events(eventsLeft)) left today" }
    if eventsTotal > 0 || lessonsTotal > 0 { return "Done for the day" }
    return "Nothing planned"
}
