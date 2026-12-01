-- =====================================================================
-- Agent Channel Operations Demo: analysis queries (MySQL 8)
-- Run after 01_schema.sql. Each query starts with the business question
-- it answers. Results are saved in sql/results/.
--
--   Part 1  Clean views     users_clean, trades_attributed, rebate_calc, payout_check
--   Part 2  Data checks     A1 duplicate users, A2 mistyped agent codes, A3 bad fees
--   Part 3  Business        Q1 rebates, Q2 payout errors, Q3 top agents week-on-week,
--                           Q4 dormant agents, Q5 wash-trading screen
-- =====================================================================

USE agent_channel;

SET @report_week = '2026-11-23';   -- Monday of the week being reported
SET @pay_month   = (SELECT value FROM settings WHERE setting = 'pay_month');
SET @api_factor  = (SELECT value FROM settings WHERE setting = 'api_factor');
SET @review_month = (SELECT value FROM settings WHERE setting = 'review_month');


-- =====================================================================
-- PART 1: CLEAN VIEWS
-- =====================================================================

-- One row per user. The raw feed repeats 10 uids; joining it directly
-- would double-count their trades.
CREATE OR REPLACE VIEW users_clean AS
SELECT uid, agent_id, signup_date, kyc_status, first_trade_date
FROM (
    SELECT u.*,
           ROW_NUMBER() OVER (PARTITION BY u.uid ORDER BY u.signup_date) AS rn
    FROM users u
) ranked
WHERE rn = 1;

-- Trades that can be credited to a real agent: user found, agent code valid.
CREATE OR REPLACE VIEW trades_attributed AS
SELECT t.*, u.agent_id
FROM trades t
JOIN users_clean u ON u.uid = t.uid
JOIN agents a      ON a.agent_id = u.agent_id;

-- Rebate payable per agent per week in the pay month:
-- tier rate x (manual-order fees + API-order fees x API factor)
CREATE OR REPLACE VIEW rebate_calc AS
SELECT ta.week_start,
       ta.agent_id,
       a.agent_name,
       a.tier,
       r.rebate_rate,
       COUNT(DISTINCT ta.uid)                                              AS active_traders,
       SUM(CASE WHEN ta.order_source = 'Manual' THEN ta.fee_usdt ELSE 0 END) AS manual_fees,
       SUM(CASE WHEN ta.order_source = 'API'    THEN ta.fee_usdt ELSE 0 END) AS api_fees,
       ROUND(r.rebate_rate * (
             SUM(CASE WHEN ta.order_source = 'Manual' THEN ta.fee_usdt ELSE 0 END)
           + SUM(CASE WHEN ta.order_source = 'API'    THEN ta.fee_usdt ELSE 0 END) * s.api_factor
       ), 2)                                                               AS rebate_payable
FROM trades_attributed ta
JOIN agents a ON a.agent_id = ta.agent_id
JOIN rules  r ON r.tier = a.tier
CROSS JOIN (SELECT MAX(CASE WHEN setting = 'api_factor' THEN value END) AS api_factor,
                   MAX(CASE WHEN setting = 'pay_month'  THEN value END) AS pay_month
            FROM settings) s
WHERE YEAR(ta.week_start) * 100 + MONTH(ta.week_start) = s.pay_month
GROUP BY ta.week_start, ta.agent_id, a.agent_name, a.tier, r.rebate_rate, s.api_factor;

-- Calculated vs paid for every agent-week. MySQL has no FULL OUTER JOIN,
-- so the second half catches payouts with nothing owed.
CREATE OR REPLACE VIEW payout_check AS
SELECT c.week_start,
       c.agent_id,
       c.agent_name,
       c.rebate_payable,
       p.rebate_paid_usdt,
       ROUND(COALESCE(p.rebate_paid_usdt, 0) - c.rebate_payable, 2) AS difference,
       CASE
           WHEN p.agent_id IS NULL                              THEN 'Missing'
           WHEN ABS(p.rebate_paid_usdt - c.rebate_payable) <= 0.01 THEN 'OK'
           WHEN p.rebate_paid_usdt > c.rebate_payable            THEN 'Overpaid'
           ELSE 'Underpaid'
       END AS status
