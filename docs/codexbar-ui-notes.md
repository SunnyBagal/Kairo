# CodexBar menu card, for Bunny

Read-only notes from a clone of [steipete/CodexBar](https://github.com/steipete/CodexBar) at `fb5adb1` (changelog head for 0.85.1), checked out at `/tmp/codexbar-ref`. That tree is not part of agent-pet. Line numbers are from that commit.

CodexBar is a menu-bar app. The card Sunny means is the rich `NSMenu` row, not the widget and not the settings panes.

## View hierarchy

The menu is built in AppKit, then each card is a SwiftUI view inside `NSHostingView`.

```
NSMenu                          StatusItemController.rebuildMenuContent
  provider switcher             addProviderSwitcher          (only when several providers share one icon)
  separator
  one of:
    Overview rows               addOverviewRows
      OverviewMenuCardRowView   one provider (or one account) per row, separators between
    or one provider card        addMenuCards
      UsageMenuCardView         the whole card in one row
      or sectioned rows         addMenuCardSections
        UsageMenuCardHeaderAndUsageSectionView
        credits / extra-usage / token-cost rows
  action items                  settings, refresh, quit
```

| Piece | File | Lines |
|---|---|---|
| Card width floor | `Sources/CodexBar/StatusItem/StatusItemController+Menu.swift` | 10 (`menuCardBaseWidth = 310`) |
| Menu rebuild | same file | 404–464 |
| Provider switcher row | same file | 489–504 |
| Overview, one section per provider | same file | 537–649 |
| Overview row view | `Sources/CodexBar/StatusItem/StatusItemController+MenuTypes.swift` | 35–87 |
| Single card vs sectioned card | `StatusItemController+Menu.swift` | 746–781, 1286–1323 |
| Card body | `Sources/CodexBar/Menu/MenuCardView.swift` | `UsageMenuCardView` 6–347, `body` 225–330 |
| Header (name, email, plan, “Updated …”) | same file | `UsageMenuCardHeaderView` 349–460 |
| Metric list | same file | `UsageMenuCardUsageContentView` 620–739 |
| One meter | `Sources/CodexBar/Menu/MenuCardMetricRow.swift` | `MetricRow` 4–70 |
| Title + percent + reset | `Sources/CodexBar/Menu/UsageMenuCardHeaderAndUsageSectionView.swift` | `MetricRowHeader` 26–111 |
| Bar | `Sources/CodexBar/Menu/UsageProgressBar.swift` | 70–170 |
| Padding | `Sources/CodexBar/Menu/UsageMenuCardLayout.swift` | 3–16 |
| Colors when the row is highlighted | `Sources/CodexBar/Menu/MenuHighlightStyle.swift` | 11–44 |

A provider with several accounts can stack one card per account (`addStackedMenuCards`) or show a segmented switcher above a single card. Overview layout `.compact` hides the reset line and the pace detail (`MetricRow` passes `resetText: nil` when `compact` is true). `.detailed` is the default (`SettingsStore+Defaults.swift` 918–919).

Clicking an Overview row switches the menu to that provider (`StatusItemController+OverviewSubmenus.swift` 37–64). It does not expand the meters in place.

## Session (5h) and weekly meters

The meters are data, not two hardcoded views. `UsageMenuCardView.Model.metrics(input:)` (`MenuCardView.swift` 1218–1330) appends:

- `primaryMetric` (1333–1392), id `"primary"`, for the short window.
- `secondaryMetric` (1395–1518), id `"secondary"`, for the weekly window.
- optional extra windows (Opus/Sonnet, code review, spend) after those.

Codex uses `codexRateMetrics` instead (`MenuCardView+SessionEquivalent.swift` 17–80), which still emits ids `"primary"` and `"secondary"`.

Titles come from the provider descriptor, then `L(...)`.

| Provider | Session title | Weekly title | File |
|---|---|---|---|
| Claude | `Session` | `Weekly` | `Sources/CodexBarCore/Providers/Claude/ClaudeProviderDescriptor.swift` 131–132 |
| Codex | `Session` | `Weekly` | `Sources/CodexBarCore/Providers/Codex/CodexProviderDescriptor.swift` 35–36 |
| Cursor | `Total` | `Cursor` | `Sources/CodexBarCore/Providers/Cursor/CursorProviderDescriptor.swift` 40–41 |
| Grok | `Credits` | `On-demand` | `Sources/CodexBarCore/Providers/Grok/GrokProviderDescriptor.swift` 60–61 |

The 5-hour length is the window, not the title. Claude sets `sessionWindowMinutes = 5 * 60` and `weeklyWindowMinutes = 7 * 24 * 60` (`ClaudeUsageFetcher.swift` 112–113, applied at 991–992). Codex uses the same two lengths (`CodexConsumerProjection.swift` 182–183, titles chosen at 411–433). A few other providers do title the bar `5-hour` (Factory at `MenuCardView+ModelHelpers.swift` 576–577, z.ai and OpenCode descriptors). English Claude and Codex say **Session** and **Weekly**.

The header line is one row when it fits, two when it does not (`MetricRowHeader`, `ViewThatFits`):

```
Session 72% left                         Resets in 3h 12m
[=========>          ]
pace detail, footnote, secondary color
```

- Title is `.body` / `.medium`. The percent is appended on the same `Text`, with `.monospacedDigit()`. Suffix is `left` or `used` from the setting `usageBarsShowUsed` (`MenuCardView.swift` `PercentStyle` 8–16, percent chosen at 1372 and 1495).
- Reset is `.footnote`, secondary label color, trailing, up to 2 lines (`UsageMenuCardHeaderAndUsageSectionView.swift` 91–97).
- Vertical gap inside a meter is 6. Gap between meters is 12 (`MenuCardMetricRow.swift` 21, `MenuCardView.swift` 662).

### Reset countdown

`Metric.resetText` is `UsageFormatter.resetLine` (`MenuCardView+ModelHelpers.swift` 659–665, formatter at `Sources/CodexBarCore/UsageFormatter.swift` 166–196).

Two styles, from `resetTimeDisplayStyle`:

- Countdown: `Resets in 4h 12m`, `Resets in 2d 3h`, `Resets in 38m`, `Resets now`. Built by `countdownDescription` (118–143). Minutes are `ceil(seconds / 60)`, minimum 1 until the boundary (`resetCountdownMinutes` 145–148).
- Absolute: `Resets 3:40 PM` today, `Resets tomorrow, 3:40 PM`, otherwise `Resets Dec 7, 3:40 PM` (`resetDescription` 151–163).

If the snapshot has no `resetsAt` but has a `resetDescription` string, that string is reused with a `Resets` prefix (183–193).

The bar does not tick itself. The menu rebuilds; the string is computed with `now` at model build time (`UsageStore+MenuCardModel.swift` 44–49, 150).

### How the bar is drawn

`UsageProgressBar` is one SwiftUI `Canvas`, height **6**, corner radius half the height, so it is a capsule (`UsageProgressBar.swift` 70–167). Comment at 71–74: one canvas avoids SwiftUI blend modes that were blanking the status icon on macOS 26.

Paint order:

1. Track: `tertiaryLabelColor` at 0.22 opacity, or the selection text at 0.22 when the menu row is highlighted (`MenuHighlightStyle.progressTrack`, lines 34–36).
2. Fill from the leading edge, width = `percent / 100 * bar width`. Tint is the provider color, or the selection text when highlighted (`progressTint` 38–40). A failed refresh keeps the old number and paints the bar `secondaryLabelColor` (`MenuCardView+ModelHelpers.swift` 558–559, `MenuCardMetricRow.swift` 13–17).
3. Optional quota-warning tick: a punched gap with a 1 pt stripe. Optional work-day ticks on the weekly bar.
4. Optional pace tip: a short punched region and a 2 pt stripe, green when ahead, red when behind, white when the row is highlighted (142–165). Tip width is `max(25, height * 6.5)`.

Fill percent is clamped to 0...100 (`clamped` 66–68).

### Colors

Resolved by `ProviderAccentPalette.color` (`ProviderAccentPalette.swift` 42–45): user override, otherwise the descriptor brand color. The card and the chart both use that RGB (`MenuCardView+ModelHelpers.swift` 561–568, `CostHistoryChartMenuView.swift` 689–691).

| Provider | RGB | Where |
|---|---|---|
| Claude | 204, 124, 94 (also icon hex `D97757`) | `ClaudeProviderDescriptor.swift` 162–166 |
| Codex | 73, 163, 176 | `CodexProviderDescriptor.swift` 68 |
| Grok | 16, 163, 127 | `GrokProviderDescriptor.swift` 81 |
| Cursor | hex `F54E00` | `CursorProviderDescriptor.swift` 69 |

Card chrome uses system label colors, not the brand color: headline title, secondary email and reset, red error (`MenuHighlightStyle.swift` 16–27). Horizontal padding is 20 (`UsageMenuCardLayout.swift` 4), so the bar is about 270 pt inside a 310 pt card. Header title is `.headline` / `.semibold` (`UsageMenuCardTitleView.swift` 6–9).

## Per-day token / cost chart

This chart is not inside the meter stack. It is a submenu:

- Menu item title is `Usage history (N days)` (`StatusItemController+Menu.swift` 1483–1495).
- The submenu is a placeholder until it opens, then `hydrateHostedSubviewMenuIfNeeded` builds it (`StatusItemController+HostedSubmenus.swift` 92–160).
- The view is `CostHistoryChartMenuView` (432–461 in that file), hosted in `CostHistoryMenuScrollView`.
- The scroll view caps height at `min(620, 72% of the screen height)` (`CostHistoryMenuScrollView.swift` 82–84).
- Overview attaches the same submenu when that provider’s cost summary is set to show a submenu (`StatusItemController+OverviewSubmenus.swift` 25–29).

`CostHistoryChartMenuView` (`Sources/CodexBar/Menu/CostHistoryChartMenuView.swift`):

- One `Point` per day (`chartPointInput` 726–745). Token value is `totalTokens`. Cost value is `costUSD`. Negative values are dropped. A day with only incomplete requests is a selectable zero, not a bar.
- Days sort ascending (`makeModel` 625).
- Swift Charts `BarMark`, x unit `.day`, width `.ratio(0.7)` (`ChartBarHoverSelection.swift` 5; used at 151–155).
- Chart frame height **130** (452, applied at 209).
- Y axis: 0, half, and max when the max is at least 2 tokens or $1; otherwise 0 and max (599–617). Labels are `.caption2` tertiary, token counts via `UsageFormatter.tokenCountString`, money via `compactCurrencyString` (1087–1092). Grid lines are clear.
- X axis labels only the first and last day, `MMM d` (666–671, 196–206).
- The tallest bar gets a yellow cap on its top 5% (`capHeight` 595–597, drawn 169–176, `systemYellow`).
- An incomplete day adds a small diamond `PointMark` (157–166).
- Hover draws a vertical band, `labelColor` at 0.1 opacity (216–223, 443).

### Token / Cost toggle

`ChartMetric` titles are the strings `Token` and `Cost` (11–20). The control is a `.segmented` `Picker`, `.small`, labels hidden, **132 × 22**, trailing (235–256). It is hidden when only one metric has any point (`availableMetrics` 748–751).

Default (`defaultMetric` 782–794): providers marked tokens-only stay on tokens; Codex prefers tokens when it has them; everyone else prefers cost.

Switching metric rebuilds the points. Geometry stays in source units. Displayed money is multiplied by `costMultiplier` so a preferred currency can change the labels without moving the bars (73–74, 1095–1100).

Under the chart, a one-line caption and up to 4 model rows (`maxVisibleDetailLines` 444). Each row has a 2 pt brand swatch; opacity starts at 0.75 and drops by 0.12 per row, floor 0.3 (1104–1106). Row height is 36, or 44 when a mode subtitle is present (448–449).

`MenuUsageBarStrip.swift` is a different graph: equal-width rounded rectangles, alpha scaled by value, used by the inline throughput sparkline. The daily history chart does not use it.

## What Bunny can reuse

AgentPet’s panel already has the small version of this (`Sources/PetApp/UI/UsagePanel.swift`): one `MiniBar` per account (286–298, 6 pt capsules, threshold green/orange/red), a percent column, a window tag, and `UsageFormat.countdown` (45–54). CodexBar’s card is the larger version of the same idea.

Worth taking as a layout, reimplemented against `UsageAccountRow`:

- Two meters per account, session then weekly, instead of one primary bar. AgentPet already stores both windows; the panel only draws `row.primary` (`UsageRowView` 147–182). The tooltip already lists every window (225–231).
- Put the window name and the percent on the left (`Session 72%`) and the countdown on the right (`Resets in 3h 12m`), `.monospacedDigit()`, footnote, secondary. Drop the separate `5h` / `wk` tag column. CodexBar does not say `5h` on the Claude or Codex title.
- Keep AgentPet’s threshold colors on the fill. CodexBar’s fill is the provider brand color, which is a different meaning (whose account, not how close to the alert).
- A 6 pt capsule is already what both apps use. The pace stripe, quota ticks, and work-day ticks are optional and depend on CodexBar’s pace model. Skip them unless the pet grows that data.
- The daily chart belongs under the usage list, or behind one row, not inside the pet sprite. Height 130, bar width ratio 0.7, y ticks at 0 / mid / max, yellow tip on the peak day, segmented `Token` / `Cost` at the trailing edge. AgentPet does not have daily cost series in the panel model today, so the chart waits on data.

Do not paste the views. They take `UsageProvider`, `RateWindow`, and `CostUsageDailyReport` from CodexBarCore.

## MIT

`/tmp/codexbar-ref/LICENSE` is the MIT license:

> Copyright (c) 2026 Peter Steinberger

The notice and the license text have to travel with any substantial copy. These are the pieces that would count:

- `UsageProgressBar.swift` canvas (about 70–170), if the pace punch-out is copied.
- `CostHistoryChartMenuView.swift` chart, picker, and day model (about 119–257 and 620–745).
- `UsageFormatter.resetLine` / `countdownDescription` (109–196), if the wording and the minute-ceiling rules are copied rather than rewritten.
- `MenuUsageBarStrip.swift`, only if that sparkline is copied.
- Anything under `Sources/CodexBar/Resources/` (brand SVGs and icons).

Sizes, the 0.7 bar ratio, and the RGB triples above are measurements. Reimplementing a capsule and a Swift Charts bar chart from those numbers does not need the license notice. Copying a brand icon does.

AgentPet’s dragon stays original. Do not import CodexBar icons.
