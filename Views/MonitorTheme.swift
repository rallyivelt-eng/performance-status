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
