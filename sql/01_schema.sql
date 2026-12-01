-- =====================================================================
-- Agent Channel Operations Demo: schema and data load (MySQL 8)
-- Mock data. Built by Blaise Hilary for a Channel Operations application.
--
-- HOW TO RUN
--   Command line, from the repository root:
--     mysql --local-infile=1 -u root -p < sql/01_schema.sql
--   MySQL Workbench:
--     1. Edit the connection: Advanced > Others, add  OPT_LOCAL_INFILE=1
--     2. Replace each 'data/...' path below with the full path, e.g.
--        'C:/Users/you/hotcoin-agent-channel-demo/data/agents.csv'
--        (use forward slashes)
--   If the server refuses the load, run once as an admin:
--     SET GLOBAL local_infile = 1;
-- =====================================================================

DROP DATABASE IF EXISTS agent_channel;
CREATE DATABASE agent_channel;
USE agent_channel;

-- ---------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------

-- Tier rules: thresholds are monthly; tier = the lower of the two tiers met
CREATE TABLE rules (
    tier                   VARCHAR(10)   PRIMARY KEY,
    min_active_traders     INT           NOT NULL,
    min_monthly_fees_usdt  DECIMAL(18,2) NOT NULL,
    rebate_rate            DECIMAL(5,4)  NOT NULL
);

-- Program settings (the same inputs as the Rules tab in the Excel workbook)
CREATE TABLE settings (
    setting  VARCHAR(20)    PRIMARY KEY,
    value    DECIMAL(12,6)  NOT NULL,
    note     VARCHAR(120)   NOT NULL
);
INSERT INTO settings (setting, value, note) VALUES
    ('api_factor',     0.65,    'API-order rebates settle at 65% of the normal rate (public Hotcoin rule, TechFlow)'),
    ('spot_fee',       0.002,   'Spot fee, base tier 0.20% (CoinCarp)'),
    ('fut_fee_manual', 0.00044, 'Blended futures fee: 60% taker 0.06% + 40% maker 0.02% (mix assumed)'),
    ('fut_fee_api',    0.0003,  'API futures orders assumed maker-heavy (assumption)'),
    ('review_month',   202610,  'Month used to set tiers (October 2026)'),
    ('pay_month',      202611,  'Month being paid and reported (November 2026)');

CREATE TABLE agents (
    agent_id        VARCHAR(10) PRIMARY KEY,
    agent_name      VARCHAR(50) NOT NULL,
    agent_type      VARCHAR(20) NOT NULL,
    country         VARCHAR(30) NOT NULL,
    bd_owner        VARCHAR(10) NOT NULL,
    referral_code   VARCHAR(12) NOT NULL,
    onboarded_date  DATE        NOT NULL,
    tier            VARCHAR(10) NOT NULL,
    status          VARCHAR(10) NOT NULL,
    FOREIGN KEY (tier) REFERENCES rules (tier)
);

-- Raw user feed. No primary key and no foreign key ON PURPOSE:
-- the feed contains duplicate uids and mistyped agent codes, and the
-- data checks in 02_queries.sql need to see them.
CREATE TABLE users (
    uid               VARCHAR(10) NOT NULL,
    agent_id          VARCHAR(10) NOT NULL,
    signup_date       DATE        NOT NULL,
    kyc_status        VARCHAR(10) NOT NULL,
    first_trade_date  DATE        NULL,
    INDEX idx_users_uid (uid),
    INDEX idx_users_agent (agent_id)
);

-- One row per user x week x product x order source
CREATE TABLE trades (
    week_start    DATE          NOT NULL,
    uid           VARCHAR(10)   NOT NULL,
    product       VARCHAR(10)   NOT NULL,   -- spot | futures
    order_source  VARCHAR(10)   NOT NULL,   -- Manual | API
    volume_usdt   DECIMAL(18,2) NOT NULL,
    fee_usdt      DECIMAL(18,6) NOT NULL,   -- money: DECIMAL, never FLOAT
    liquidations  INT           NOT NULL,
    INDEX idx_trades_uid (uid),
    INDEX idx_trades_week (week_start)
);

-- Payout ledger: what was actually paid, per agent per week
CREATE TABLE payouts (
    week_start        DATE          NOT NULL,
    agent_id          VARCHAR(10)   NOT NULL,
    rebate_paid_usdt  DECIMAL(18,2) NOT NULL,
    paid_date         DATE          NOT NULL,
    status            VARCHAR(10)   NOT NULL,
    PRIMARY KEY (agent_id, week_start)
);

-- ---------------------------------------------------------------------
-- Load the CSVs (paths are relative to the repository root)
-- ---------------------------------------------------------------------

LOAD DATA LOCAL INFILE 'data/rules.csv' INTO TABLE rules
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
    LINES TERMINATED BY '\n' IGNORE 1 LINES;

LOAD DATA LOCAL INFILE 'data/agents.csv' INTO TABLE agents
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
    LINES TERMINATED BY '\n' IGNORE 1 LINES;

LOAD DATA LOCAL INFILE 'data/users.csv' INTO TABLE users
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
    LINES TERMINATED BY '\n' IGNORE 1 LINES
    (uid, agent_id, signup_date, kyc_status, @first_trade_date)
    SET first_trade_date = NULLIF(TRIM(@first_trade_date), '');

LOAD DATA LOCAL INFILE 'data/trades.csv' INTO TABLE trades
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
    LINES TERMINATED BY '\n' IGNORE 1 LINES;

LOAD DATA LOCAL INFILE 'data/payouts.csv' INTO TABLE payouts
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
    LINES TERMINATED BY '\n' IGNORE 1 LINES;

-- ---------------------------------------------------------------------
-- Row-count check. Expected: rules 4, agents 30, users 1806,
-- trades 3864, payouts 111
-- ---------------------------------------------------------------------
SELECT 'rules'   AS table_name, COUNT(*) AS row_count FROM rules
UNION ALL SELECT 'agents',  COUNT(*) FROM agents
UNION ALL SELECT 'users',   COUNT(*) FROM users
UNION ALL SELECT 'trades',  COUNT(*) FROM trades
UNION ALL SELECT 'payouts', COUNT(*) FROM payouts;
