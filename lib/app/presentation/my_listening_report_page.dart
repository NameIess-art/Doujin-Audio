part of 'my_page.dart';

final _listeningReportWorksProvider = FutureProvider.autoDispose
    .family<List<ListeningWorkDuration>, (ListeningReportRange, DateTime)>((
      ref,
      request,
    ) async {
      final (range, today) = request;
      // Re-run whenever listening activity updates (including new playback or
      // history edits) or when the dashboard service becomes available.
      ref.watch(
        listeningActivityProvider.select(
          (state) => (state.value?.days, state.value?.history.length),
        ),
      );
      final service = ref.watch(listeningDashboardServiceProvider);
      if (service == null) return const <ListeningWorkDuration>[];
      final bounds = listeningReportBounds(range, now: today);
      return service.loadWorkDurationsInRange(
        start: bounds.start,
        endExclusive: bounds.endExclusive,
      );
    });

typedef _ReportInterest = ({MyInterestType type, String label});

class MyListeningReportPage extends ConsumerStatefulWidget {
  const MyListeningReportPage({super.key});

  @override
  ConsumerState<MyListeningReportPage> createState() =>
      _MyListeningReportPageState();
}

class _MyListeningReportPageState extends ConsumerState<MyListeningReportPage> {
  ListeningReportRange _range = ListeningReportRange.days30;
  final ScrollController _scroll = WindowsSmoothScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  void _selectRange(ListeningReportRange next) {
    if (_range == next) return;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    setState(() => _range = next);
  }

