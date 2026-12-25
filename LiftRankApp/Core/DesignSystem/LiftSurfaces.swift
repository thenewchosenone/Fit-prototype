import SwiftUI

struct BrandLogoMark: View {
    var body: some View {
        BrandLogoGlyph()
            .fill(Color.liftLime)
            .background(Color(red: 0.005, green: 0.035, blue: 0.09))
            .aspectRatio(1, contentMode: .fit)
            .accessibilityLabel("Lift Rivals logo")
    }
}

private struct BrandLogoGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 1024
        var path = Path()
        for (x, y, width, height) in [
            (188.0, 422.0, 47.0, 180.0), (255, 369, 59, 285),
            (314, 489, 396, 47), (710, 369, 59, 285), (789, 422, 47, 180)
        ] {
            path.addRoundedRect(in: CGRect(x: rect.minX + x * scale, y: rect.minY + y * scale,
                                           width: width * scale, height: height * scale),
                                cornerSize: CGSize(width: 7 * scale, height: 7 * scale))
        }
        for points in [
            [(363.0, 406.0), (512, 255), (661, 406), (661, 472), (613, 472), (512, 369), (412, 472), (363, 472)],
            [(363.0, 703.0), (512, 553), (661, 703), (661, 771), (613, 771), (512, 668), (412, 771), (363, 771)]
        ] {
            path.move(to: CGPoint(x: rect.minX + points[0].0 * scale, y: rect.minY + points[0].1 * scale))
            for point in points.dropFirst() {
                path.addLine(to: CGPoint(x: rect.minX + point.0 * scale, y: rect.minY + point.1 * scale))
            }
            path.closeSubpath()
        }
        return path
    }
}

struct AppBackground<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ZStack {
            Color.liftBackground
                .ignoresSafeArea()
            content
        }
        .foregroundStyle(Color.liftText)
        .tint(Color.liftAccentText)
    }
}

struct LiftCard<Content: View>: View {
    let content: Content
    let padding: CGFloat
    let radius: CGFloat

    init(
        padding: CGFloat = 16,
        radius: CGFloat = LiftDesign.cardRadius,
        @ViewBuilder content: () -> Content
    ) {
        self.content = content()
        self.padding = padding
        self.radius = radius
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.liftCard)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.liftSurfaceBorder, lineWidth: 1)
            }
    }
}

struct ProfileAvatar: View {
    let profile: UserProfile
    var size: CGFloat = 44
    var accent: Color? = nil
    @State private var loadedThumbnail: (path: String, image: UIImage)?

    private var localImage: UIImage? {
        let image = LocalProfilePhotoStore.shared.cachedThumbnail(for: profile.avatarPath)
            ?? (loadedThumbnail?.path == profile.avatarPath ? loadedThumbnail?.image : nil)
        guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }

    var body: some View {
        ZStack {
            if let image = localImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Circle()
                    .fill((accent ?? Color.liftLime).opacity(0.16))
                Image(systemName: profile.profileImageName)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(accent ?? Color.liftAccentText)
                    .padding(size * 0.18)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityLabel("\(profile.displayName) profile photo")
        .task(id: profile.avatarPath) {
            guard let path = profile.avatarPath else { loadedThumbnail = nil; return }
            let image = await LocalProfilePhotoStore.shared.loadThumbnail(for: path)
            guard !Task.isCancelled else { return }
            loadedThumbnail = image.map { (path, $0) }
        }
    }
}

struct VerificationBadge: View {
    let evidenceStatus: LiftEvidenceStatus
    let compact: Bool

    init(evidenceStatus: LiftEvidenceStatus, compact: Bool = false) {
        self.evidenceStatus = evidenceStatus
        self.compact = compact
    }
    init(status: VerificationStatus) {
        self.evidenceStatus = status == .selfReported ? .selfReported : .videoBacked
        self.compact = false
    }
    init(status: VerificationStatus, compact: Bool) {
        self.evidenceStatus = status == .selfReported ? .selfReported : .videoBacked
        self.compact = compact
    }

    private var compactSymbol: String {
        evidenceStatus.evidenceMetricSymbol
    }

    private var compactLabel: String {
        evidenceStatus.displayName
    }

    private var compactTint: Color {
        evidenceStatus.evidenceMetricTint
    }

    var color: Color {
        evidenceStatus.evidenceMetricTint
    }

    var body: some View {
        Label(
            compactLabel,
            systemImage: compactSymbol
        )
        .font(compact ? .system(size: 10, weight: .bold) : .caption2.weight(.bold))
        .padding(.horizontal, compact ? 8 : 9)
        .padding(.vertical, compact ? 3 : 6)
        .frame(minHeight: compact ? 24 : nil)
        .background(compactTint.opacity(0.13))
        .foregroundStyle(compactTint)
        .clipShape(Capsule())
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Evidence: \(compactLabel)")
    }
}

extension LiftEvidenceStatus {
    var evidenceMetricSymbol: String {
        switch self {
        case .videoBacked: "video.fill"
        case .selfReported: "person.fill"
        case .unavailable: "questionmark.circle"
        }
    }

    var evidenceMetricValue: String {
        displayName
    }

