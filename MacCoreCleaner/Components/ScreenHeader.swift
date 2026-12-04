import SwiftUI

struct ScreenHeader: View {
    let item: NavItem
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            IconTile(systemName: item.systemImage, tint: AppColor.primary, size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundStyle(AppColor.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Text(item.subtitle)
                    .font(.mcCaption)
                    .foregroundStyle(AppColor.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
        }
        .padding(.horizontal, Theme.Spacing.outer)
        .padding(.top, 18).padding(.bottom, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Rectangle().fill(AppColor.divider.opacity(0.4)).frame(height: 0.5) }
    }
}
