import ShizumiLocalization
import SwiftUI

// Status is always an icon and a word; colour only reinforces them.
// These views know nothing about the domain: callers pass the icon, the word and the colour.

/// Icon and name of a status, in one line. The colour goes on the icon only, so the word keeps text contrast.
/// The font comes from the context.
public struct StatusBadge: View {
    let title: String
    let systemImage: String
    let tint: Color

    public init(_ title: String, systemImage: String, tint: Color) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
    }

    public var body: some View {
        Label {
            Text(title).lineLimit(1)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tint)
        }
    }
}

/// One of the compact indicators at the top of a work screen.
public struct MetricTile: View {
    let title: String
    let value: Int
    let systemImage: String
    let tint: Color
    let isSelected: Bool

    public init(_ title: String, value: Int, systemImage: String, tint: Color, isSelected: Bool = false) {
        self.title = title
        self.value = value
        self.systemImage = systemImage
        self.tint = tint
        self.isSelected = isSelected
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Label {
                Text(title).foregroundStyle(.szSecondary)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(tint)
            }
            .font(.szMeta)
            Text(value, format: .number)
                .font(.szMetric)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .background(
            isSelected ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.5)),
            in: .rect(cornerRadius: Radius.card)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value)")
    }
}

/// A one-line message with an optional action, for problems the person can do something about.
public struct InlineNotice: View {
    let message: String
    let systemImage: String
    let actionTitle: String?
    let action: () -> Void

    public init(
        _ message: String, systemImage: String = "exclamationmark.triangle", actionTitle: String? = nil,
        action: @escaping () -> Void = {}
    ) {
        self.message = message
        self.systemImage = systemImage
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            Label(message, systemImage: systemImage)
                .font(.szMeta)
            Spacer()
            if let actionTitle {
                Button(actionTitle, action: action).controlSize(.small).accessibilityIdentifier("notice-action")
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .background(.yellow.opacity(0.14), in: .rect(cornerRadius: Radius.control))
    }
}

/// Label of a filter menu. Says the filter name, and how many values are chosen when it is active.
public struct FilterChip: View {
    let title: String
    let activeCount: Int

    public init(_ title: String, activeCount: Int) {
        self.title = title
        self.activeCount = activeCount
    }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            Text(title)
            if activeCount > 0 {
                Text(activeCount, format: .number)
                    .font(.szMeta.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 5)
                    .background(.tint.opacity(0.2), in: .capsule)
            }
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(activeCount > 0 ? L("{1}, {2} selecionados", title, activeCount) : title)
    }
}

/// Lays children out in rows and wraps to the next row when the width runs out.
public struct FlowLayout: Layout {
    let spacing: CGFloat

    public init(spacing: CGFloat = Spacing.m) {
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, point) in zip(subviews, arrange(subviews, width: bounds.width).points) {
            subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var points: [CGPoint] = []
        var (x, y, rowHeight, widest): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                (x, y, rowHeight) = (0, y + rowHeight + spacing / 2, 0)
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, widest, y + rowHeight)
    }
}

/// Form rows keep the system layout; only the value takes the secondary token. The system colour for
/// values measured 3.9:1 on the grouped form background in light mode, below the 4.5:1 floor.
public struct SZLabeledContentStyle: LabeledContentStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            configuration.content.foregroundStyle(.szSecondary)
        } label: {
            configuration.label
        }
        // Back to the system style inside, or this style would call itself.
        .labeledContentStyle(.automatic)
    }
}

extension LabeledContentStyle where Self == SZLabeledContentStyle {
    public static var pos: SZLabeledContentStyle { SZLabeledContentStyle() }
}
