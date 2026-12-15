-- Единый серверный валидатор цены/объёма для всех путей создания заявок.
-- Уровни: статические границы пары, кратность шага, динамический коридор
-- (pairs.price_band, по умолчанию ±20%) вокруг price_target/estimated_price.

ALTER TABLE pairs ADD COLUMN IF NOT EXISTS price_band double precision DEFAULT 0.20;

CREATE OR REPLACE FUNCTION public.fx_order_price_guard()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
DECLARE
    p        record;
    v_ref    double precision;
    v_band   double precision;
    v_eps    constant double precision := 1e-6;
BEGIN
    SELECT * INTO p FROM pairs WHERE id = NEW.pair_id;
    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'UPDATE'
       AND NEW.status NOT IN ('open', 'partially-filled')
       AND NEW.price = OLD.price
       AND NEW.size = OLD.size THEN
        RETURN NEW;
    END IF;

    IF NEW.type = 'market' AND COALESCE(NEW.price, 0) = 0 THEN
        IF NEW.size IS NULL OR NEW.size <= 0 THEN
            RAISE EXCEPTION 'SIZE_INVALID';
        END IF;
        IF p.min_size > 0 AND NEW.size < p.min_size THEN
            RAISE EXCEPTION 'SIZE_BELOW_MIN';
        END IF;
        IF p.max_size > 0 AND NEW.size > p.max_size THEN
            RAISE EXCEPTION 'SIZE_ABOVE_MAX';
        END IF;
        IF p.increment_size > 0 AND abs(NEW.size / p.increment_size - round(NEW.size / p.increment_size)) > v_eps THEN
            RAISE EXCEPTION 'INVALID_SIZE_INCREMENT';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.price IS NULL OR NEW.price <= 0 OR NEW.price <> NEW.price THEN
        RAISE EXCEPTION 'PRICE_INVALID';
    END IF;
    IF NEW.size IS NULL OR NEW.size <= 0 OR NEW.size <> NEW.size THEN
        RAISE EXCEPTION 'SIZE_INVALID';
    END IF;

    IF p.price_min > 0 AND NEW.price < p.price_min THEN
        RAISE EXCEPTION 'PRICE_BELOW_MIN';
    END IF;
    IF p.price_max > 0 AND NEW.price > p.price_max THEN
        RAISE EXCEPTION 'PRICE_ABOVE_MAX';
    END IF;
    IF p.min_size > 0 AND NEW.size < p.min_size THEN
        RAISE EXCEPTION 'SIZE_BELOW_MIN';
    END IF;
    IF p.max_size > 0 AND NEW.size > p.max_size THEN
        RAISE EXCEPTION 'SIZE_ABOVE_MAX';
    END IF;

    IF p.increment_price > 0
       AND abs(NEW.price / p.increment_price - round(NEW.price / p.increment_price)) > v_eps THEN
        RAISE EXCEPTION 'INVALID_PRICE_INCREMENT';
    END IF;
    IF p.increment_size > 0
       AND abs(NEW.size / p.increment_size - round(NEW.size / p.increment_size)) > v_eps THEN
        RAISE EXCEPTION 'INVALID_SIZE_INCREMENT';
    END IF;

    -- Для статических/ручных пар и пар с плавным якорем ориентир — price_target.
    -- Для биржевых оракулов без price_anchor (price_anchor = false) цель может
    -- отставать от котировки, поэтому ориентир — свежая estimated_price.
    IF p.price_source = 'static' OR p.price_source = 'manual' OR p.price_anchor THEN
        v_ref := COALESCE(NULLIF(p.price_target, 0), NULLIF(p.estimated_price, 0));
    ELSE
        v_ref := COALESCE(NULLIF(p.estimated_price, 0), NULLIF(p.price_target, 0));
    END IF;
    v_band := COALESCE(p.price_band, 0.20);

    IF v_ref IS NULL OR v_ref <= 0 THEN
        IF p.price_source <> 'static' THEN
            RAISE EXCEPTION 'MARKET_REFERENCE_UNAVAILABLE';
        END IF;
        RETURN NEW;
    END IF;

    IF p.price_source <> 'static'
       AND (p.last_price_at IS NULL OR p.last_price_at < now() - interval '30 minutes') THEN
        RAISE EXCEPTION 'MARKET_REFERENCE_STALE';
    END IF;

    IF NEW.price < v_ref * (1 - v_band) OR NEW.price > v_ref * (1 + v_band) THEN
        RAISE EXCEPTION 'PRICE_OUTSIDE_MARKET_BAND';
    END IF;

    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS fx_order_price_guard_trg ON orders;
CREATE TRIGGER fx_order_price_guard_trg
    BEFORE INSERT OR UPDATE OF price, size, status ON orders
    FOR EACH ROW EXECUTE FUNCTION fx_order_price_guard();

UPDATE pairs SET price_min = 0.00005, price_max = 0.00020, price_band = 0.10, updated_at = now() WHERE symbol = 'lbtc-usdt';
UPDATE pairs SET price_min = 850,     price_max = 3400,    price_band = 0.20, updated_at = now() WHERE symbol = 'eth-usdt';
UPDATE pairs SET price_min = 0.045,   price_max = 0.180,   price_band = 0.20, updated_at = now() WHERE symbol = 'lbtc-rvn';
UPDATE pairs SET price_min = 0.0005,  price_max = 0.0020,  price_band = 0.20, updated_at = now() WHERE symbol = 'rvn-usdt';
