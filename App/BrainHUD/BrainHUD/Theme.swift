import SwiftUI

enum HUD {
    static let base = Color(red: 11/255, green: 15/255, blue: 25/255)
    static let surface = Color(red: 30/255, green: 41/255, blue: 59/255)
    static let cyan = Color(red: 6/255, green: 182/255, blue: 212/255)
    static let amber = Color(red: 245/255, green: 158/255, blue: 11/255)
    static let coral = Color(red: 244/255, green: 63/255, blue: 94/255)
    static let white = Color(red: 248/255, green: 250/255, blue: 252/255)
    static let subdued = Color(red: 148/255, green: 163/255, blue: 184/255)

    static func tint(_ score: Double) -> Color {
        if score >= 80 { return cyan }
        if score >= 50 { return amber }
        return coral
    }
}

struct HUDCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HUD.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.07)))
    }
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(HUD.base)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 17)
            .background(HUD.cyan.opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.65 : 1), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct HUDBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HUD.base.ignoresSafeArea())
            .foregroundStyle(HUD.white)
            .preferredColorScheme(.dark)
            .tint(HUD.cyan)
    }
}

extension View {
    func hudBackground() -> some View { modifier(HUDBackground()) }
}
