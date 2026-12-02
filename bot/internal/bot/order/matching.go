package order

import (
	"context"
	"fmt"
	"log"
	"math"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/ixbaseANT/bot/internal/models"
	"github.com/jackc/pgx/v5"
)

// MatchResult результат исполнения маркетабельного ордера через matching engine
type MatchResult struct {
	OrderID        string
	Filled         bool
	FilledQuantity float64
	Remaining      float64
	ExecutionPrice float64
	ExecutionTime  time.Time
	Trades         int
}

const fillEpsilon = 1e-10

// MatchMarketableOrder размещает маркетабельный (пересекающий стакан) ордер
// и исполняет его через matching engine против встречных заявок в книге.
// Каждая встречающаяся заявка (maker) обновляется (частично/полностью), а в
// таблицу trades пишется реальная сделка с корректными maker_id/taker_id.
// Если ioc=true и ордер не исполнился полностью — остаток отменяется.
func (r *OrderRepository) MatchMarketableOrder(orderData OrderData, ioc bool) (*MatchResult, error) {
	ctx := context.Background()

	if orderData.Side != "buy" && orderData.Side != "sell" {
		return nil, fmt.Errorf("invalid side %q for marketable order", orderData.Side)
	}
	if orderData.Quantity <= 0 {
		if orderData.Size > 0 {
			orderData.Quantity = orderData.Size
		} else {
			return nil, fmt.Errorf("marketable order quantity must be > 0")
		}
	}
	if orderData.Symbol == "" {
		return nil, fmt.Errorf("marketable order symbol is required")
	}

	orderID, err := r.SaveOrder(orderData)
	if err != nil {
		return nil, err
	}

	remaining := orderData.Quantity
	executionPrice := 0.0
	trades := 0

	makerFeeRate, takerFeeRate := r.pairFeeRates(ctx, orderData.PairID)

	resting, err := r.loadRestingOrders(ctx, orderData)
	if err != nil {
		return nil, fmt.Errorf("failed to load resting orders: %v", err)
	}

	for _, rest := range resting {
		if remaining <= fillEpsilon {
			break
		}
		matched := math.Min(remaining, rest.Quantity)
		if matched <= fillEpsilon {
			continue
		}
		if !r.decrementRestingOrder(ctx, rest, matched) {
			continue
		}
		if err := r.insertMatchedTrade(rest, orderData, matched, rest.Price, time.Now(), makerFeeRate, takerFeeRate); err != nil {
			log.Printf("[Matching] Failed to insert trade: %v", err)
			continue
		}
		if rest.Quantity-matched <= fillEpsilon {
			r.recordOrderEvent(rest, models.EventOrderFilled)
		}
		remaining -= matched
		executionPrice = rest.Price
		trades++
	}

	filledQty := orderData.Quantity - remaining

	if remaining <= fillEpsilon {
		// Полное исполнение
		r.finalizeTakerOrder(ctx, orderID, "closed", orderData.Quantity)
		r.recordOrderEvent(orderData, models.EventOrderFilled)
	} else if filledQty > fillEpsilon {
		// Частичное исполнение: исходный size сохраняется, исполненный объём
		// пишется в accepted_amount, заявка остаётся в стакане как
		// partially-filled (если не IOC).
		_, _ = r.db.Exec(ctx,
			`UPDATE orders
			    SET accepted_amount = $1, accepted = true,
			        status = 'partially-filled', updated_at = NOW()
			  WHERE order_id = $2 AND status IN ('open', 'partially-filled')`,
			filledQty, orderID)
		if ioc {
			if err := r.CancelOrder(orderID); err != nil {
				log.Printf("[Matching] Failed to cancel leftover %s: %v", orderID, err)
			}
		}
	} else {
		if ioc {
			if err := r.CancelOrder(orderID); err != nil {
				log.Printf("[Matching] Failed to cancel unfilled %s: %v", orderID, err)
			}
		}
	}

	return &MatchResult{
		OrderID:        orderID,
		Filled:         remaining <= fillEpsilon,
		FilledQuantity: filledQty,
		Remaining:      remaining,
		ExecutionPrice: executionPrice,
		ExecutionTime:  time.Now(),
		Trades:         trades,
	}, nil
}