  void _retry() {
    final service = ref.read(listeningDashboardServiceProvider);
    if (service != null) {
      unawaited(service.refresh().catchError((_) {}));
    }
    ref.invalidate(_listeningReportWorksProvider((_range, _today)));
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final activityState = ref.watch(listeningActivityProvider);
    final today = _today;
    final worksState = ref.watch(
      _listeningReportWorksProvider((_range, today)),
    );
    final myWorks = ref.watch(_myWorksProvider);
    final byListeningKey = <String, MyWork>{
      for (final w in myWorks.works) w.listeningKey: w,
    };
    final byRjCode = <String, MyWork>{
      for (final w in myWorks.works)
        if (w.work.code.isNotEmpty) w.work.code.toUpperCase(): w,
    };

    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final headerTopInset = AppPageHeaderMetrics.contentTopInset(
      context,
      contentHeight: AppPageHeaderMetrics.expandedContentHeight,
    );
    final mediaPadding = MediaQuery.paddingOf(context);
    final bottomInset = math.max(
      mediaPadding.bottom,
      MobileOverlayInset.of(context),
    );
    final maxWidth = tokens.readableContentMaxWidth;

    String rangeLabel(ListeningReportRange value) => switch (value) {
      ListeningReportRange.days7 => i18n.tr('my_report_range_7d'),
      ListeningReportRange.days30 => i18n.tr('my_report_range_30d'),
      ListeningReportRange.thisYear => i18n.tr('my_report_range_year'),
      ListeningReportRange.allTime => i18n.tr('my_report_range_all'),
    };

    final loading =
        (activityState.isLoading && !activityState.hasValue) ||
        (worksState.isLoading && !worksState.hasValue);
    final hasError = activityState.hasError || worksState.hasError;
    final allDays = activityState.value?.days ?? const <ListeningDay>[];
    final rangeWorks = worksState.value ?? const <ListeningWorkDuration>[];
    final report = buildListeningInsightsReport(
      range: _range,
      allDays: allDays,
      rangeWorks: rangeWorks,
      resolveWorkMeta: (entry) => resolveListeningWorkMeta(
        entry,
        byListeningKey: byListeningKey,
        byRjCode: byRjCode,
      ),
      now: today,
    );

    return Scaffold(
      backgroundColor: cs.surface,
      body: PageHeaderInset(
        topInset: headerTopInset,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final gutter = (constraints.maxWidth - maxWidth) / 2;
            final leftPadding = math.max(mediaPadding.left + 16.0, gutter);
            final rightPadding = math.max(mediaPadding.right + 16.0, gutter);
            final isWide =
                constraints.maxWidth - leftPadding - rightPadding >= 760;

            return Stack(
              children: [
                SingleChildScrollView(
                  controller: _scroll,
                  padding: EdgeInsets.fromLTRB(
                    leftPadding,
                    headerTopInset + AppSpacing.xs,
                    rightPadding,
                    bottomInset + 24,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!loading && hasError)
                        AppEmptyState(
                          icon: Icons.error_outline_rounded,
                          title: i18n.tr('my_load_failed'),
                          footer: AppSecondaryButton(
                            expanded: false,
                            onPressed: _retry,
                            label: i18n.tr('retry'),
                          ),
                        )
                      else if (!loading && report.isEmpty)
                        AppEmptyState(
                          icon: Icons.insights_rounded,
                          title: i18n.tr('my_report_empty'),
                          message: i18n.tr('my_report_empty_desc'),
                        )
                      else ...[
                        _ReportOverviewGrid(
                          loading: loading,
                          report: report,
                          i18n: i18n,
                          isWide: isWide,
                        ),
                        const SizedBox(height: AppSpacing.md),
                        _ReportWeekdayCard(
                          loading: loading,
                          weekdayTotals: report.weekdayTotals,
                          i18n: i18n,
                        ),
                        if (loading ||
                            report.topVoiceActors.isNotEmpty ||
                            report.topCircles.isNotEmpty ||
                            report.topTags.isNotEmpty) ...[
                          const SizedBox(height: AppSpacing.md),
                          _ReportRankingGrid(
                            loading: loading,
                            report: report,
                            i18n: i18n,
                            isWide: isWide,
                          ),
                        ],
                        if (loading || report.topWorks.isNotEmpty) ...[
                          const SizedBox(height: AppSpacing.md),
                          _ReportTopWorksCard(
                            loading: loading,
                            works: report.topWorks,
                            i18n: i18n,
                            onOpen: (entry) {
                              final origin = readAppRoute(context);
                              unawaited(
                                _openListeningWork(
                                  context,
                                  ref,
                                  entry,
                                  () => mounted && origin?.isCurrent != false,
                                ),
                              );
                            },
                          ),
                        ],
                      ],
                    ],
                  ),
                ).withWindowsSmoothScroll(),
                TopPageHeader(
                  topCapsuleChild: Row(
                    spacing: AppPageHeaderMetrics.buttonSpacing,
                    children: [
                      const HeaderFloatingButton(child: AppHeaderBackButton()),
                      Expanded(
                        child: HeaderTopCapsule(
                          title: i18n.tr('my_report_title'),
                          leading: Icon(
                            Icons.insights_rounded,
                            color: cs.primary,
                            size: AppPageHeaderMetrics.titleIconSize,
                          ),
                        ),
                      ),
                    ],
                  ),
                  titleWidget: HeaderSegmentedCategoryBar<ListeningReportRange>(
                    key: const ValueKey<String>(
                      'listening_report_range_selector',
                    ),
                    items: ListeningReportRange.values,
                    selected: _range,
                    onSelected: _selectRange,
                    labelBuilder: rangeLabel,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ReportCard extends StatelessWidget {
  const _ReportCard({
    required this.title,
    required this.icon,
    required this.child,
    this.hasEntries = false,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final bool hasEntries;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    return Card(
      margin: EdgeInsets.zero,
      color: cs.surfaceContainerLow,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusCard),
        side: BorderSide(color: appOverlayBorderColor(cs, tokens)),
      ),
      child: Padding(
        padding: hasEntries
            ? AppControlMetrics.cardInsetPadding
            : const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasEntries)
              SizedBox(height: AppControlMetrics.cardContentPadding.top),
            Padding(
              padding: hasEntries
                  ? EdgeInsets.symmetric(
                      horizontal: AppControlMetrics.cardContentPadding.left,
                    )
                  : EdgeInsets.zero,
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: AppControlMetrics.buttonIconSize,
                    color: cs.primary,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: hasEntries
                  ? AppControlMetrics.cardInsetPadding.top
                  : AppSpacing.sm,
            ),
            child,
          ],
        ),
      ),
    );
  }
}

// Keep the same line box when the user changes text scaling.
class _ReportLine extends StatelessWidget {
  const _ReportLine(this.style, {required this.width, this.height = 10});

  final TextStyle? style;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.centerLeft,
    children: [
      Text(' ', style: style),
      ShimmerContainer(width: width, height: height),
    ],
  );
}

class _ReportRankPlaceholder extends StatelessWidget {
  const _ReportRankPlaceholder({this.works = false, this.voices = false});

