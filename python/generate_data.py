"""
Generate the mock dataset for the Agent Channel Operations Demo.

The data imitates the agent (affiliate) channel of a crypto exchange:
agents refer users, users trade spot and futures, and agents earn a
rebate on the fees their users pay. Errors are planted on purpose so the
data checks in Excel, SQL and Python have something real to find.

The seed is fixed, so every run writes exactly the same files.

Usage (from the repository root):
    pip install -r python/requirements.txt
    python python/generate_data.py data/
    python python/generate_data.py data/ --answer-key answer_key.csv   # optional

Outputs: rules.csv, agents.csv, users.csv, trades.csv, payouts.csv
"""

import argparse
from datetime import date, timedelta
from pathlib import Path

import numpy as np
import pandas as pd

# ---------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------
SEED = 42
PERIOD_END = date(2026, 11, 29)
WEEKS = [date(2026, 10, 5) + timedelta(weeks=i) for i in range(8)]   # Mondays
OCT_WEEKS, NOV_WEEKS = WEEKS[:4], WEEKS[4:]
VOLATILE_WEEK = date(2026, 10, 12)        # market shock: liquidations jump

FEE_RATE = {"spot": 0.002,                # 0.20% base spot fee (public)
            "futures_manual": 0.00044,    # 60% taker 0.06% + 40% maker 0.02%
            "futures_api": 0.0003}        # API orders assumed maker-heavy
API_FACTOR = 0.65                         # API rebates settle at 65% (public rule)

RULES = pd.DataFrame({
    "tier": ["Bronze", "Silver", "Gold", "Platinum"],
    "min_active_traders": [0, 10, 25, 50],
    "min_monthly_fees_usdt": [0, 1000, 2500, 8000],
    "rebate_rate": [0.20, 0.30, 0.40, 0.50],
})

N_AGENTS = 30
AGENTS_PER_COUNTRY = {"Nigeria": 9, "Kenya": 5, "Ghana": 4, "South Africa": 4,
                      "Rwanda": 2, "Uganda": 2, "Vietnam": 2, "Turkey": 2}
AGENTS_PER_TYPE = {"KOL": 12, "Community": 9, "Trading group": 6, "Academy": 3}
NAME_PREFIX = {
    "Nigeria": ["Naija", "Lagos", "Eko", "Abuja", "Ibadan", "Kano", "Enugu", "Niger", "Calabar"],
    "Kenya": ["Nairobi", "Rift", "Mombasa", "Savanna", "Kisumu"],
    "Ghana": ["Accra", "Volta", "Kumasi", "Tema"],
    "South Africa": ["Jozi", "Cape", "Durban", "Protea"],
    "Rwanda": ["Kigali", "Kivu"], "Uganda": ["Kampala", "Nile"],
    "Vietnam": ["Mekong", "Saigon"], "Turkey": ["Bosphorus", "Anatolia"],
}
NAME_SUFFIX = {"KOL": "Crypto", "Community": "Traders Club",
               "Trading group": "Signals", "Academy": "Academy"}

WASH_AGENT = "AG027"                      # planted wash-trading pattern
DORMANT_AGENTS = ["AG008", "AG019"]       # stop trading in November


# ---------------------------------------------------------------------------
# Builders. Each takes the shared random generator; the order of the calls
# in main() fixes the order of the random draws, and so the output.
# ---------------------------------------------------------------------------
def make_agents(rng):
    """30 agents with country, type, BD owner, and a lopsided 'reach'."""
    countries = [c for c, n in AGENTS_PER_COUNTRY.items() for _ in range(n)]
    types = [t for t, n in AGENTS_PER_TYPE.items() for _ in range(n)]
    rng.shuffle(countries)
    rng.shuffle(types)

    used = {c: 0 for c in NAME_PREFIX}
    prefixes = []
    for c in countries:                   # names match the agent's country
        prefixes.append(NAME_PREFIX[c][used[c]])
        used[c] += 1

    bd_owner = rng.choice(["BD01", "BD02", "BD03"], N_AGENTS)
    onboarded = [date(2026, 3, 1) + timedelta(days=int(d)) for d in rng.integers(0, 200, N_AGENTS)]
    referral_code = [f"HC{rng.integers(100000, 999999)}" for _ in range(N_AGENTS)]
    agents = pd.DataFrame({
        "agent_id": [f"AG{i:03d}" for i in range(1, N_AGENTS + 1)],
        "agent_name": [f"{prefixes[i]} {NAME_SUFFIX[types[i]]}" for i in range(N_AGENTS)],
        "agent_type": types,
        "country": countries,
        "bd_owner": bd_owner,
        "onboarded_date": onboarded,
        "referral_code": referral_code,
    })

    # Lognormal reach: a few big agents, many small ones (realistic skew)
    reach = (rng.lognormal(4.0, 0.9, N_AGENTS) + 10).round().astype(int)

    # The wash-trading agent: a trading group with only 3 users
    wash = agents.agent_id == WASH_AGENT
    agents.loc[wash, ["agent_type", "agent_name"]] = [
        "Trading group", prefixes[int(WASH_AGENT[2:]) - 1] + " Quant Signals"]
    reach[wash] = 3
    return agents, reach


