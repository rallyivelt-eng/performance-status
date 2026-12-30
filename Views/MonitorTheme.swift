import AppKit
import SwiftUI

// 同一组颜色有两套亮度。菜单栏按自身外观取色，独立于窗口的深浅模式。
struct AccentPair: Sendable {
    let light, dark: UInt32
    init(_ light: UInt32, _ dark: UInt32) { self.light = light; self.dark = dark }

    static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    var bright: NSColor { Self.rgb(dark) }
    var color: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            Self.rgb(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        })
    }
}

struct MonitorPalette: Sendable {
    let primary, secondary, disk, network: AccentPair
}

enum MonitorTheme: String, CaseIterable, Sendable {
    case aurora, glacier, ultraviolet, sunset, blossom, forest

    var name: String {
        switch self {
        case .aurora: "极光"
        case .glacier: "冰川"
        case .ultraviolet: "星云"
        case .sunset: "日落"
        case .blossom: "樱霞"
        case .forest: "青林"
        }
    }

    var palette: MonitorPalette {
        switch self {
        case .aurora:
            .init(primary: .init(0x00695F, 0x50F0CC), secondary: .init(0x6242AF, 0xCAB1FF),
                  disk: .init(0x145BA5, 0x69C4FF), network: .init(0x8B4A0B, 0xFFBE72))
        case .glacier:
            .init(primary: .init(0x104DBB, 0x78BEFF), secondary: .init(0x00677B, 0x55EBFF),
                  disk: .init(0x5341B1, 0xBDB0FF), network: .init(0x086854, 0x74F3BA))
        case .ultraviolet:
            .init(primary: .init(0x6432BD, 0xC3A0FF), secondary: .init(0x9E2776, 0xFF89D8),
                  disk: .init(0x2252B4, 0x87AFFF), network: .init(0x006573, 0x65F3F2))
        case .sunset:
            .init(primary: .init(0x9B4210, 0xFFAC62), secondary: .init(0xB12450, 0xFF839A),
                  disk: .init(0x7A5500, 0xFFE17B), network: .init(0x6D3BA6, 0xD1ACFF))
        case .blossom:
            .init(primary: .init(0xAA215B, 0xFF89B5), secondary: .init(0x9F3B29, 0xFFAF91),
                  disk: .init(0x6835AE, 0xD1ADFF), network: .init(0x00685C, 0x77EACA))
        case .forest:
            .init(primary: .init(0x326516, 0xA3F27E), secondary: .init(0x006955, 0x4CE5BF),
                  disk: .init(0x795300, 0xFFD367), network: .init(0x105F91, 0x78CFFF))
        }
    }
}

enum WindowMode: String, CaseIterable {
    case system, light, dark

    var name: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct WindowColors {
    let canvas: AccentPair
    let card: AccentPair
    let swatch: UInt32
}

enum BackgroundTone: String, CaseIterable {
    case theme, neutral, mint, sky, lilac, apricot, rose, sage

    var name: String {
        switch self {
        case .theme: "随主题"
        case .neutral: "素色"
        case .mint: "薄荷"
        case .sky: "晴空"
        case .lilac: "紫雾"
        case .apricot: "暖杏"
        case .rose: "蔷薇"
        case .sage: "青竹"
        }
    }

    func colors(for theme: MonitorTheme) -> WindowColors {
        switch self {
        case .theme:
            let tone: BackgroundTone = switch theme {
            case .aurora: .mint
            case .glacier: .sky
            case .ultraviolet: .lilac
            case .sunset: .apricot
            case .blossom: .rose
            case .forest: .sage
            }
            return tone.colors(for: theme)
        case .neutral: return .init(canvas: .init(0xF1F3F6, 0x13161B), card: .init(0xFFFFFF, 0x22262D), swatch: 0xD3D8E0)
        case .mint: return .init(canvas: .init(0xD9F4EE, 0x0C2021), card: .init(0xF7FFFD, 0x163032), swatch: 0x81DBCA)
        case .sky: return .init(canvas: .init(0xDDEBFF, 0x0E1B30), card: .init(0xF7FBFF, 0x192B43), swatch: 0x94C6FF)
        case .lilac: return .init(canvas: .init(0xEAE4FF, 0x1C172E), card: .init(0xFCFAFF, 0x2B2540), swatch: 0xBCA6FF)
        case .apricot: return .init(canvas: .init(0xFFE8D3, 0x281A13), card: .init(0xFFFBF5, 0x392820), swatch: 0xFFBD81)
        case .rose: return .init(canvas: .init(0xFFE2ED, 0x281623), card: .init(0xFFF9FC, 0x382536), swatch: 0xFFA9C6)
        case .sage: return .init(canvas: .init(0xE3F2D8, 0x142116), card: .init(0xFAFFF6, 0x213222), swatch: 0xACDA89)
        }
    }
}

struct WindowModePicker: View {
    @ObservedObject var store: DashboardStore
    var compact = false