  final bool works;
  final bool voices;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return ShimmerLoader(
      child: Column(
        children: [
          for (var i = 0; i < 10; i++)
            _ReportRankLayout(
              rank: const ShimmerContainer(width: 12, height: 12),
              label: Row(
                children: [
                  if (voices) ...[
                    const ShimmerContainer(
                      width: AppControlMetrics.standardIconSize,
                      height: AppControlMetrics.standardIconSize,
                      borderRadius: AppRadius.pill,
                    ),
                    const SizedBox(width: VoiceActorLabel.gap),
                  ],
                  Expanded(
                    child: FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: 0.5 + (i * 3 % 5) * 0.1,
                      child: _ReportLine(
                        text.bodyMedium,
                        width: double.infinity,
                        height: 12,
                      ),
                    ),
                  ),
                ],
              ),
              details: _ReportLine(text.bodySmall, width: works ? 40 : 60),
              progress: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: 1 - i * 0.08,
                child: const ShimmerContainer(height: AppSpacing.xxs),
              ),
            ),
        ],
      ),
    );
  }
}

class _ReportOverviewGrid extends StatelessWidget {
  final bool loading;
  const _ReportOverviewGrid({
    required this.loading,
    required this.report,
    required this.i18n,
    required this.isWide,
  });

  final ListeningInsightsReport report;
  final AppLanguageProvider i18n;
  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final completionText = report.completionRate == null
        ? '—'
        : '${(report.completionRate! * 100).round()}%';

    final cards = <({IconData icon, String label, String value, String sub})>[
      (
        icon: Icons.schedule_rounded,
        label: i18n.tr('my_report_total_time'),
        value: compactListeningTime(
          i18n,
          report.totalDuration.inSeconds / 60.0,
        ),
        sub: i18n.tr('my_report_daily_avg', {
          'duration': compactListeningTime(
            i18n,
            report.dailyAverage.inSeconds / 60.0,
          ),
        }),
      ),
      (
        icon: Icons.calendar_today_rounded,
        label: i18n.tr('my_report_active_days'),
        value: i18n.tr('my_report_days_count', {'count': report.activeDays}),
        sub: i18n.tr('my_report_longest_streak', {
          'count': report.longestStreakDays,
        }),
      ),
      (
        icon: Icons.local_fire_department_rounded,
        label: i18n.tr('my_report_current_streak'),
        value: i18n.tr('my_report_days_count', {
          'count': report.currentStreakDays,
        }),
        sub: i18n.tr('my_report_streak_hint'),
      ),
      (
        icon: Icons.library_music_rounded,
        label: i18n.tr('my_report_works_heard'),
        value: '${report.totalWorksHeard}',
        sub: i18n.tr('my_report_completion_rate', {
          'completed': report.completedWorksCount,
          'rate': completionText,
        }),
      ),
    ];

