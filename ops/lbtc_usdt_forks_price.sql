-- Цена lbtc-usdt с биржи forks.life.
--
-- LBTC не торгуется на Binance/KuCoin/HollaEx, поэтому пару lbtc-usdt (id=33)
-- переводим с фиксированной цены (static) на источник forks.life: price-oracle
-- раз в 5 секунд запрашивает публичный тикер
-- https://forks.life/v2/ticker?symbol=lbtc-usdt и обновляет
-- market_prices.price/source='forks.life' и pairs.estimated_price/last_price_at.
--
-- Начальные price_target/estimated_price заданы текущей ценой forks.life и
-- далее поддерживаются автоматически (price_target синхронизирует
-- anchor_refresh.sql). Кросс lbtc-rvn пересчитывается от lbtc-usdt / rvn-usdt.
-- Скрипт идемпотентен.
--
-- Применять: docker exec -i forkex-db psql -U admin -d hollaex < ops/lbtc_usdt_forks_price.sql

BEGIN;

UPDATE pairs
   SET price_source = 'forks.life',
       price_anchor = false,
       price_freeze = false,
       price_update_interval = '00:00:05',
       price_target = 0.00009105,
       estimated_price = 0.00009105,
       updated_at = now()
 WHERE id = 33
   AND symbol = 'lbtc-usdt';

COMMIT;
