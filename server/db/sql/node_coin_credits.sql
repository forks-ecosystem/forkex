-- Идемпотентный журнал зачислений Node Coin. Единственная точка, через которую
-- внешний кошелёк влияет на балансы биржи: endpoint /internal/ledger/credit.

CREATE TABLE IF NOT EXISTS node_coin_credits (
    idempotency_key text PRIMARY KEY,
    event_type      text NOT NULL,
    coin            text NOT NULL,
    user_id         integer NOT NULL,
    amount          numeric NOT NULL,
    txid            text,
    vout            integer,
    status          text NOT NULL DEFAULT 'applied', -- applied | reverted
    created_at      timestamptz NOT NULL DEFAULT now(),
    reverted_at     timestamptz
);

ALTER TABLE node_coin_credits ALTER COLUMN amount TYPE numeric USING amount::numeric;

CREATE INDEX IF NOT EXISTS idx_node_coin_credits_user ON node_coin_credits (user_id, coin, created_at DESC);