    Widget buildStat(
      ({IconData icon, String label, String value, String sub}) item,
    ) {
      return Card(
        margin: EdgeInsets.zero,
        color: cs.surfaceContainerLow,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusCard),
          side: BorderSide(color: appOverlayBorderColor(cs, tokens)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(item.icon, size: 16, color: cs.primary),
                  const SizedBox(width: AppSpacing.xxs),
                  Expanded(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              if (loading)
                ShimmerLoader(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _ReportLine(
                        theme.textTheme.titleLarge,
                        width: 76,
                        height: 20,
                      ),
                      const SizedBox(height: AppSpacing.micro),
                      _ReportLine(theme.textTheme.bodySmall, width: 108),
                    ],
                  ),
                )
              else ...[
                Text(
                  item.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: AppSpacing.micro),
                Text(
                  item.sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (isWide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < cards.length; i++) ...[
            if (i > 0) const SizedBox(width: AppSpacing.sm),
            Expanded(child: buildStat(cards[i])),
          ],
        ],
      );
    }
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: buildStat(cards[0])),
            const SizedBox(width: AppSpacing.sm),
            Expanded(child: buildStat(cards[1])),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            Expanded(child: buildStat(cards[2])),
            const SizedBox(width: AppSpacing.sm),
            Expanded(child: buildStat(cards[3])),
          ],
        ),
      ],
    );
  }
}

class _ReportWeekdayCard extends StatelessWidget {
  final bool loading;
  const _ReportWeekdayCard({
    required this.loading,
    required this.weekdayTotals,
    required this.i18n,
  });