FROM rebate_calc c
LEFT JOIN payouts p ON p.agent_id = c.agent_id AND p.week_start = c.week_start
UNION ALL
SELECT p.week_start, p.agent_id, a.agent_name, 0, p.rebate_paid_usdt,
       p.rebate_paid_usdt, 'Paid, nothing owed'
FROM payouts p
JOIN agents a ON a.agent_id = p.agent_id
LEFT JOIN rebate_calc c ON c.agent_id = p.agent_id AND c.week_start = p.week_start
WHERE c.agent_id IS NULL;


-- =====================================================================
-- PART 2: DATA CHECKS (run before any rebate is paid)
-- =====================================================================

-- A1. How many user rows are repeated, and how many trade rows would a
--     naive join double-count?   Expected: 10 repeated rows, 13 trade rows
-- result: a1_duplicate_users
SELECT
    (SELECT COUNT(*) - COUNT(DISTINCT uid) FROM users)                     AS repeated_user_rows,
    (SELECT COUNT(*) FROM trades t JOIN users u       ON u.uid = t.uid)
  - (SELECT COUNT(*) FROM trades t JOIN users_clean u ON u.uid = t.uid)    AS double_counted_trade_rows;

-- A2. Which users sit under a mistyped agent code, which agent did they
--     mean, and what rebate is that agent owed for the pay month?
--     Expected: 12 users, 241.23 USDT owed to 9 agents
-- result: a2_mistyped_agent_codes
WITH orphans AS (
    SELECT u.uid,
           u.agent_id                                              AS code_on_file,
           REPLACE(REPLACE(u.agent_id, 'AGO', 'AG0'), 'AG-', 'AG') AS intended_agent
    FROM users_clean u
    LEFT JOIN agents a ON a.agent_id = u.agent_id
    WHERE a.agent_id IS NULL
),
owed AS (
    SELECT o.uid, o.code_on_file, o.intended_agent, a.tier,
           COALESCE(SUM(CASE WHEN t.order_source = 'Manual' THEN t.fee_usdt END), 0) AS manual_fees,
           COALESCE(SUM(CASE WHEN t.order_source = 'API'    THEN t.fee_usdt END), 0) AS api_fees,
           r.rebate_rate
    FROM orphans o
    JOIN agents a ON a.agent_id = o.intended_agent
    JOIN rules  r ON r.tier = a.tier
    LEFT JOIN trades t ON t.uid = o.uid
                      AND YEAR(t.week_start) * 100 + MONTH(t.week_start) = @pay_month
    GROUP BY o.uid, o.code_on_file, o.intended_agent, a.tier, r.rebate_rate
)
SELECT uid, code_on_file, intended_agent, tier,
       ROUND(manual_fees, 2)                                           AS manual_fees,
       ROUND(api_fees, 2)                                              AS api_fees,
       ROUND(rebate_rate * (manual_fees + api_fees * @api_factor), 2) AS rebate_owed
FROM owed
UNION ALL
SELECT 'TOTAL', CONCAT(COUNT(*), ' users'),
       CONCAT(COUNT(DISTINCT CASE WHEN manual_fees + api_fees > 0 THEN intended_agent END), ' agents owed'), NULL,
       ROUND(SUM(manual_fees), 2), ROUND(SUM(api_fees), 2),
       ROUND(SUM(rebate_rate * (manual_fees + api_fees * @api_factor)), 2)
FROM owed;

