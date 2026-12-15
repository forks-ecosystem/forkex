-- Автообновление «якоря» цены для пар с price_anchor = true.
-- Берём последнюю сделку за 60 минут (минимум 2 сделки в окне, чтобы одна
-- случайная/техническая сделка не сдвигала коридор), двигаем price_target не
-- более чем на ±3% за запуск и ограничиваем статическими границами пары.
-- Запускается по cron каждые 10 минут.

WITH recent AS (
    SELECT pair_id,
           price,
           count(*) OVER (PARTITION BY pair_id) AS trades_in_window,
           row_number() OVER (PARTITION BY pair_id ORDER BY timestamp DESC) AS rn
      FROM trades
     WHERE timestamp > now() - interval '60 minutes'
), last_trade AS (
    SELECT pair_id, price
      FROM recent
     WHERE rn = 1 AND trades_in_window >= 2
)
UPDATE pairs p
   SET price_target = LEAST(
           GREATEST(
               GREATEST(p.price_target * 0.97, LEAST(p.price_target * 1.03, l.price)),
               CASE WHEN p.price_min > 0 THEN p.price_min ELSE 0 END
           ),
           CASE WHEN p.price_max > 0 THEN p.price_max ELSE 1e18 END
       ),
       estimated_price = l.price,
       last_price_at = now(),
       updated_at = now()
  FROM last_trade l
 WHERE l.pair_id = p.id
   AND p.price_anchor
   AND COALESCE(p.price_band, 0) > 0;

-- Пары без плавного якоря (например, оракул Binance) не двигают price_target
-- в блоке выше. Держим их price_target в ногу с estimated_price, чтобы
-- отчётность и проверки коридора видели актуальный ориентир.
UPDATE pairs
   SET price_target = estimated_price, updated_at = now()
 WHERE NOT price_anchor
   AND price_source NOT IN ('static', 'manual')
   AND estimated_price > 0
   AND price_target IS DISTINCT FROM estimated_price;

-- Коридор BETA: ±5% для всех пар.
UPDATE pairs SET price_band = 0.05, updated_at = now() WHERE COALESCE(price_band, 0) <> 0.05;
