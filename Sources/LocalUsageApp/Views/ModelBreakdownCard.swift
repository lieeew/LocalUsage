import SwiftUI
import LocalUsageCore

/// Per-model usage table with click-to-sort column headers and an inline share bar.
struct ModelBreakdownCard: View {
    let models: [ModelUsageRecord]
    var onConfigureRates: (() -> Void)? = nil

    @Environment(\.appLanguage) private var language
    @State private var sortKey: SortKey = .cost

    private var t: L10n { L10n(language) }

    enum SortKey {
        case requests, input, output, cacheRead, cacheWrite, total, cost
    }

    /// Events without a decodable model name still count toward totals, but get no row of their own.
    private var visibleModels: [ModelUsageRecord] {
        models.filter { $0.model != AntigravityGenerationEvent.unknownModel }
    }

    private var sortedModels: [ModelUsageRecord] {
        visibleModels.sorted { lhs, rhs in
            let l = sortValue(lhs), r = sortValue(rhs)
            if l != r { return l > r }
            return lhs.tokens.total > rhs.tokens.total
        }
    }

    /// Bar length follows cost when any model is priced, otherwise total tokens.
    private var usesCostForShare: Bool {
        visibleModels.contains { $0.hasCost && $0.costUSD > 0 }
    }

    private var shareMax: Double {
        let values = visibleModels.map { usesCostForShare ? $0.costUSD : Double($0.tokens.total) }
        return max(values.max() ?? 0, 1e-9)
    }

    private func sortValue(_ m: ModelUsageRecord) -> Double {
        switch sortKey {
        case .requests: return Double(m.requestCount)
        case .input: return Double(m.tokens.input)
        case .output: return Double(m.tokens.output)
        case .cacheRead: return Double(m.tokens.cacheRead)
        case .cacheWrite: return Double(m.tokens.cacheWrite)
        case .total: return Double(m.tokens.total)
        case .cost: return m.hasCost ? m.costUSD : -1
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(t.modelBreakdownTitle)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(BrandPalette.textPrimary)
                Spacer()
                if let onConfigureRates, visibleModels.contains(where: { !$0.isPriced && $0.model != "cursor-estimated" }) {
                    Button(t.configureUnpricedRates, action: onConfigureRates)
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.orange)
                }
            }

            if visibleModels.isEmpty {
                Text(t.noModelsInRange)
                    .font(.system(size: 12))
                    .foregroundStyle(BrandPalette.labelMuted)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    headerRow
                        .padding(.bottom, 8)

                    Divider().overlay(BrandPalette.ink(0.08))

                    ForEach(sortedModels) { m in
                        row(m)
                        Divider().overlay(BrandPalette.ink(0.05))
                    }
                }
            }
        }
        .padding(16)
        .cardStyle(cornerRadius: 14)
    }

    private var headerRow: some View {
        HStack {
            Text(t.tableHeaderModel).frame(maxWidth: .infinity, alignment: .leading)
            headerButton(t.tableHeaderReqs, key: .requests, width: 52)
            headerButton(t.tokenInput, key: .input, width: 66)
            headerButton(t.tokenOutput, key: .output, width: 66)
            headerButton(t.tableHeaderCacheRead, key: .cacheRead, width: 70)
            headerButton(t.tableHeaderCacheWrite, key: .cacheWrite, width: 70)
            headerButton(t.tableHeaderTotal, key: .total, width: 72)
            headerButton(t.tableHeaderCost, key: .cost, width: 84)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(BrandPalette.labelMuted)
    }

    private func headerButton(_ title: String, key: SortKey, width: CGFloat) -> some View {
        Button {
            sortKey = key
        } label: {
            HStack(spacing: 2) {
                Text(title).lineLimit(1)
                if sortKey == key {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                }
            }
            .foregroundStyle(sortKey == key ? BrandPalette.textPrimary : BrandPalette.labelMuted)
            .frame(width: width, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func row(_ m: ModelUsageRecord) -> some View {
        let shareValue = usesCostForShare ? m.costUSD : Double(m.tokens.total)
        let fraction = min(1, max(0, shareValue / shareMax))

        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(m.model)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(BrandPalette.textPrimary)
                        .lineLimit(1)
                    if !m.isPriced {
                        Text(t.unpricedBadge)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }
                GeometryReader { geo in
                    Capsule()
                        .fill(BrandPalette.overviewTeal.opacity(0.55))
                        .frame(width: max(2, geo.size.width * fraction))
                }
                .frame(height: 3)
                .frame(maxWidth: 220, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(m.requestCount)")
                .frame(width: 52, alignment: .trailing)
            Text(UsageFormat.compactTokens(m.tokens.input))
                .frame(width: 66, alignment: .trailing)
            Text(UsageFormat.compactTokens(m.tokens.output))
                .frame(width: 66, alignment: .trailing)
            Text(UsageFormat.compactTokens(m.tokens.cacheRead))
                .frame(width: 70, alignment: .trailing)
            Text(UsageFormat.compactTokens(m.tokens.cacheWrite))
                .frame(width: 70, alignment: .trailing)
            Text(UsageFormat.compactTokens(m.tokens.total))
                .fontWeight(.semibold)
                .foregroundStyle(BrandPalette.textPrimary)
                .frame(width: 72, alignment: .trailing)
            Text(m.hasCost ? UsageFormat.cost(m.costUSD) : "—")
                .fontWeight(.semibold)
                .foregroundStyle(m.hasCost ? BrandPalette.overviewTeal : BrandPalette.labelMuted)
                .frame(width: 84, alignment: .trailing)
        }
        .font(.system(size: 11.5).monospacedDigit())
        .foregroundStyle(BrandPalette.ink(0.84))
        .padding(.vertical, 7)
    }
}