def make_users(rng, agents, reach):
    """Referred users: signup after the agent joined, KYC, first trade."""
    rows, uid = [], 100001
    for i, agent in agents.iterrows():
        for _ in range(reach[i]):
            start = agent.onboarded_date
            signup = start + timedelta(days=int(rng.integers(0, (PERIOD_END - start).days + 1)))
            kyc = rng.choice(["Verified", "Pending", "Rejected"], p=[.72, .2, .08])
            first_trade = (signup + timedelta(days=int(rng.integers(0, 15)))
                           if (kyc == "Verified" and rng.random() < .6) else None)
            if agent.agent_id == WASH_AGENT:
                kyc, first_trade, signup = "Verified", date(2026, 10, 6), date(2026, 10, 5)
            if first_trade and first_trade > PERIOD_END:
                first_trade = None
            rows.append(dict(uid=f"U{uid}", agent_id=agent.agent_id, signup_date=signup,
                             kyc_status=kyc, first_trade_date=first_trade))
            uid += 1
    return pd.DataFrame(rows)


def make_trades(rng, agents, users):
    """Weekly trading per user: fading activity, futures-heavy, API for trading groups."""
    agent_type = dict(zip(agents.agent_id, agents.agent_type))
    agent_size = dict(zip(agents.agent_id, rng.lognormal(0, 0.5, N_AGENTS)))
    rows = []
    for u in users.itertuples():
        if u.first_trade_date is None:
            continue
        for week in WEEKS:
            if week + timedelta(days=6) < u.first_trade_date:
                continue
            weeks_since_first = (week - u.first_trade_date).days // 7
            if u.agent_id == WASH_AGENT:          # huge, almost all-API volume
                for source in ["api", "manual"]:
                    volume = rng.uniform(2.5e6, 4e6) if source == "api" else rng.uniform(4e4, 9e4)
                    rows.append([week, u.uid, "futures", source, volume, 0])
                continue
            # chance of trading this week fades from 75% towards 30%
            if rng.random() > 0.3 + 0.45 * (0.85 ** max(weeks_since_first, 0)):
                continue
            futures = rng.lognormal(np.log(40000), 1.1) * agent_size[u.agent_id]
            if agent_type[u.agent_id] == "Trading group" and rng.random() < .5:
                rows.append([week, u.uid, "futures", "api", futures * 0.6, 0])
                futures *= 0.4
            liquidations = rng.poisson(0.45 if week == VOLATILE_WEEK else 0.07)
            rows.append([week, u.uid, "futures", "manual", futures, liquidations])
            if rng.random() < .6:
                rows.append([week, u.uid, "spot", "manual", rng.lognormal(np.log(3000), 1.0), 0])

    trades = pd.DataFrame(rows, columns=["week_start", "uid", "product", "order_source",
                                         "volume_usdt", "liquidations"])
    dormant_users = users[users.agent_id.isin(DORMANT_AGENTS)].uid
    trades = trades[~(trades.uid.isin(dormant_users) & (trades.week_start >= NOV_WEEKS[0]))]
    trades["volume_usdt"] = trades.volume_usdt.round(2)
    rate = np.where(trades["product"] == "spot", FEE_RATE["spot"],
                    np.where(trades.order_source == "api", FEE_RATE["futures_api"],
                             FEE_RATE["futures_manual"]))
    trades["fee_usdt"] = (trades.volume_usdt * rate).round(4)
    trades["order_source"] = trades.order_source.map({"api": "API", "manual": "Manual"})
    return trades[["week_start", "uid", "product", "order_source",
                   "volume_usdt", "fee_usdt", "liquidations"]]


def tier_for(active_traders, fees):
    """Tier = the lower of the tier by active traders and the tier by fees."""
    by_traders = (RULES.min_active_traders <= active_traders).sum() - 1
    by_fees = (RULES.min_monthly_fees_usdt <= fees).sum() - 1
    return RULES.tier[min(by_traders, by_fees)]


def assign_tiers(agents, users, trades):
    """Set each agent's November tier from clean October results."""
    merged = trades.merge(users[["uid", "agent_id"]], on="uid")
    october = (merged[merged.week_start.isin(OCT_WEEKS)]
               .groupby("agent_id").agg(active=("uid", "nunique"), fees=("fee_usdt", "sum")))
    tiers = october.apply(lambda r: tier_for(r.active, r.fees), axis=1)
    agents["tier"] = agents.agent_id.map(tiers).fillna("Bronze")
    active_in_nov = merged[merged.week_start.isin(NOV_WEEKS)].agent_id.unique()
    agents["status"] = np.where(agents.agent_id.isin(active_in_nov), "Active", "Dormant")


