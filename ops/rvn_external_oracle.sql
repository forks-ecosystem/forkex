-- Включение внешнего источника цены (оракула) для беты rvn-usdt.
--
-- Пара rvn-usdt (id=45) переводится с фиксированной цены (static) на
-- внешний оракул HollaEx: сервис price-oracle опрашивает
-- https://api.hollaex.com/v2/oracle/prices?assets=rvn&quote=usdt&amount=1
-- каждые 3 секунды и обновляет market_prices (source='oracle') и
-- pairs.estimated_price/last_price_at.
--
-- Цена lbtc-rvn пересчитывается кросс-бриджем от lbtc-usdt / rvn-usdt.
-- Скрипт идемпотентен; после изменения перезапустить/дождаться
-- перезагрузки конфигурации price-oracle (RELOAD_INTERVAL=5m).
--
-- Применять: docker exec -i forkex-db psql -U admin -d hollaex < ops/rvn_external_oracle.sql

BEGIN;

UPDATE pairs
   SET price_source = 'oracle',
       price_anchor = false,
       price_freeze = false,
       price_update_interval = '00:00:03',
       updated_at = now()
 WHERE id = 45
   AND symbol = 'rvn-usdt';

COMMIT;