  final List<Duration> weekdayTotals;
  final AppLanguageProvider i18n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final maxMs = weekdayTotals.fold<int>(
      0,
      (best, item) => math.max(best, item.inMilliseconds),
    );
    const dayKeys = [
      'my_weekday_mon',
      'my_weekday_tue',
      'my_weekday_wed',
      'my_weekday_thu',
      'my_weekday_fri',
      'my_weekday_sat',
      'my_weekday_sun',
    ];
    return _ReportCard(
      title: i18n.tr('my_report_weekday_distribution'),
      icon: Icons.bar_chart_rounded,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 7; i++) ...[
            if (i > 0) const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: _WeekdayBarColumn(
                loading: loading,
                label: i18n.tr(dayKeys[i]),
                duration: weekdayTotals[i],
                fraction: loading
                    ? const [0.5, 0.75, 0.45, 0.85, 0.6, 1.0, 0.7][i]
                    : maxMs > 0
                    ? weekdayTotals[i].inMilliseconds / maxMs
                    : 0,
                isPeak: maxMs > 0 && weekdayTotals[i].inMilliseconds == maxMs,
                colorScheme: cs,
                textTheme: theme.textTheme,
                i18n: i18n,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _WeekdayBarColumn extends StatelessWidget {
  final bool loading;
  const _WeekdayBarColumn({
    required this.loading,
    required this.label,
    required this.duration,
    required this.fraction,
    required this.isPeak,
    required this.colorScheme,
    required this.textTheme,
    required this.i18n,
  });

  final String label;
  final Duration duration;
  final double fraction;
  final bool isPeak;
  final ColorScheme colorScheme;
  final TextTheme textTheme;
  final AppLanguageProvider i18n;

  @override
  Widget build(BuildContext context) {
    final barHeight = !loading && duration <= Duration.zero
        ? 4.0
        : (8.0 + fraction * 64.0).clamp(8.0, 72.0);
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (loading)
          _ReportLine(textTheme.labelSmall, width: 30)
        else
          Text(
            duration <= Duration.zero
                ? ' '
                : compactListeningTime(i18n, duration.inSeconds / 60.0),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: textTheme.labelSmall?.copyWith(
              color: isPeak
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant,
              fontWeight: isPeak ? FontWeight.w700 : FontWeight.w500,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        const SizedBox(height: AppSpacing.xxs),
        SizedBox(
          height: 72,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: loading
                ? ShimmerLoader(
                    child: ShimmerContainer(width: 24, height: barHeight),
                  )
                : Container(
                    height: barHeight,
                    width: 24,
                    decoration: BoxDecoration(
                      color: duration <= Duration.zero
                          ? colorScheme.surfaceContainerHighest
                          : (isPeak
                                ? colorScheme.primary
                                : colorScheme.primary.withValues(alpha: 0.45)),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          label,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: textTheme.labelSmall?.copyWith(
            color: isPeak ? colorScheme.primary : colorScheme.onSurfaceVariant,
            fontWeight: isPeak ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _ReportRankingGrid extends StatelessWidget {
  final bool loading;
  const _ReportRankingGrid({
    required this.loading,
    required this.report,
    required this.i18n,
    required this.isWide,
  });

  final ListeningInsightsReport report;
  final AppLanguageProvider i18n;
  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final cards = <Widget>[
      if (loading || report.topVoiceActors.isNotEmpty)
        _ReportRankedListCard(
          title: i18n.tr('my_report_top_voices'),
          icon: Icons.record_voice_over_rounded,
          type: MyInterestType.voiceActors,
          items: loading ? const [] : report.topVoiceActors,
          i18n: i18n,
        ),
      if (loading || report.topCircles.isNotEmpty)
        _ReportRankedListCard(
          title: i18n.tr('my_report_top_circles'),
          icon: Icons.groups_rounded,
          type: MyInterestType.circles,
          items: loading ? const [] : report.topCircles,
          i18n: i18n,
        ),
      if (loading || report.topTags.isNotEmpty)
        _ReportRankedListCard(
          title: i18n.tr('my_report_top_tags'),
          icon: Icons.sell_rounded,
          type: MyInterestType.tags,
          items: loading ? const [] : report.topTags,
          i18n: i18n,
        ),
    ];
    if (!isWide || cards.length == 1) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < cards.length; i++) ...[
            if (i > 0) const SizedBox(height: AppSpacing.md),
            cards[i],
          ],
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < cards.length; i++) ...[
          if (i > 0) const SizedBox(width: AppSpacing.md),
          Expanded(child: cards[i]),
        ],
      ],
    );
  }
}

class _ReportRankedListCard extends ConsumerWidget {
  const _ReportRankedListCard({
    required this.title,
    required this.icon,
    required this.type,
    required this.items,
    required this.i18n,
  });

  final String title;
  final IconData icon;
  final MyInterestType type;
  final List<ListeningRankedItem> items;
  final AppLanguageProvider i18n;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final voices = type == MyInterestType.voiceActors;
    final aliases = <String, List<String>>{
      if (voices)
        for (final entry
            in ref.watch(asmrVoiceActorInterestsProvider).value ??
                const <AsmrTagInterest>[])
          normalizeAsmrTag(entry.tag.name): entry.tag.aliases,
    };
    final maxMs = items.firstOrNull?.duration.inMilliseconds ?? 0;
    return _ReportCard(
      title: title,
      icon: icon,
      hasEntries: true,
      child: items.isEmpty
          ? _ReportRankPlaceholder(voices: voices)
          : Column(
              children: [
                for (var i = 0; i < items.length; i++)
                  ElementActionMenu(
                    primaryClickable: true,
                    value: items[i].label,
                    kind: _interestElementKind(type),
                    onCopy: null,
                    shape: const RoundedRectangleBorder(
                      borderRadius: AppRadius.borderCard,
                    ),
                    child: _ReportRankEntry(
                      rank: i + 1,
                      title: items[i].label,
                      voiceAliases: voices
                          ? aliases[normalizeAsmrTag(items[i].label)] ??
                                const []
                          : null,
                      details: [
                        compactListeningTime(
                          i18n,
                          items[i].duration.inSeconds / 60.0,
                        ),
                        i18n.tr('my_report_works_count', {
                          'count': items[i].workCount,
                        }),
                      ].join(' · '),
                      fraction: maxMs > 0
                          ? items[i].duration.inMilliseconds / maxMs
                          : 0,
                      onTap: () => Navigator.of(context).pop<_ReportInterest>((
                        type: type,
                        label: items[i].label,
                      )),
                    ),
                  ),
              ],
            ),
    );
  }
}

class _ReportRankLayout extends StatelessWidget {
  const _ReportRankLayout({
    required this.rank,
    required this.label,
    required this.details,
    required this.progress,
  });

  final Widget rank;
  final Widget label;
  final Widget details;
  final Widget progress;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      minHeight: AppControlMetrics.modalTileMinHeight(
        Theme.of(context).platform,
      ),
    ),
    child: Padding(
      padding: AppControlMetrics.cardContentPadding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) => Row(
              spacing: AppSpacing.xs,
              children: [
                SizedBox(
                  width: AppControlMetrics.standardIconSize,
                  child: FittedBox(fit: BoxFit.scaleDown, child: rank),
                ),
                Expanded(child: label),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth / 2,
                  ),
                  child: details,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xxs),
          progress,
        ],
      ),
    ),
  );
}