def plant_data_errors(rng, users, trades, key):
    """12 mistyped agent codes and 15 trades with a zero or negative fee."""
    trading_users = users[users.first_trade_date.notna() & (users.agent_id != WASH_AGENT)].uid.values
    for k, uid in enumerate(rng.choice(trading_users, 12, replace=False)):
        real = users.loc[users.uid == uid, "agent_id"].item()
        typo = real.replace("0", "O", 1) if k % 2 == 0 else "AG-" + real[2:]   # AGO28 / AG-002
        users.loc[users.uid == uid, "agent_id"] = typo
        key.append(("mistyped_agent_code", uid, f"{real} -> {typo}"))

    for k, i in enumerate(rng.choice(trades.index[trades.volume_usdt > 100], 15, replace=False)):
        trades.loc[i, "fee_usdt"] = 0.0 if k < 10 else -round(trades.loc[i, "fee_usdt"], 4)
        key.append(("bad_fee", trades.loc[i, "uid"], f"{trades.loc[i, 'week_start']} {trades.loc[i, 'product']}"))


def make_payouts(rng, agents, users, trades, key):
    """November payout ledger: the correct rebate, then 5 planted payout errors."""
    rate = dict(zip(RULES.tier, RULES.rebate_rate))
    tier = dict(zip(agents.agent_id, agents.tier))
    m = trades.merge(users[["uid", "agent_id"]], on="uid")
    m = m[m.agent_id.isin(agents.agent_id) & m.week_start.isin(NOV_WEEKS)]
    m["base"] = np.where(m.order_source == "API", m.fee_usdt * API_FACTOR, m.fee_usdt)

    ledger = m.groupby(["week_start", "agent_id"]).base.sum().reset_index()
    ledger["rebate_paid_usdt"] = (ledger.base * ledger.agent_id.map(tier).map(rate)).round(2)
    ledger = ledger.drop(columns="base")
    ledger["paid_date"] = ledger.week_start + timedelta(days=8)
    ledger["status"] = "Paid"

    eligible = ledger.index[(ledger.rebate_paid_usdt > ledger.rebate_paid_usdt.median())
                            & (ledger.agent_id != WASH_AGENT)]
    picks = rng.choice(eligible, 5, replace=False)
    for k, i in enumerate(picks):
        row = ledger.loc[i]
        if k < 2:
            ledger.loc[i, "rebate_paid_usdt"] = round(row.rebate_paid_usdt * 0.75, 2)
            key.append(("underpaid", row.agent_id, str(row.week_start)))
        elif k < 4:
            ledger.loc[i, "rebate_paid_usdt"] = round(row.rebate_paid_usdt * 1.2, 2)
            key.append(("overpaid", row.agent_id, str(row.week_start)))
        else:
            key.append(("missing_payout", row.agent_id, str(row.week_start)))
    return ledger.drop(index=picks[4]).reset_index(drop=True)


def add_duplicate_users(users, key):
    """Repeat 10 user rows, as a messy upstream feed would."""
    dups = users.sample(10, random_state=7)
    key.extend(("duplicate_uid", uid, "") for uid in dups.uid)
    return pd.concat([users, dups]).sample(frac=1, random_state=3).reset_index(drop=True)


# ---------------------------------------------------------------------------
def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("out_dir", help="folder to write the CSVs to, e.g. data/")
    parser.add_argument("--answer-key", help="optional path for a CSV listing every planted error")
    args = parser.parse_args()

    rng = np.random.default_rng(SEED)
    key = []
    agents, reach = make_agents(rng)
    users = make_users(rng, agents, reach)
    trades = make_trades(rng, agents, users)
    assign_tiers(agents, users, trades)
    plant_data_errors(rng, users, trades, key)
    payouts = make_payouts(rng, agents, users, trades, key)
    users = add_duplicate_users(users, key)
    key.append(("wash_trading_pattern", WASH_AGENT, "3 users, ~98% API futures volume"))

    agents = agents[["agent_id", "agent_name", "agent_type", "country", "bd_owner",
                     "referral_code", "onboarded_date", "tier", "status"]]
    trades = trades.sort_values(["week_start", "uid", "product", "order_source"]).reset_index(drop=True)

    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    tables = {"rules": RULES, "agents": agents, "users": users, "trades": trades, "payouts": payouts}
    for name, df in tables.items():
        df.to_csv(out / f"{name}.csv", index=False)
        print(f"{name + '.csv':<13} {len(df):>5} rows")
    if args.answer_key:
        pd.DataFrame(key, columns=["error", "id", "detail"]).to_csv(args.answer_key, index=False)
        print(f"answer key    {len(key):>5} planted errors -> {args.answer_key}")


if __name__ == "__main__":
    main()
