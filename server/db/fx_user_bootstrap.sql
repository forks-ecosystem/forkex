-- Bootstrap invariants for the local (DB-backed) network layer.
--
-- Why this exists:
--   1. The local network adapter returns network_id = 0 / NULL for new users.
--      Wallet helpers reject users without a non-zero network_id, and the
--      signup flow does not repair it.  Keep users.network_id non-zero.
--   2. The local matching engine settles trades with in-place
--      "UPDATE balances" statements.  A missing (user_id, currency) row is
--      silently skipped, so the counterparty never receives the asset.
--      Every user must therefore have a row for every active coin.
--
-- Apply after restoring a dump or creating a fresh database:
--   psql -U "$DB_USERNAME" -d "$DB_NAME" -f server/db/fx_user_bootstrap.sql

BEGIN;

-- 1) users.network_id must be non-zero -------------------------------------
CREATE OR REPLACE FUNCTION fx_users_set_network_id() RETURNS trigger AS $$
BEGIN
  IF NEW.network_id IS NULL OR NEW.network_id = 0 THEN
    NEW.network_id := NEW.id;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS fx_users_set_network_id_trg ON users;
CREATE TRIGGER fx_users_set_network_id_trg
BEFORE INSERT OR UPDATE ON users
FOR EACH ROW EXECUTE FUNCTION fx_users_set_network_id();

UPDATE users
SET network_id = id
WHERE network_id IS NULL OR network_id = 0;

-- 2) every user has a zero balance row for every active coin ----------------
CREATE OR REPLACE FUNCTION fx_users_seed_balances() RETURNS trigger AS $$
BEGIN
  INSERT INTO balances (user_id, currency, balance, available, locked, updated_at)
  SELECT NEW.id, c.symbol, 0, 0, 0, NOW()
  FROM coins c
  WHERE c.active = true
  ON CONFLICT (user_id, currency) DO NOTHING;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS fx_users_seed_balances_trg ON users;
CREATE TRIGGER fx_users_seed_balances_trg
AFTER INSERT ON users
FOR EACH ROW EXECUTE FUNCTION fx_users_seed_balances();

-- Cover coins activated after the users already exist.
CREATE OR REPLACE FUNCTION fx_coins_seed_balances() RETURNS trigger AS $$
BEGIN
  IF NEW.active THEN
    IF TG_OP = 'INSERT' OR OLD.active IS DISTINCT FROM NEW.active THEN
      INSERT INTO balances (user_id, currency, balance, available, locked, updated_at)
      SELECT u.id, NEW.symbol, 0, 0, 0, NOW()
      FROM users u
      ON CONFLICT (user_id, currency) DO NOTHING;
    END IF;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS fx_coins_seed_balances_trg ON coins;
CREATE TRIGGER fx_coins_seed_balances_trg
AFTER INSERT OR UPDATE OF active ON coins
FOR EACH ROW EXECUTE FUNCTION fx_coins_seed_balances();

-- Backfill current users / active coins.
INSERT INTO balances (user_id, currency, balance, available, locked, updated_at)
SELECT u.id, c.symbol, 0, 0, 0, NOW()
FROM users u
CROSS JOIN coins c
WHERE c.active = true
ON CONFLICT (user_id, currency) DO NOTHING;

-- Remove rows left behind by hard-deleted users, then enforce the relation.
DELETE FROM balances b
WHERE NOT EXISTS (SELECT 1 FROM users u WHERE u.id = b.user_id);

ALTER TABLE balances
  DROP CONSTRAINT IF EXISTS balances_user_id_fkey;
ALTER TABLE balances
  ADD CONSTRAINT balances_user_id_fkey
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE;

COMMIT;