class _ReportRankEntry extends StatelessWidget {
  const _ReportRankEntry({
    required this.rank,
    required this.title,
    required this.details,
    required this.fraction,
    required this.onTap,
    this.voiceAliases,
  });

  final int rank;
  final String title;
  final String details;
  final double fraction;
  final VoidCallback onTap;
  final List<String>? voiceAliases;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final text = theme.textTheme;
    final label = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
    );
    return AppEntryInkWell(
      borderRadius: AppRadius.borderCard,
      onTap: onTap,
      child: _ReportRankLayout(
        rank: Text(
          '$rank',
          maxLines: 1,
          style: text.labelMedium?.copyWith(
            color: rank <= 3 ? cs.primary : cs.onSurfaceVariant,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        label: voiceAliases == null
            ? label
            : VoiceActorLabel(
                name: title,
                aliases: voiceAliases!,
                size: AppControlMetrics.standardIconSize,
                child: label,
              ),
        details: Text(
          details,
          textAlign: TextAlign.end,
          style: text.bodySmall?.copyWith(
            color: cs.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        progress: ClipRRect(
          borderRadius: AppRadius.borderSmall,
          child: LinearProgressIndicator(
            value: fraction.clamp(0.02, 1.0),
            minHeight: AppSpacing.xxs,
            backgroundColor: cs.surfaceContainerHighest,
            valueColor: AlwaysStoppedAnimation<Color>(
              rank <= 3 ? cs.primary : cs.primary.withValues(alpha: 0.55),
            ),
          ),
        ),
      ),
    );
  }
}

class _ReportTopWorksCard extends StatelessWidget {
  final bool loading;
  const _ReportTopWorksCard({
    required this.loading,
    required this.works,
    required this.i18n,
    required this.onOpen,
  });

  final List<ListeningWorkDuration> works;
  final AppLanguageProvider i18n;
  final ValueChanged<ListeningHistoryEntry> onOpen;

  @override
  Widget build(BuildContext context) {
    final maxMs = works.firstOrNull?.duration.inMilliseconds ?? 0;
    return _ReportCard(
      title: i18n.tr('my_report_top_works'),
      icon: Icons.headphones_rounded,
      hasEntries: true,
      child: loading
          ? const _ReportRankPlaceholder(works: true)
          : Column(
              children: [
                for (var i = 0; i < works.length; i++)
                  _TopWorkTile(
                    rank: i + 1,
                    item: works[i],
                    fraction: maxMs > 0
                        ? works[i].duration.inMilliseconds / maxMs
                        : 0,
                    i18n: i18n,
                    onTap: () => onOpen(works[i].entry),
                  ),
              ],
            ),
    );
  }
}

class _TopWorkTile extends ConsumerWidget {
  const _TopWorkTile({
    required this.rank,
    required this.item,
    required this.fraction,
    required this.i18n,
    required this.onTap,
  });

  final int rank;
  final ListeningWorkDuration item;
  final double fraction;
  final AppLanguageProvider i18n;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entry = item.entry;
    final source = ref.watch(_historySourceProvider(entry)).value;
    final track = source?.local ?? entry.track;
    final title =
        source?.linked?.displayTitle(ref.watch(workNameDisplayProvider)) ??
        (track.path.isEmpty
            ? null
            : ref.watch(_historyWorkTitleProvider(track)).value) ??
        (track.groupTitle.trim().isEmpty
            ? track.displayName
            : track.groupTitle);
    return _ReportRankEntry(
      rank: rank,
      title: title,
      details: compactListeningTime(i18n, item.duration.inSeconds / 60.0),
      fraction: fraction,
      onTap: onTap,
    );
  }
}
