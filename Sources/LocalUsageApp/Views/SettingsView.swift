import SwiftUI
import LocalUsageCore

struct SettingsView: View {
    @Bindable var store: UsageStore
    @Environment(\.dailyReportScheduler) private var dailyReportScheduler

    @State private var newModelName: String = ""
    @State private var newInputRate: String = "2.5"
    @State private var newOutputRate: String = "15.0"
    @State private var newCacheReadRate: String = "0.25"
    @State private var isCustomInterval: Bool = false

    var body: some View {
        let t = store.l10n
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.settingsTitle)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(BrandPalette.textPrimary)
                        Text(t.settingsSubtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(BrandPalette.labelMuted)
                    }
                    Spacer()
                }

                generalSection
                dailyReportSection
                sourcesSection
                cacheSection
                cursorCSVSection
                onlinePricingSection
                customPricingSection
            }
            .padding(22)
        }
    }

    private var sourcesSection: some View {
        let t = store.l10n
        return settingsCard(title: t.sourcesSectionTitle) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Button {
                        store.addCustomSource(provider: .claude)
                    } label: {
                        Label(t.addClaudeDir, systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        store.addCustomSource(provider: .codex)
                    } label: {
                        Label(t.addCodexDir, systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        store.addCustomSource(provider: .antigravity)
                    } label: {
                        Label(t.addAGYDir, systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        store.rediscoverSources()
                    } label: {
                        Label(t.rediscoverButton, systemImage: "magnifyingglass")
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

                        ProviderIconView(provider: source.provider, size: 16)
                            .frame(width: 18, height: 18)

                        VStack(alignment: .leading, spacing: 2) {
                            TextField(t.displayNamePlaceholder, text: $source.displayName)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(BrandPalette.textPrimary)
                                .onSubmit { store.saveConfigAndRefresh() }

                            Text(abbreviatePath(source.path))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(BrandPalette.labelMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        if source.readsAccountLimits, !store.quotaAccessBlocked {
                            AccountLoginControl(store: store, source: source, offersSignOut: true)
                                .fixedSize()
                        }

                        if source.provider.hasAccountLimits, source.isEnabled {
                            Toggle(t.showAccountLimitsToggle, isOn: $source.showsAccountLimits)
                                .toggleStyle(.checkbox)
                                .controlSize(.small)
                                .help(t.showAccountLimitsHelp)
                                .onChange(of: source.showsAccountLimits) { _, _ in
                                    store.accountLimitsVisibilityChanged(source)
                                }
                        }

                        Button {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: DateUtils.expandTilde(source.path))
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 12))
                                .foregroundStyle(BrandPalette.labelMuted)
                        }
                        .buttonStyle(.plain)
                        .help(t.showInFinderHelp)

                        if !source.isAutoDiscovered {
                            Button(role: .destructive) {
                                store.removeSource(id: source.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.red.opacity(0.8))
                            }
                            .buttonStyle(.plain)
                            .help(t.removeCustomDirHelp)
                        }
                    }
                    .padding(10)
                    .background(BrandPalette.ink(0.04), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private var generalSection: some View {
        let t = store.l10n
        return settingsCard(title: t.generalSectionTitle) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(t.languageLabel)
                        .font(.system(size: 13))
                        .foregroundStyle(BrandPalette.textPrimary)
                    Spacer()
                    Picker(t.languageLabel, selection: $store.config.language) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.nativeDisplayName).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                    .onChange(of: store.config.language) { _, _ in
                        store.saveConfigOnly()
                    }
                }

                Divider().overlay(BrandPalette.ink(0.06))

                HStack {
                    Text(t.appearanceLabel)
                        .font(.system(size: 13))
                        .foregroundStyle(BrandPalette.textPrimary)
                    Spacer()
                    Picker(t.appearanceLabel, selection: $store.config.appearance) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(t.appearanceName(appearance)).tag(appearance)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                    .onChange(of: store.config.appearance) { _, _ in
                        store.saveConfigOnly()
                    }
                }

                Divider().overlay(BrandPalette.ink(0.06))

                VStack(alignment: .trailing, spacing: 8) {
                    HStack {
                        Text(t.refreshIntervalLabel)
                            .font(.system(size: 13))
                            .foregroundStyle(BrandPalette.textPrimary)
                        Spacer()
                        Picker(t.refreshIntervalLabel, selection: refreshIntervalSelection) {
                            Text(t.every30Seconds).tag(30)
                            Text(t.every60Seconds).tag(60)
                            Text(t.every5Minutes).tag(300)
                            Text(t.every15Minutes).tag(900)
                            Text(t.every30Minutes).tag(1800)
                            Text(t.every1Hour).tag(3600)
                            Text(t.every6Hours).tag(21_600)
                            Text(t.every12Hours).tag(43_200)
                            Text(t.every24Hours).tag(86_400)
                            Divider()
                            Text(t.customInterval).tag(Self.customIntervalTag)
                            Text(t.manualOnly).tag(0)
                        }
                        .labelsHidden()
                        .frame(width: 180)
                        .onChange(of: store.config.refreshIntervalSeconds) { _, _ in
                            store.saveConfigAndRefresh()
                        }
                    }

                    if showsCustomInterval {
                        HStack(spacing: 6) {
                            Text(t.customIntervalHint)
                                .font(.system(size: 11))
                                .foregroundStyle(BrandPalette.labelMuted)
                            Spacer()
                            TextField("", value: customIntervalMinutes, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 70)
                            Stepper("", value: customIntervalMinutes, in: Self.customMinutesRange)
                                .labelsHidden()
                            Text(t.customIntervalMinutesLabel)
                                .font(.system(size: 12))
                                .foregroundStyle(BrandPalette.textPrimary)
                        }
                    }
                }

                Divider().overlay(BrandPalette.ink(0.06))

                Toggle(isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { store.setLaunchAtLogin($0) }
                )) {
                    Text(t.launchAtLoginLabel)
                        .font(.system(size: 13))
                        .foregroundStyle(BrandPalette.textPrimary)
                }

                Toggle(isOn: $store.config.showMenuBarExtra) {
                    Text(t.showMenuBarLabel)
                        .font(.system(size: 13))
                        .foregroundStyle(BrandPalette.textPrimary)
                }
                .onChange(of: store.config.showMenuBarExtra) { _, _ in
                    store.saveConfigOnly()
                }

                if store.config.showMenuBarExtra {
                    HStack {
                        Text(t.menuBarMetricLabel)
                            .font(.system(size: 13))
                            .foregroundStyle(BrandPalette.textPrimary)
                        Spacer()
                        Picker(t.menuBarMetricLabel, selection: $store.config.menuBarMetric) {
                            ForEach(MenuBarMetric.allCases) { metric in
                                Text(t.menuBarMetricName(metric)).tag(metric)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 140)
                        .onChange(of: store.config.menuBarMetric) { _, _ in
                            store.saveConfigOnly()
                        }
                    }
                }
            }
        }
    }

    private var dailyReportSection: some View {
        let t = store.l10n
        return settingsCard(title: t.dailyReportSectionTitle) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: $store.config.dailyReportEnabled) {
                    Text(t.dailyReportEnableLabel)
                        .font(.system(size: 13))
                        .foregroundStyle(BrandPalette.textPrimary)
                }
                .onChange(of: store.config.dailyReportEnabled) { _, _ in
                    store.saveConfigOnly()
                }

                HStack {
                    Text(t.dailyReportTimeLabel)
                        .font(.system(size: 13))
                        .foregroundStyle(BrandPalette.textPrimary)
                    Spacer()
                    DatePicker(t.dailyReportTimeLabel, selection: dailyReportTime, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .datePickerStyle(.field)
                        .frame(width: 90)
                        .disabled(!store.config.dailyReportEnabled)
                        .onChange(of: store.config.dailyReportMinutes) { _, _ in
                            store.saveConfigOnly()
                        }
                }

                Text(t.dailyReportHint)
                    .font(.system(size: 11))
                    .foregroundStyle(BrandPalette.labelMuted)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button(t.dailyReportSendNow) {
                        Task { await dailyReportScheduler?.sendNow() }
                    }
                    Button(t.dailyReportOpen) {
                        store.showDailyReport()
                    }
                }
                .controlSize(.small)
            }
        }
    }

    /// Bridges the stored minutes-after-midnight to a `Date` for the time picker.
    private var dailyReportTime: Binding<Date> {
        Binding(
            get: {
                let minutes = store.config.dailyReportMinutes
                return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
                store.config.dailyReportMinutes = AppConfig.clampedDailyReportMinutes((comps.hour ?? 18) * 60 + (comps.minute ?? 0))
            }
        )
    }

    private static let customIntervalTag = -1
    private static let presetIntervals: Set<Int> = [0, 30, 60, 300, 900, 1800, 3600, 21_600, 43_200, 86_400]
    private static let customMinutesRange = 1...(AppConfig.maxRefreshIntervalSeconds / 60)

    private var showsCustomInterval: Bool {
        isCustomInterval || !Self.presetIntervals.contains(store.config.refreshIntervalSeconds)
    }

    private var refreshIntervalSelection: Binding<Int> {
        Binding(
            get: { showsCustomInterval ? Self.customIntervalTag : store.config.refreshIntervalSeconds },
            set: { newValue in
                if newValue == Self.customIntervalTag {
                    isCustomInterval = true
                    if store.config.refreshIntervalSeconds == 0 {
                        store.config.refreshIntervalSeconds = 3600
                    }
                } else {
                    isCustomInterval = false
                    store.config.refreshIntervalSeconds = newValue
                }
            }
        )
    }

    private var customIntervalMinutes: Binding<Int> {
        Binding(
            get: { max(1, store.config.refreshIntervalSeconds / 60) },
            set: { minutes in
                let clamped = min(max(minutes, Self.customMinutesRange.lowerBound), Self.customMinutesRange.upperBound)
                store.config.refreshIntervalSeconds = AppConfig.clampedRefreshInterval(clamped * 60)
            }
        )
    }

    private var cacheSection: some View {
        let t = store.l10n
        let stats = store.cacheStats
        let sizeText = ByteCountFormatter.string(fromByteCount: stats.databaseBytes, countStyle: .file)
        let dbURL = AccountConfigManager.usageCacheDBURL()

        return settingsCard(title: t.cacheSectionTitle) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.cacheStatusLine(
                        indexedFiles: stats.indexedFileCount,
                        archivedFiles: stats.archivedFileCount,
                        sizeText: sizeText
                    ))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(BrandPalette.textPrimary)
                    Text(t.cacheDescription)
                        .font(.system(size: 11))
                        .foregroundStyle(BrandPalette.labelMuted)
                }

                Spacer(minLength: 10)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([dbURL])
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(BrandPalette.labelMuted)
                }
                .buttonStyle(.plain)
                .help(t.showDBInFinderHelp)

                Button {
                    Task { await store.rebuildCache() }
                } label: {
                    HStack(spacing: 5) {
                        if store.isRebuildingCache {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        Text(store.isRebuildingCache ? t.rebuildingCache : t.rebuildCacheButton)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isScanning || store.isRebuildingCache)
            }
        }
    }

    private var cursorCSVSection: some View {
        let t = store.l10n
        return settingsCard(title: t.cursorCSVSectionTitle) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(t.cursorCSVDesc1)
                        .font(.system(size: 12))
                        .foregroundStyle(BrandPalette.labelMuted)
                    Text(t.cursorCSVDesc2)
                        .font(.system(size: 11))
                        .foregroundStyle(BrandPalette.labelMuted.opacity(0.8))
                }
                Spacer()
                Button(t.importCSVShortButton) {
                    store.importCursorCSV()
                }
                .buttonStyle(.borderedProminent)
                .tint(BrandPalette.cursorAccent)
                .controlSize(.small)

                Button(t.clearCacheButton, role: .destructive) {
                    store.clearCursorCSVCache()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var onlinePricingSection: some View {
        let t = store.l10n
        let meta = store.pricingMetadata
        let modeText = meta.isUsingCachedCatalog ? t.pricingModeCached : t.pricingModeBundled
        let sourceText = meta.sources.isEmpty ? "LiteLLM" : meta.sources.joined(separator: " + ")
        let updatedText = meta.updatedAt ?? t.pricingUpdatedBundledFallback

        return settingsCard(title: t.onlinePricingSectionTitle) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.pricingStatusLine(mode: modeText, modelCount: meta.modelCount, sources: sourceText))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(BrandPalette.textPrimary)
                    Text(t.pricingSnapshotLine(updated: updatedText))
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
                        Text(store.isSyncingPricing ? t.updatingPricing : t.updatePricingButton)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(BrandPalette.overviewTeal)
                .controlSize(.small)
                .disabled(store.isSyncingPricing)

                if meta.isUsingCachedCatalog {
                    Button(t.resetPricingButton) {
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
        let t = store.l10n
        return settingsCard(title: t.customPricingSectionTitle) {
            VStack(alignment: .leading, spacing: 12) {
                Text(t.customPricingDesc)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BrandPalette.labelMuted)

                if !store.unpricedDiscoveredModels.isEmpty {
                    HStack(spacing: 6) {
                        Text(t.unpricedModelsFound)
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
                    TextField(t.modelNamePlaceholder, text: $newModelName)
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
                    Button(t.saveRateButton) {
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
                            .foregroundStyle(BrandPalette.textPrimary)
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
                    .background(BrandPalette.ink(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(BrandPalette.textPrimary)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(cornerRadius: 14)
    }

    private func abbreviatePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