-- A3. Which trades have volume but a zero or negative fee, and how much
--     fee is missing?   Expected: 15 trades, about 564.46 USDT understated
-- result: a3_bad_fees
WITH rates AS (
    SELECT MAX(CASE WHEN setting = 'spot_fee'       THEN value END) AS spot_fee,
           MAX(CASE WHEN setting = 'fut_fee_manual' THEN value END) AS fut_fee_manual,
           MAX(CASE WHEN setting = 'fut_fee_api'    THEN value END) AS fut_fee_api
    FROM settings
),
bad AS (
    SELECT t.week_start, t.uid, t.product, t.order_source, t.volume_usdt, t.fee_usdt,
           t.volume_usdt * CASE WHEN t.product = 'spot'       THEN r.spot_fee
                                WHEN t.order_source = 'API'   THEN r.fut_fee_api
                                ELSE r.fut_fee_manual END       AS expected_fee
    FROM trades t
    CROSS JOIN rates r
    WHERE t.volume_usdt > 0 AND t.fee_usdt <= 0
)
SELECT week_start, uid, product, order_source, volume_usdt, fee_usdt,
       ROUND(expected_fee, 2)            AS expected_fee,
       ROUND(expected_fee - fee_usdt, 2) AS fee_missing
FROM bad
UNION ALL
SELECT NULL, 'TOTAL', CONCAT(COUNT(*), ' trades'), NULL, NULL, NULL, NULL,
       ROUND(SUM(expected_fee - fee_usdt), 2)
FROM bad;


-- =====================================================================
-- PART 3: BUSINESS QUERIES
-- =====================================================================

-- Q1. What rebate does each agent earn per week in the pay month?
--     Must match the Excel workbook: 20,503.62 USDT
-- result: q1_rebates_by_agent_week
SELECT week_start, agent_id, agent_name, tier, rebate_rate, active_traders,
       ROUND(manual_fees, 2) AS manual_fees,
       ROUND(api_fees, 2)    AS api_fees,
       rebate_payable
FROM rebate_calc
ORDER BY week_start, agent_id;

-- result: q1_total
SELECT COUNT(*)                     AS agent_weeks,
       ROUND(SUM(rebate_payable), 2) AS total_rebate_payable
FROM rebate_calc;

-- Q2. Where does the payout ledger disagree with the calculation?
--     Expected: 5 errors (2 underpaid, 2 overpaid, 1 missing) worth 440.00 USDT
-- result: q2_payout_errors
SELECT week_start, agent_id, agent_name, rebate_payable, rebate_paid_usdt, difference, status
FROM payout_check
WHERE status <> 'OK'
ORDER BY week_start, agent_id;

-- result: q2_summary
SELECT status,
       COUNT(*)                         AS agent_weeks,
       ROUND(SUM(ABS(difference)), 2)   AS total_abs_difference_usdt,
       ROUND(SUM(rebate_payable), 2)    AS payable_usdt,
       ROUND(SUM(COALESCE(rebate_paid_usdt, 0)), 2) AS paid_usdt
FROM payout_check
GROUP BY status
ORDER BY FIELD(status, 'Underpaid', 'Overpaid', 'Missing', 'Paid, nothing owed', 'OK');

-- Q3. Who are the top 10 agents by fees in the report week, and how did
--     they move against the week before? Agents with no trades in a week
--     get a 0 row (calendar x agents), so LAG always compares adjacent weeks.
-- result: q3_top_agents_wow
WITH weeks AS (
    SELECT DISTINCT week_start FROM trades
),
weekly AS (
    SELECT w.week_start, a.agent_id, a.agent_name,
           COALESCE(SUM(ta.fee_usdt), 0) AS fees
    FROM weeks w
    CROSS JOIN agents a
    LEFT JOIN trades_attributed ta
           ON ta.agent_id = a.agent_id AND ta.week_start = w.week_start
    GROUP BY w.week_start, a.agent_id, a.agent_name
),
with_prev AS (
    SELECT weekly.*,
           LAG(fees) OVER (PARTITION BY agent_id ORDER BY week_start) AS prev_fees
    FROM weekly
)
SELECT RANK() OVER (ORDER BY fees DESC)                          AS rank_this_week,
       agent_id, agent_name,
       ROUND(fees, 2)                                            AS fees_this_week,
       ROUND(prev_fees, 2)                                       AS fees_last_week,
       ROUND(fees - prev_fees, 2)                                AS change_usdt,
       ROUND(100 * (fees - prev_fees) / NULLIF(prev_fees, 0), 1) AS change_pct