    var body: some View {
        Picker("窗口外观", selection: Binding(get: { store.windowMode }, set: store.chooseWindowMode)) {
            ForEach(WindowMode.allCases, id: \.self) { mode in
                if compact {
                    Image(systemName: mode.symbol).accessibilityLabel(mode.name).help(mode.name).tag(mode)
                } else {
                    Text(mode.name).tag(mode)
                }
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .accessibilityLabel("窗口外观")
        .accessibilityValue(store.windowMode.name)
    }
}

struct BackgroundSelection: View {
    @ObservedObject var store: DashboardStore

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("背景色").fontWeight(.semibold)
                Text(store.backgroundTone.name).foregroundStyle(store.theme.palette.primary.color)
            }.font(.system(size: 12))
            HStack(spacing: 4) {
                ForEach(BackgroundTone.allCases, id: \.self) { tone in
                    let selected = store.backgroundTone == tone
                    let sample = tone.colors(for: store.theme)
                    Button { store.chooseBackground(tone) } label: {
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: AccentPair.rgb(sample.swatch)))
                                .frame(height: 24)
                                .overlay {
                                    if tone == .theme || selected {
                                        Image(systemName: tone == .theme ? "link" : "checkmark")
                                            .font(.system(size: 11, weight: .bold)).foregroundStyle(.black.opacity(0.8))
                                    }
                                }
                                .padding(3)
                                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(selected ? store.theme.palette.primary.color : .clear, lineWidth: 1.5))
                            Text(tone.name).font(.system(size: 11, weight: selected ? .bold : .medium))
                        }
                        .frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(tone == .theme ? "背景跟随主窗口主题变化" : "固定使用" + tone.name + "背景")
                    .accessibilityLabel("背景色，" + tone.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}

struct ThemeSelection: View {
    @ObservedObject var store: DashboardStore
    let menu: Bool
    var compact = false
    private var selection: MonitorTheme { menu ? store.menuTheme : store.theme }
    private var following: Bool { menu && store.menuOverride == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(menu ? "菜单栏主题" : "主窗口主题").fontWeight(.semibold)
                Text(selection.name).foregroundStyle(selection.palette.primary.color)
                Spacer()
                if menu {
                    Button { store.chooseTheme(nil, menu: true) } label: {
                        Label(following ? "已跟随主窗" : "跟随主窗", systemImage: "link")
                            .foregroundStyle(following ? selection.palette.primary.color : MonitorInk.muted)
                    }
                    .buttonStyle(.plain)
                    .help("清除菜单栏单独配色，跟随主窗口主题")
                }
            }.font(.system(size: compact ? 11 : 12))
            HStack(spacing: compact ? 6 : 8) {
                ForEach(MonitorTheme.allCases, id: \.self) { theme in
                    let active = theme == selection
                    let palette = theme.palette
                    Button {
                        store.chooseTheme(theme, menu: menu)
                    } label: {
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(LinearGradient(colors: [Color(nsColor: palette.primary.bright),
                                                             Color(nsColor: palette.secondary.bright)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(height: compact ? 20 : 24)
                                .overlay {
                                    if active {
                                        Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy))
                                            .foregroundStyle(Color.black.opacity(0.82))
                                    }
                                }
                                .padding(3)
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(active ? palette.primary.color : .clear, lineWidth: 1.5))
                            if !compact {
                                Text(theme.name).font(.system(size: 11, weight: active ? .bold : .medium))
                            }
                        }
                        .frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(theme.name)
                    .accessibilityLabel((menu ? "菜单栏主题，" : "主窗口主题，") + theme.name)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }
    }
}
