import SwiftUI
import LocalUsageCore

struct SettingsView: View {
    @Bindable var store: UsageStore

    @State private var newModelName: String = ""
    @State private var newInputRate: String = "2.5"
    @State private var newOutputRate: String = "15.0"
    @State private var newCacheReadRate: String = "0.25"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("设置与多账号目录管理")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                        Text("全部用量数据仅在本机扫描分析；定价默认使用本地快照，仅在手动点击更新定价时联网拉取")
                            .font(.system(size: 11.5))
                            .foregroundStyle(BrandPalette.labelMuted)
                    }
                    Spacer()
                }

                if let msg = store.statusMessage {
                    HStack {
                        Image(systemName: "info.circle.fill").foregroundStyle(BrandPalette.overviewTeal)
                        Text(msg).font(.system(size: 12)).foregroundStyle(.white)
                        Spacer()
                        Button("关闭") { store.statusMessage = nil }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundStyle(BrandPalette.labelMuted)
                    }
                    .padding(10)
                    .background(BrandPalette.overviewTeal.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                }

                sourcesSection
                generalSection
                cursorCSVSection
                onlinePricingSection
                customPricingSection
            }
            .padding(22)
        }
    }

    private var sourcesSection: some View {
        settingsCard(title: "账号与本地目录（Claude / AGY / Cursor）") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Button {
                        store.addCustomSource(provider: .claude)
                    } label: {
                        Label("添加 Claude 目录", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        store.addCustomSource(provider: .antigravity)
                    } label: {
                        Label("添加 AGY 目录", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        store.rediscoverSources()
                    } label: {
                        Label("重新自动发现", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()
                }

                ForEach($store.config.sources) { $source in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $source.isEnabled)
                            .labelsHidden()
                            .onChange(of: source.isEnabled) { _, _ in
                                store.saveConfigAndRefresh()
                            }

                        Image(systemName: BrandPalette.symbol(for: source.provider))
                            .foregroundStyle(BrandPalette.color(for: source.provider))
                            .frame(width: 18)

                        VStack(alignment: .leading, spacing: 2) {
                            TextField("显示名称", text: $source.displayName)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .onSubmit { store.saveConfigAndRefresh() }

                            Text(source.path)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(BrandPalette.labelMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        Button {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: DateUtils.expandTilde(source.path))
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 12))
                                .foregroundStyle(BrandPalette.labelMuted)
                        }
                        .buttonStyle(.plain)
                        .help("在 Finder 中打开目录")

                        if !source.isAutoDiscovered {
                            Button(role: .destructive) {
                                store.removeSource(id: source.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.red.opacity(0.8))
                            }
                            .buttonStyle(.plain)
                            .help("移除此自定义目录")
                        }
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private var generalSection: some View {
        settingsCard(title: "常规") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("自动刷新频率")
                        .font(.system(size: 13))
                        .foregroundStyle(.white)
                    Spacer()
                    Picker("自动刷新频率", selection: $store.config.refreshIntervalSeconds) {
                        Text("每 30 秒").tag(30)
                        Text("每 60 秒").tag(60)
                        Text("每 5 分钟").tag(300)
                        Text("仅手动刷新").tag(0)
                    }
                    .labelsHidden()
                    .frame(width: 160)
                    .onChange(of: store.config.refreshIntervalSeconds) { _, _ in
                        store.saveConfigAndRefresh()
                    }
                }

                Divider().overlay(Color.white.opacity(0.06))

                Toggle(isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { store.setLaunchAtLogin($0) }
                )) {
                    Text("登录 macOS 时自动启动 LocalUsage")
                        .font(.system(size: 13))
                        .foregroundStyle(.white)
                }
            }
        }
    }

    private var cursorCSVSection: some View {
        settingsCard(title: "Cursor 离线 CSV 账单导入（可选）") {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("从 Cursor 官网 Dashboard 导出 Usage Events CSV 后，可在此本地导入以获得精确账单费用与 Token。")
                        .font(.system(size: 12))
                        .foregroundStyle(BrandPalette.labelMuted)
                    Text("支持多次增量导入，自动去重合并，全程不发网络请求。")
                        .font(.system(size: 11))
                        .foregroundStyle(BrandPalette.labelMuted.opacity(0.8))
                }
                Spacer()
                Button("导入 CSV...") {
                    store.importCursorCSV()
                }
                .buttonStyle(.borderedProminent)
                .tint(BrandPalette.cursorAccent)
                .controlSize(.small)

                Button("清空缓存", role: .destructive) {
                    store.clearCursorCSVCache()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var onlinePricingSection: some View {
        let meta = store.pricingMetadata
        let modeText = meta.isUsingCachedCatalog ? "本地在线缓存" : "内置随包快照"
        let sourceText = meta.sources.isEmpty ? "LiteLLM" : meta.sources.joined(separator: " + ")
        let updatedText = meta.updatedAt ?? "内置基线版本"

        return settingsCard(title: "在线模型定价同步（按需手动更新）") {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前状态：\(modeText) · 收录 \(meta.modelCount) 个模型（\(sourceText)）")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white)
                    Text("快照时间：\(updatedText) · 平时严格离线扫描，仅在点击右侧按钮时拉取 GitHub Action 每日聚合的 LiteLLM + models.dev 最新价格")
                        .font(.system(size: 11))
                        .foregroundStyle(BrandPalette.labelMuted)
                }

                Spacer(minLength: 10)

                Button {
                    Task { await store.syncOnlinePricing() }
                } label: {
                    HStack(spacing: 5) {
                        if store.isSyncingPricing {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        Text(store.isSyncingPricing ? "更新中..." : "立即更新定价")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(BrandPalette.overviewTeal)
                .controlSize(.small)
                .disabled(store.isSyncingPricing)

                if meta.isUsingCachedCatalog {
                    Button("恢复内置默认") {
                        store.resetCachedPricing()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isSyncingPricing)
                }
            }
        }
    }

    private var customPricingSection: some View {
        settingsCard(title: "自定义模型本地单价（USD / 百万 Token）") {
            VStack(alignment: .leading, spacing: 12) {
                Text("为尚未公开定价的新模型（如 gemini-4-neon、gemini-4-hydrogen）设置本地参考单价后，将自动计入费用卡片与费用消耗曲线。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(BrandPalette.labelMuted)

                if !store.unpricedDiscoveredModels.isEmpty {
                    HStack(spacing: 6) {
                        Text("已发现未定价模型：")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        ForEach(store.unpricedDiscoveredModels, id: \.self) { m in
                            Button(m) {
                                newModelName = m
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("模型名 (如 gemini-4-neon)", text: $newModelName)
                        .textFieldStyle(.roundedBorder)
                    TextField("Input $/M", text: $newInputRate)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 85)
                    TextField("Output $/M", text: $newOutputRate)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 85)
                    TextField("CacheR $/M", text: $newCacheReadRate)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 85)
                    Button("保存单价") {
                        guard let inp = Double(newInputRate),
                              let out = Double(newOutputRate)
                        else { return }
                        let cr = Double(newCacheReadRate) ?? (inp * 0.1)
                        store.upsertCustomRate(CustomModelRate(
                            model: newModelName,
                            inputPerMillion: inp,
                            outputPerMillion: out,
                            cacheWritePerMillion: inp,
                            cacheReadPerMillion: cr
                        ))
                        newModelName = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newModelName.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                ForEach(store.config.customRates) { rate in
                    HStack {
                        Text(rate.model)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                        Spacer()
                        Text(String(format: "In $%.2f · Out $%.2f · CacheR $%.2f /M", rate.inputPerMillion, rate.outputPerMillion, rate.cacheReadPerMillion))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(BrandPalette.labelMuted)
                        Button(role: .destructive) {
                            store.deleteCustomRate(model: rate.model)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.red.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(8)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.12, green: 0.115, blue: 0.11).opacity(0.95))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(BrandPalette.cardBorder, lineWidth: 1)
        )
    }
}