    var evidenceMetricSubtitle: String {
        switch self {
        case .videoBacked: "Your uploaded video is available from your profile."
        case .selfReported: "This lift is saved, but no playable video is attached."
        case .unavailable: "Your lift is saved. Its evidence status couldn’t be displayed."
        }
    }

    var evidenceMetricTint: Color {
        self == .videoBacked ? Color.liftGreen : Color.liftMuted
    }
}

enum LiftTimeFormatter {
    static func relativeNoSeconds(from date: Date, now: Date = .now) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "Just now" }

        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min ago" }

        let hours = minutes / 60
        if hours < 24 { return "\(hours) hr ago" }

        let days = hours / 24
        if days < 7 { return "\(days)d ago" }

        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func shortMonthAndYear(_ date: Date) -> String {
        date.formatted(.dateTime.month(.wide).year())
    }

    static func shortDateTime(_ date: Date) -> String {
        date.formatted(date: .complete, time: .shortened)
    }

    static func shortDateNoTime(_ date: Date) -> String {
        date.formatted(date: .complete, time: .omitted)
    }

    static func shortDateCompactTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func relative(_ date: Date, wide: Bool = false) -> String {
        return wide
            ? date.formatted(.relative(presentation: .named))
            : date.formatted(.relative(presentation: .named, unitsStyle: .narrow))
    }
}

struct SectionHeader: View {
    let title: String
    var eyebrow: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let eyebrow {
                    Text(eyebrow.uppercased())
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(Color.liftAccentText)
                }
                Text(title)
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Color.liftTextPrimary)
            }
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.liftAccentText)
                    .padding(.horizontal, 12)
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
                    .background(Color.liftLime.opacity(0.13))
                    .clipShape(Capsule())
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct CompactSectionHeader: View {
    let title: String
    var eyebrow: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let eyebrow {
                    Text(eyebrow.uppercased())
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(Color.liftAccentText)
                }
                Text(title)
                    .font(LiftTypography.sectionTitle)
                    .foregroundStyle(Color.liftTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.liftAccentText)
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct DashboardCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.liftCard)
            .clipShape(RoundedRectangle(cornerRadius: LiftDesign.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LiftDesign.cardRadius, style: .continuous)
                    .stroke(Color.liftSurfaceBorder, lineWidth: 1)
            }
    }
}

struct MetricCard: View {
    @ScaledMetric(relativeTo: .largeTitle) private var valueFontSize = 56.0
    let title: String
    let value: String
    let subtitle: String
    var symbolName = "chart.bar.fill"
    var tint = Color.liftAccentText

    var body: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: symbolName)
                        .foregroundStyle(tint)
                    Text(title)
                        .font(.caption2.weight(.bold))
                        .tracking(0.4)
                        .foregroundStyle(Color.liftTextSecondary)
                    Spacer()
                }
                Text(value)
                    .font(.system(size: valueFontSize, weight: .bold))
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(Color.liftTextPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Color.liftTextSecondary)
                    .lineLimit(2)
            }
        }
    }
}

struct LiftEmptyState: View {
    let title: String
    let message: String
    var symbolName = "tray"
    var actionTitle: String?
    var action: (() -> Void)?
    var compact = false

    @ViewBuilder
    var body: some View {
        if compact {
            HStack(spacing: 12) {
                emptyStateIcon(size: 38, font: .subheadline.weight(.semibold))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(LiftTypography.rowEmphasis)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(Color.liftTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .font(LiftTypography.compactEmphasis)
                        .foregroundStyle(Color.liftAccentText)
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                }
            }
            .padding(14)
            .background(Color.liftCard)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.liftSurfaceBorder, lineWidth: 1)
            )
        } else {
            VStack(spacing: 10) {
                emptyStateIcon(size: 48, font: .title2.weight(.semibold))
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Color.liftTextSecondary)
                    .multilineTextAlignment(.center)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.liftAccentText)
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(24)
            .background(Color.liftCard)
            .clipShape(RoundedRectangle(cornerRadius: LiftDesign.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: LiftDesign.cardRadius, style: .continuous)
                    .stroke(Color.liftSurfaceBorder, lineWidth: 1)
            )
            .accessibilityElement(children: .combine)
        }
    }

    private func emptyStateIcon(size: CGFloat, font: Font) -> some View {
        Image(systemName: symbolName)
            .font(font)
            .foregroundStyle(Color.liftAccentText)
            .frame(width: size, height: size)
            .background(Color.liftLime.opacity(0.14))
            .clipShape(Circle())
    }
}

struct LiftSheetHeader: View {
    let title: String
    var subtitle: String?
    var close: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.liftTextPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.liftTextSecondary)
                }
            }
            Spacer()
            if let close {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.title3)
                        .foregroundStyle(Color.liftAccentText)
                        .frame(width: 44, height: 44)
                        .background(Color.liftCard)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.liftSurfaceBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
    }
}

extension View {
    func liftSurface(
        radius: CGFloat = LiftDesign.cardRadius,
        raised: Bool = false
    ) -> some View {
        modifier(_LiftSurfaceModifier(radius: radius, raised: raised))
    }
}

private struct _LiftSurfaceModifier: ViewModifier {
    let radius: CGFloat
    let raised: Bool

    func body(content: Content) -> some View {
        content
            .background(raised ? Color.liftCardRaised : Color.liftCard)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.liftSurfaceBorder, lineWidth: 1)
            }
    }
}