FROM with_prev
WHERE week_start = @report_week
ORDER BY fees DESC
LIMIT 10;

-- Q4. Which agents have gone dormant (no trading in the pay month), and
--     what were they worth in the review month (October)?   Expected: AG008, AG019
-- result: q4_dormant_agents
SELECT a.agent_id, a.agent_name, a.agent_type, a.country, a.bd_owner,
       MAX(ta.week_start)                                          AS last_active_week,
       COUNT(DISTINCT ta.uid)                                      AS traders_ever,
       ROUND(SUM(CASE WHEN YEAR(ta.week_start) * 100 + MONTH(ta.week_start) = @review_month
                      THEN ta.fee_usdt ELSE 0 END), 2)             AS fees_review_month,
       'BD follow-up this week'                                    AS action
FROM agents a
LEFT JOIN trades_attributed ta ON ta.agent_id = a.agent_id
GROUP BY a.agent_id, a.agent_name, a.agent_type, a.country, a.bd_owner
HAVING SUM(CASE WHEN YEAR(ta.week_start) * 100 + MONTH(ta.week_start) = @pay_month
                THEN 1 ELSE 0 END) = 0
ORDER BY fees_review_month DESC;

-- Q5. Which agents look like wash trading? Flags agents whose volume per
--     trader-week is over 10x the median AND whose volume is over 90% API.
--     Expected: AG027 (3 users, 98.2% API, about 52x the median)
-- result: q5_wash_trading_screen
WITH month_stats AS (
    SELECT agent_id,
           SUM(volume_usdt)                                                 AS volume,
           SUM(CASE WHEN order_source = 'API' THEN volume_usdt ELSE 0 END)  AS api_volume,
           COUNT(DISTINCT uid)                                              AS traders,
           COUNT(DISTINCT uid, week_start)                                  AS trader_weeks,
           SUM(fee_usdt)                                                    AS fees
    FROM trades_attributed
    WHERE YEAR(week_start) * 100 + MONTH(week_start) = @pay_month
    GROUP BY agent_id
),
scored AS (
    SELECT m.*,
           api_volume / volume            AS api_share,
           volume / trader_weeks          AS volume_per_trader_week,
           fees / SUM(fees) OVER ()       AS share_of_fees
    FROM month_stats m
),
ranked AS (
    SELECT volume_per_trader_week,
           ROW_NUMBER() OVER (ORDER BY volume_per_trader_week) AS rn,
           COUNT(*) OVER ()                                    AS n
    FROM scored
),
median AS (   -- MySQL has no MEDIAN(): average the middle one or two values
    SELECT AVG(volume_per_trader_week) AS med
    FROM ranked
    WHERE rn IN (FLOOR((n + 1) / 2), CEIL((n + 1) / 2))
)
SELECT s.agent_id, a.agent_name, a.agent_type, s.traders,
       ROUND(s.volume)                               AS volume_usdt,
       ROUND(100 * s.api_share, 1)                   AS api_share_pct,
       ROUND(s.volume_per_trader_week)               AS volume_per_trader_week,
       ROUND(s.volume_per_trader_week / m.med, 1)    AS times_median,
       ROUND(100 * s.share_of_fees, 1)               AS share_of_fees_pct,
       (SELECT ROUND(SUM(p.rebate_paid_usdt), 2) FROM payouts p
         WHERE p.agent_id = s.agent_id)              AS rebate_paid_usdt,
       CASE WHEN s.api_share > 0.9 AND s.volume_per_trader_week > 10 * m.med
            THEN 'Hold & review' ELSE 'OK' END       AS flag
FROM scored s
JOIN agents a USING (agent_id)
CROSS JOIN median m
ORDER BY times_median DESC
LIMIT 10;
