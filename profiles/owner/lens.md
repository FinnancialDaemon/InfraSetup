# Investment Lens (the person's, written from his answers on 2026-11-23; he owns and edits this file)

## How to scan
- Start from ETFs to read the general movement (sector rotation: which sectors lead and lag, the radar table), then go deeper into individual tickers inside the sectors that stand out. Universe: the person's collected lists. Name a ticker outside them only if it needs a one-time lookup, and say so.
- Sector relation he believes in (a hypothesis to TEST with data, not a fact): if semiconductors are strong, energy may be weak. Check it with the stored bars before using it.

## Opportunities he wants to see
- Oversold rebounds (sharp falls where a measured base rate says price tends to bounce).
- Stocks at or near their 52-week low.
- Good companies that will report soon, especially undervalued ones. (He also wants to skip a ticker that may report inside the plan window: these two wishes conflict. While no earnings date is available, skip when unsure, and say that the report date could not be checked.)
- Cyclical stocks.

## Limits
- At most 3 new theses per day.
- Horizon: days to weeks. No intraday ideas; every idea holds at least one night.
- Earnings: skip any ticker that may report inside the plan window. If the report date is unknown, say so and prefer not to propose it.
- Every claim must come from stored data as of the scan time. A weak or no-edge idea is allowed; say so plainly.

## Idea scans: my numbers (drafted from my prompt of 2026-11-23, edit freely)
- Minimum reward-to-risk: 2 to 1, measured from the middle of the entry zone to the stop and to the first target. Below it, no thesis.
- Score 0-100 (weights: catalyst strength and timing 25, evidence quality 20, technical setup and relative strength 20, valuation or expectations gap 15, not priced in and not crowded 10, liquidity 10). File only at 65 or more; in a risk-off regime (index below its 200-session average, or elevated VIX) only at 75 or more. Below: watchlist. The Analyst writes the components in the rationale; Counsel recomputes.
- Liquidity floors for any idea: price at least 5, 20-session average dollar volume at least 20 million, market cap at least 1 billion (cap: not checkable today, say so). No pending merger with fixed terms.
- Seasonality counts as usable only with at least 10 years, hit rate at least 65 percent and mean excess return above 0 against SPY. It is a tendency, not a law.
- Undervalued quality (when fundamentals exist): margin of safety at least 25 percent to the low end of a fair-value range from two methods; health screens Piotroski F at least 7, Altman Z above 3 (non-financials), net debt to EBITDA below 2.5, interest coverage above 5. Not checkable today: then it is a watchlist item, never a thesis.
- A direct name that moved more than 2 ATR since the catalyst is not chased.
- At most 5 actionable ideas per sweep, and at most 3 new theses per day (the stricter, already above, wins).
- Seed lists, always scanned: consumer and holiday: DLTR, DG, COST, WMT, TGT, AMZN, BBY, FIVE, MAT, HAS; airlines DAL, UAL, AAL, LUV, ALK; ETFs XRT, JETS. Semis: NVDA, AMD, AVGO, TSM, MU, ASML, AMAT, LRCX, KLAC, MRVL; ETFs SMH, SOXX.
- Earnings: a RUN-UP plan (enter 5 to 15 sessions before the report, exit before it) fits the earnings rule above because the plan window ends before the report. A THROUGH-PRINT plan conflicts with it: do not propose one unless I ask.

## Idea scans, v2 additions (drafted from my prompt ideas-v2 of 2026-11-24, edit freely)
- Anchored score (0, 1 or 2 per component, N/A when a component does not apply, total rescaled to 0-100 by `analysts calc score-total`, equal weights; this REPLACES the weighted recipe above, because the tool only does equal weights):
  catalyst: 0 none or vague, 1 dated but minor, 2 dated and material. Evidence: 0 rumor or gaps, 1 one primary source, 2 primary plus confirmation. Setup and trend: 0 downtrend, 1 base or neutral, 2 uptrend with high relative strength. Valuation gap: 0 fair or rich, 1 small discount, 2 margin of safety of 25 percent or more. Not priced in: 0 moved more than 2 ATR, 1 partly moved, 2 not yet reacted. Liquidity: 0 near the floors, 1 adequate, 2 deep.
  File at 65 or more; 75 or more when the regime is risk-off (index below its 200-session average, or elevated VIX). Below: watchlist.
- At most 2 theses per sector or theme in one sweep (the sector is the radar profile's sector map). Write correlated_with in the rationale and the sweep report.
- Discovery rule: at least 2 of the sweep's theses from outside the 50 largest US companies by market cap, unless none qualify (then say so). Not checkable today (no market cap data): the Analyst reports how many ideas came from the most famous names and says "not checkable".
- Long only: no shorts, options or leverage.
- Earnings: a RUN-UP plan exits before the report; a THROUGH-PRINT plan is not proposed unless I ask (a stop does not cap an earnings gap).
- A price already above the entry zone when the idea is read: do not chase; re-evaluate.
- Language: my own-idea reports in English (change to Spanish if you prefer); a user idea is answered in its own language.
