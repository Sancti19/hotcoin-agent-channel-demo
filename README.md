# Agent Channel Operations Demo: Hotcoin

**The weekly operations behind a crypto exchange's agent (affiliate) program: checking the data, calculating rebates, reconciling payouts and reporting to the team.**
Built with **Excel, MySQL, Python and Gamma**.

> **Mock data.** Built by Blaise Hilary for the Channel Operations role at Hotcoin. Not affiliated with Hotcoin, and it contains no Hotcoin data. Fee rates and the API rebate rule come from public sources ([listed below](#how-the-rebate-program-works)). Agents, users, trades and payouts are generated.

**Quick links:** [Excel workbook](excel/Agent_Channel_Workbook.xlsx) · [SQL queries](sql/02_queries.sql) · [Weekly report](reports/Weekly_Report_2026-11-23.pdf) · [Data](data/)

---

## At a glance

| | |
| --- | --- |
| Period | 5 Oct – 29 Nov 2026 (8 weeks, Monday–Sunday, UTC) |
| Agents | 30 across 8 countries (28 active, 2 dormant) |
| Referred users | 1,796 |
| Trading volume | 297.3M USDT (97.7% futures) |
| November rebates | 20,503.62 USDT calculated · 20,490.96 USDT paid |

## What I found

1. **5 payout errors worth 440.00 USDT.** 2 agents were underpaid, 2 overpaid, and 1 payment was missed entirely (184.22 USDT to AG026 for the week of 2 Nov). The net gap is only 12.66 USDT, which hides an error 35× larger.
2. **One agent shows a wash-trading pattern.** AG027's 3 users produced 18.5% of all November fees, 98.2% of it through API orders. That's about 3.4M USDT per trader per week against a median of 64K across all agents. It earned 1,610.54 USDT in rebates. **Recommendation:** hold its rebates and review them under the exchange's abnormal-trading rule.
3. **241.23 USDT of rebates never reached 9 agents.** 12 referred users were registered under mistyped agent codes (`AGO28` with a letter O instead of a zero, `AG-002` with an extra hyphen). This is the classic "my rebate is missing" ticket. Fixing the codes also keeps AG012 at Gold instead of dropping it to Silver.
4. **37 data errors caught before any rebate was calculated:** 10 duplicate user IDs (which double-count 13 trade rows in a SQL join), 12 users under unknown agent codes, and 15 trades with a zero or negative fee, which understates fees by about 564 USDT.
5. **Spot is 2% of volume but 10% of fees.** Spot fees (0.20%) are about 5× futures fees per dollar traded, so agents who bring spot traders are worth more than their volume suggests.

## The problem this solves

Exchanges grow through agents: KOLs, community leaders and trading groups who refer traders and earn a share (a **rebate**) of the fees those traders pay. The operations team behind the program has to:

- keep agent records and ledgers accurate,
- pay every rebate correctly and on time,
- catch abuse before it costs money, and
- tell the business each week what's working.

This project runs that loop end to end on a realistic dataset.

## What's inside

| Folder | Tool | What it shows |
| --- | --- | --- |
| [`excel/`](excel/) | Excel | Data checks, rebate calculator, payout reconciliation, weekly summary, pivot tables |
| [`sql/`](sql/) | MySQL | Schema and load script, 4 clean views, 3 data checks and 5 business queries, with saved results. Totals match Excel to the cent |
| [`reports/`](reports/) | Gamma | Weekly report for 23–29 Nov 2026 |
| [`python/`](python/) | Python | Data generator (fixed seed, identical output every run) and a one-command weekly checks script |
| [`data/`](data/) | CSV | 5 tables plus a data dictionary |

## How the rebate program works

```
Weekly rebate = tier rate × (manual-order fees + API-order fees × 0.65)
```

An agent's tier is the **lower** of the two tiers it qualifies for, based on the previous month's results.

| Tier | Active referred traders | Monthly fees (USDT) | Rebate rate |
| --- | --- | --- | --- |
| Bronze | 0+ | 0+ | 20% |
| Silver | 10+ | 1,000+ | 30% |
| Gold | 25+ | 2,500+ | 40% |
| Platinum | 50+ | 8,000+ | 50% |

**Example:** a Gold agent whose users paid 800 USDT in manual-order fees and 200 USDT in API-order fees earns 0.40 × (800 + 200 × 0.65) = **372.00 USDT**.

| Input | Value | Source |
| --- | --- | --- |
| Spot fee | 0.20% | [CoinCarp: Hotcoin review](https://www.coincarp.com/learn/hotcoin-review/) |
| Futures fees | 0.02% maker / 0.06% taker | [CoinGecko: Hotcoin Futures](https://www.coingecko.com/en/exchanges/hotcoin-futures) |
| API-order rebates | Settled at 65% of the normal rate | [TechFlow: Hotcoin API trading rules](https://www.techflowpost.com/en-US/article/24593) |
| Tiers, thresholds, agents, users, volumes | Assumed | — |

## Data

| Table | Rows | One row per |
| --- | --- | --- |
| `agents` | 30 | Agent: type, country, BD owner, tier, status |
| `users` | 1,806 (1,796 unique) | Referred user: agent, signup, KYC, first trade |
| `trades` | 3,864 | User × week × product × order type: volume, fee, liquidations |
| `payouts` | 111 | Agent × November week: rebate actually paid |
| `rules` | 4 | Tier: thresholds and rebate rate |

All amounts are in USDT. The errors were planted on purpose so the checks have something real to catch. Column definitions are in [`data/data_dictionary.md`](data/data_dictionary.md).

## Excel workbook

[`excel/Agent_Channel_Workbook.xlsx`](excel/Agent_Channel_Workbook.xlsx)

Every number is a live formula (about 27,600 of them), so changing a rule or a data row updates every tab.

| Tab | What it does |
| --- | --- |
| Data_Checks | Counts every data problem before any calculation runs, plus a fix list of mistyped agent codes and the rebate each agent is owed |
| Tier_Review | Recalculates each agent's tier from October results and compares it with the tier on file |
| Rebate_Calc | Rebate payable per agent per November week, using tier rates and the API rule |
| Payout_Check | Calculated vs paid for all 120 agent-weeks, with the difference and a status (OK / Underpaid / Overpaid / Missing) |
| Risk_Screen | Flags agents with a wash-trading pattern (adjustable thresholds) and dormant agents |
| Weekly_Summary | Report week vs previous week, an 8-week trend and charts. Change one cell to report any week |
| Breakdowns | November by product, country, agent type and tier, plus the top 10 agents |
| Pivots | PivotTable of fees by agent and week, with slicers |
| Rules, Agents, Users, Trades, Payouts | The data. Grey headers mark calculated helper columns; problem rows are highlighted |

Techniques used: Excel Tables, named ranges, SUMIFS/COUNTIFS, INDEX/MATCH, SUMPRODUCT, conditional formatting, input cells kept apart from formulas, charts, PivotTables and slicers.

**Payout check:** 5 errors out of 120 agent-weeks.

![Payout check](images/payout_check.png)

**Data checks:** problems caught before any rebate is calculated.

![Data checks](images/data_checks.png)

**Risk screen:** AG027 flagged for review.

![Risk screen](images/risk_screen.png)

**Weekly summary:** 23–29 Nov vs the week before.

![Weekly summary](images/weekly_summary.png)

## SQL queries

[`sql/01_schema.sql`](sql/01_schema.sql) creates the tables and loads the CSVs. It uses DECIMAL for money and a settings table that mirrors the Excel Rules tab, so no query hard-codes a rate. [`sql/02_queries.sql`](sql/02_queries.sql) builds 4 clean views, then answers 8 questions. Every result is saved in [`sql/results/`](sql/results/).

| # | Question | Result |
| --- | --- | --- |
| A1 | How many user rows are repeated, and how many trades would a naive join double-count? | 10 rows, 13 trades |
| A2 | Which users sit under a mistyped agent code, and what is each agent owed? | 12 users, 241.23 USDT owed to 9 agents |
| A3 | Which trades have volume but no fee, and how much fee is missing? | 15 trades, 564.46 USDT |
| Q1 | What rebate does each agent earn per week? | 20,503.62 USDT, matching Excel to the cent |
| Q2 | Where does the payout ledger disagree with the calculation? | 5 errors worth 440.00 USDT |
| Q3 | Who are the top 10 agents this week, and how did they move? | Ranked list with week-on-week change |
| Q4 | Which agents have gone dormant? | AG008 and AG019 |
| Q5 | Which agents look like wash trading? | AG027: 52× the median volume per trader, 98% API |

Techniques used: views, CTEs, window functions (`ROW_NUMBER`, `LAG`, `RANK`, `COUNT() OVER`), conditional aggregation, a calendar × agent grid so `LAG` compares adjacent weeks, a median without a `MEDIAN()` function, and a workaround for MySQL's missing `FULL OUTER JOIN`.

## Python

| Script | What it does |
| --- | --- |
| [`generate_data.py`](python/generate_data.py) | Builds the 5 CSVs: lopsided agent sizes, users whose activity fades, futures-heavy volume, a market-shock week, and the planted errors. Fixed seed, so the output is identical on every run. |
| [`channel_checks.py`](python/channel_checks.py) | Runs the whole Monday routine in one command: data checks, tier review, rebates, payout reconciliation, risk screen and weekly KPIs. Saves the numbers as Markdown for the weekly report. |

`channel_checks.py` is a third, independent calculation. Its totals (20,503.62 USDT payable, 440.00 USDT of payout errors, 241.23 USDT owed) match Excel and SQL exactly. The output for 23–29 Nov is in [`reports/weekly_numbers_2026-11-23.md`](reports/weekly_numbers_2026-11-23.md).

## Weekly report

[`reports/Weekly_Report_2026-11-23.pdf`](https://github.com/Sancti19/hotcoin-agent-channel-demo/blob/main/reports/Weekly_Report_2026-11-23.pdf.pdf), made in Gamma: headline numbers, top movers, issues found, and next actions with owners.

## How to reproduce

```bash
# 1. Regenerate the data (fixed seed, so the output is identical every time)
pip install -r python/requirements.txt
python python/generate_data.py data/

# 2. MySQL 8, from the repository root
mysql --local-infile=1 -u root -p < sql/01_schema.sql
mysql -u root -p < sql/02_queries.sql

# 3. Weekly checks report for any week
python python/channel_checks.py --week 2026-11-23 --markdown reports/weekly_numbers_2026-11-23.md
```

The Excel workbook needs nothing installed. Open it and every tab is ready.

## How this maps to the role

| Role responsibility | Where it's shown |
| --- | --- |
| Data collection, information maintenance, status updates | `agents` table (status, tier, BD owner), Data_Checks |
| Agent policies and rebate rules | Rebate rules above, Rules tab, Tier_Review |
| Collecting, entering, verifying and analysing channel data | Data_Checks, Rebate_Calc, Risk_Screen, SQL queries |
| Weekly, monthly and business reports | Weekly_Summary, weekly report |
| Reward distribution | Payout_Check: every payout checked against the calculated rebate |
| Agent and BD inquiries, issue follow-up | Missing rebates and payout errors traced to their cause |
| CRM, agent ledgers, issue tracking | Agents tab, payout ledger, Payout_Check |
| Spot and futures concepts | Fee model, API order rules, liquidations data |
| Excel functions and pivot tables, SQL, BI | Excel workbook, `sql/` |
| Data scripting (Python) | `generate_data.py`, `channel_checks.py`: the weekly routine automated |

## About me

**Blaise Hilary**, data analyst and Web3 community and operations lead, based in Kigali, Rwanda.

- Led Roxom's African creator campaign: 30 creators, 264 videos in one month, 700K+ views.
- Africa Lead at peaq: ran a DePIN summit for 500+ students and turned 100+ of them into active users.
- Data analyst: Power BI dashboards and Python/SQL pipelines for business reporting.
- Trader on Binance, Bybit, OKX, KuCoin, MEXC and Bitget (spot and futures), and Uniswap.

[LinkedIn](https://linkedin.com/in/blaise-hilary) · [GitHub](https://github.com/Sancti19) · blaisehilary19@gmail.com