// loadRestingOrders возвращает встречные заявки книги, пересекающие цену ордера,
// в порядке ценового приоритета (лучшие первыми), исключая собственные заявки.
func (r *OrderRepository) loadRestingOrders(ctx context.Context, orderData OrderData) ([]OrderData, error) {
	var query string
	if orderData.Side == "buy" {
		query = `
			SELECT id, order_id, user_id, config_id, bot_user_id, symbol, side, price,
			       size, quantity, COALESCE(accepted_amount, 0) AS accepted_amount
			FROM orders
			WHERE pair_id = $1 AND status IN ('open', 'partially-filled')
			  AND side = 'sell'
			  AND price <= $2
			  AND GREATEST(size - COALESCE(accepted_amount, 0), 0) > 0
			  AND config_id <> $3 AND bot_user_id <> $4
			ORDER BY price ASC, created_at ASC
			LIMIT 50
		`
	} else {
		query = `
			SELECT id, order_id, user_id, config_id, bot_user_id, symbol, side, price,
			       size, quantity, COALESCE(accepted_amount, 0) AS accepted_amount
			FROM orders
			WHERE pair_id = $1 AND status IN ('open', 'partially-filled')
			  AND side = 'buy'
			  AND price >= $2
			  AND GREATEST(size - COALESCE(accepted_amount, 0), 0) > 0
			  AND config_id <> $3 AND bot_user_id <> $4
			ORDER BY price DESC, created_at ASC
			LIMIT 50
		`
	}

	rows, err := r.db.Query(ctx, query,
		orderData.PairID, orderData.Price, orderData.ConfigID, orderData.BotUserID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var resting []OrderData
	for rows.Next() {
		var o OrderData
		if err := rows.Scan(
			&o.ID, &o.OrderID, &o.UserID, &o.ConfigID, &o.BotUserID,
			&o.Symbol, &o.Side, &o.Price, &o.Size, &o.Quantity, &o.AcceptedAmount,
		); err != nil {
			log.Printf("[Matching] Error scanning resting order: %v", err)
			continue
		}
		remaining := o.Size - o.AcceptedAmount
		if remaining < 0 {
			remaining = 0
		}
		// Quantity — неисполненный остаток, Size — исходный объём заявки.
		o.Quantity = remaining
		resting = append(resting, o)
	}
	return resting, rows.Err()
}

// decrementRestingOrder фиксирует исполнение встречной заявки: исходный size
// не меняется, исполненный объём накапливается в accepted_amount.
// Возвращает false, если заявка уже была изменена конкурирующим исполнением.
func (r *OrderRepository) decrementRestingOrder(ctx context.Context, rest OrderData, matched float64) bool {
	newAccepted := rest.AcceptedAmount + matched
	status := "partially-filled"
	if newAccepted >= rest.Size-fillEpsilon {
		newAccepted = rest.Size
		status = "closed"
	}
	res, err := r.db.Exec(ctx,
		`UPDATE orders
		    SET accepted_amount = $1, accepted = true, status = $2, updated_at = NOW()
		  WHERE id = $3
		    AND status IN ('open', 'partially-filled')
		    AND COALESCE(accepted_amount, 0) = $4`,
		newAccepted, status, rest.ID, rest.AcceptedAmount)
	if err != nil {
		log.Printf("[Matching] Failed to update resting order %d: %v", rest.ID, err)
		return false
	}
	if res.RowsAffected() == 0 {
		return false
	}
	return true
}

// finalizeTakerOrder обновляет статус маркетабельного ордера после полного исполнения.
// Исходный size сохраняется, исполненный объём пишется в accepted_amount.
func (r *OrderRepository) finalizeTakerOrder(ctx context.Context, orderID, status string, acceptedAmount float64) {
	_, err := r.db.Exec(ctx,
		`UPDATE orders
		    SET status = $1, accepted = true, accepted_amount = $2, updated_at = NOW()
		  WHERE order_id = $3 AND status IN ('open', 'partially-filled')`,
		status, acceptedAmount, orderID)
	if err != nil {
		log.Printf("[Matching] Failed to finalize taker order %s: %v", orderID, err)
	}
}

// pairFeeRates читает комиссии пары. При ошибке использует безопасные
// значения по умолчанию, чтобы бот не останавливал торговлю.
func (r *OrderRepository) pairFeeRates(ctx context.Context, pairID int) (float64, float64) {
	var maker, taker float64
	err := r.db.QueryRow(ctx,
		`SELECT maker_fees, taker_fees FROM pairs WHERE id = $1`, pairID).Scan(&maker, &taker)
	if err != nil {
		log.Printf("[Matching] Failed to load fees for pair %d: %v — using 0.05%%/0.1%%", pairID, err)
		return 0.0005, 0.001
	}
	return maker, taker
}

// applyBalanceDelta меняет balance и available одной строки баланса.
// Если строки нет — это ошибка: сделка должна откатиться, а не потерять деньги.
func (r *OrderRepository) applyBalanceDelta(ctx context.Context, tx pgx.Tx, userID int, currency string, delta float64) error {
	if delta == 0 {
		return nil
	}
	res, err := tx.Exec(ctx,
		`UPDATE balances
		 SET balance = balance + $1, available = available + $1, updated_at = NOW()
		 WHERE user_id = $2 AND currency = $3`,
		delta, userID, currency)
	if err != nil {
		return fmt.Errorf("balance update failed for user %d %s: %w", userID, currency, err)
	}
	if res.RowsAffected() != 1 {
		return fmt.Errorf("balance row missing for user %d currency %s", userID, currency)
	}
	return nil
}

// insertMatchedTrade записывает реальную двустороннюю сделку и рассчитывает
// балансы maker/taker в одной транзакции. Свечи обновляет триггер БД.
func (r *OrderRepository) insertMatchedTrade(maker, taker OrderData, quantity, price float64, now time.Time, makerFeeRate, takerFeeRate float64) error {
	ctx := context.Background()

	makerUUID, err := uuid.Parse(maker.OrderID)
	if err != nil {
		makerUUID = uuid.New()
	}
	takerUUID, err := uuid.Parse(taker.OrderID)
	if err != nil {
		takerUUID = uuid.New()
	}

	tradeValue := price * quantity
	makerFee := tradeValue * makerFeeRate
	takerFee := tradeValue * takerFeeRate
	baseCoin := baseCoinForSymbol(taker.Symbol)
	quoteCoin := quoteCoinForSymbol(taker.Symbol)
	makerUserID := effectiveUserID(maker.UserID, maker.BotUserID)
	takerUserID := effectiveUserID(taker.UserID, taker.BotUserID)

	tx, err := r.db.Begin(ctx)
	if err != nil {
		return fmt.Errorf("failed to begin trade transaction: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()

	query := `
		INSERT INTO trades (
			side, symbol, size, price,
			maker_order_id, taker_order_id, timestamp,
			maker_fee, taker_fee,
			maker_fee_coin, taker_fee_coin,
			quick, maker_id, taker_id,
			maker_network_id, taker_network_id,
			pair_id, created_at, updated_at,
			quantity, direction
		) VALUES (
			$1, $2, $3, $4, $5, $6, $7, $8, $9, $10,
			$11, $12, $13, $14, $15, $16, $17, $18, $19,
			$20, $21
		)
		RETURNING id
	`

	var tradeID int
	err = tx.QueryRow(ctx, query,
		taker.Side, taker.Symbol, quantity, price,
		makerUUID, takerUUID, now,
		makerFee, takerFee,
		quoteCoin, quoteCoin,
		true, makerUserID, takerUserID,
		1, 1,
		taker.PairID, now, now,
		tradeValue, taker.Side,
	).Scan(&tradeID)
	if err != nil {
		return fmt.Errorf("failed to record trade: %w", err)
	}

	if taker.Side == "buy" {
		// Taker покупает base, платит quote + taker fee.
		if err := r.applyBalanceDelta(ctx, tx, takerUserID, baseCoin, quantity); err != nil {
			return err
		}
		if err := r.applyBalanceDelta(ctx, tx, takerUserID, quoteCoin, -(tradeValue + takerFee)); err != nil {
			return err
		}
		// Maker продаёт base, получает quote - maker fee.
		if err := r.applyBalanceDelta(ctx, tx, makerUserID, quoteCoin, tradeValue-makerFee); err != nil {
			return err
		}
		if err := r.applyBalanceDelta(ctx, tx, makerUserID, baseCoin, -quantity); err != nil {
			return err
		}
	} else {
		// Taker продаёт base, получает quote - taker fee.
		if err := r.applyBalanceDelta(ctx, tx, takerUserID, quoteCoin, tradeValue-takerFee); err != nil {
			return err
		}
		if err := r.applyBalanceDelta(ctx, tx, takerUserID, baseCoin, -quantity); err != nil {
			return err
		}
		// Maker покупает base, платит quote + maker fee.
		if err := r.applyBalanceDelta(ctx, tx, makerUserID, baseCoin, quantity); err != nil {
			return err
		}
		if err := r.applyBalanceDelta(ctx, tx, makerUserID, quoteCoin, -(tradeValue + makerFee)); err != nil {
			return err
		}
	}

	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("failed to commit trade #%d: %w", tradeID, err)
	}

	log.Printf("[Matching] REAL TRADE #%d: %s %.8f %s @ %.8f (maker #%d, taker #%d)",
		tradeID, taker.Side, quantity, taker.Symbol, price, makerUserID, takerUserID)

	return nil
}

// baseCoinForSymbol извлекает базовую монету из символа пары
func baseCoinForSymbol(symbol string) string {
	s := strings.ToLower(strings.TrimSpace(symbol))
	if idx := strings.IndexAny(s, "-/"); idx > 0 {
		return s[:idx]
	}
	for _, suffix := range []string{"usdt", "usdc", "btc", "eth"} {
		if strings.HasSuffix(s, suffix) {
			return strings.TrimSuffix(s, suffix)
		}
	}
	return s
}

// quoteCoinForSymbol извлекает котируемую монету из символа пары.
// Для "lbtc-usdt" вернёт "usdt".
func quoteCoinForSymbol(symbol string) string {
	s := strings.ToLower(strings.TrimSpace(symbol))
	if idx := strings.IndexAny(s, "-/"); idx > 0 && idx+1 < len(s) {
		return s[idx+1:]
	}
	for _, suffix := range []string{"usdt", "usdc", "btc", "eth"} {
		if strings.HasSuffix(s, suffix) {
			return suffix
		}
	}
	return s
}

// effectiveUserID возвращает user_id заявки, откатываясь к bot_user_id
// для старых записей, где user_id мог быть не заполнен.
func effectiveUserID(userID, botUserID int) int {
	if userID != 0 {
		return userID
	}
	return botUserID
}
