// internal/bot/strategies/conservative_mm/smart_placement.go
package conservative_mm

import (
	"log"
	"math"

	"github.com/ixbaseANT/bot/internal/market"
	"github.com/ixbaseANT/bot/internal/models"
)

// targetOrder — целевой уровень книги, который бот хочет держать.
type targetOrder struct {
	Side     string
	Price    float64
	Quantity float64
	Level    int
}

const (
	// Допуск на цену уровня: если рынок ушёл меньше чем на 0.02%,
	// заявку не переставляем. Это убирает ежесекундную отмену/пересоздание.
	orderPriceTolerance = 0.0002
	// Допуск на объём: частично исполненную заявку заменяем целиком.
	orderSizeTolerance = 0.001
)

// placeSmartOrders сверяет текущие заявки с целевыми уровнями:
// совпавшие оставляет, устаревшие отменяет, недостающие выставляет.
func (s *ConservativeMarketMaker) placeSmartOrders(
	ctx *models.BotContext,
	snapshot *market.MarketSnapshot,
	conditions *MarketConditions,
) {
	pairID, symbol, err := s.getConfigParams(ctx)
	if err != nil {
		log.Printf("[ConservativeMM] Не удалось получить параметры пары: %v", err)
		return
	}

	targets := s.buildSmartOrders(ctx, snapshot, conditions)
	active, err := s.orderManager.GetActiveOrders(ctx.ConfigID)
	if err != nil {
		log.Printf("[ConservativeMM] Ошибка получения активных ордеров: %v — выставляем цели заново", err)
		for _, t := range targets {
			s.placeOrder(ctx, pairID, symbol, t.Side, t.Price, t.Quantity, t.Level)
		}
		return
	}

	used := make([]bool, len(active))
	toPlace := make([]targetOrder, 0, len(targets))

	for _, t := range targets {
		if idx := matchingOrderIndex(active, used, t); idx >= 0 {
			used[idx] = true
			continue
		}
		toPlace = append(toPlace, t)
	}

	// Сначала убираем устаревшие уровни, чтобы новые заявки не пересекали
	// старый стакан и не создавали momentarily crossed book.
	canceled := 0
	for i, o := range active {
		if used[i] {
			continue
		}
		if err := s.orderManager.RemoveActiveOrder(o.OrderID); err != nil {
			log.Printf("[ConservativeMM] Не удалось отменить заявку %s: %v", o.OrderID, err)
			continue
		}
		canceled++
	}

	placed := 0
	for _, t := range toPlace {
		if s.placeOrder(ctx, pairID, symbol, t.Side, t.Price, t.Quantity, t.Level) {
			placed++
		}
	}

	kept := len(targets) - len(toPlace)
	log.Printf("[ConservativeMM] Сверка книги: цели=%d, оставлено=%d, отменено=%d, выставлено=%d",
		len(targets), kept, canceled, placed)
}

// buildSmartOrders рассчитывает целевые уровни, но не трогает БД.
func (s *ConservativeMarketMaker) buildSmartOrders(
	ctx *models.BotContext,
	snapshot *market.MarketSnapshot,
	conditions *MarketConditions,
) []targetOrder {
	currentPrice := snapshot.MarketData.CurrentPrice

	// Получаем текущие позиции
	position := s.GetPosition(ctx.ConfigID)

	// Рассчитываем количество уровней
	levels := int(s.getConfigValue(ctx, "levels", 5))

	// Получаем базовый размер ордера из конфига пары.
	// order_size задаётся в базовой валюте: 0.1 LBTC / 100 RVN / 0.1 LBTC.
	baseSize := s.getConfigValue(ctx, "order_size", 0.01)
	minSize := s.getConfigValue(ctx, "min_size", 0)
	sizeStep := s.getConfigValue(ctx, "size_increment", 0.00000001)
	if sizeStep <= 0 {
		sizeStep = 0.00000001
	}

	// Размеры уровней фиксированы конфигом. Раньше они зависели от
	// RecommendedSizes (тренд/дисбаланс), из-за чего объёмы менялись каждый
	// цикл и бот отменял все заявки. Для стабильной книги это не нужно.
	buySize := baseSize
	sellSize := baseSize
	if buySize <= 0 {
		buySize = 0.01
	}
	if sellSize <= 0 {
		sellSize = 0.01
	}

	// Корректируем на текущую позицию (инвентарный контроль)
	maxPosition := s.getConfigValue(ctx, "max_position", 1.0)
	positionRatio := position.BaseBalance / maxPosition

	// Если у нас уже много базовой валюты, уменьшаем покупки
	if positionRatio > 0.7 {
		buySize *= (1 - positionRatio)
	}
	// Если у нас мало базовой валюты, уменьшаем продажи
	if positionRatio < 0.3 && positionRatio > 0 {
		sellSize *= positionRatio * 2
	}

	targets := make([]targetOrder, 0, levels*2)

	// Фиксированный спред из конфига (spread=0.2 -> 0.2%).
	// Динамический RecommendedSpread менялся от свечи к свече и заставлял
	// бота переставлять все 10 заявок каждый цикл.
	baseSpreadPct := s.getConfigValue(ctx, "spread", 0.2)
	baseSpread := baseSpreadPct / 100
	if baseSpread <= 0 {
		baseSpread = 0.001
	}

	// Рассчитываем целевые уровни
	for i := 1; i <= levels; i++ {
		levelSpread := baseSpread * (1.0 + float64(i-1)*0.5)

		// Рассчитываем цены
		bidPrice := currentPrice * (1 - levelSpread)
		askPrice := currentPrice * (1 + levelSpread)

		// Размер одинаковый на всех уровнях: конфиг задаёт объём заявки,
		// а не суммарный объём лестницы.
		levelSizeFactor := 1.0

		buyQuantity := s.roundSize(buySize*levelSizeFactor, sizeStep)
		sellQuantity := s.roundSize(sellSize*levelSizeFactor, sizeStep)

		if positionRatio < 0.9 && buyQuantity >= minSize && buyQuantity > 0 {
			targets = append(targets, targetOrder{
				Side:     "buy",
				Price:    bidPrice,
				Quantity: buyQuantity,
				Level:    i,
			})
		}

		// Всегда размещаем ордера на продажу для двустороннего рынка
		if sellQuantity >= minSize && sellQuantity > 0 {
			targets = append(targets, targetOrder{
				Side:     "sell",
				Price:    askPrice,
				Quantity: sellQuantity,
				Level:    i,
			})
		}
	}

	return targets
}

// matchingOrderIndex находит активную заявку, которую можно оставить
// без переставления: та же сторона, близкая цена и объём.
func matchingOrderIndex(active []*models.Order, used []bool, t targetOrder) int {
	best := -1
	bestPriceDiff := math.MaxFloat64

	for i, o := range active {
		if used[i] || o.Side != t.Side {
			continue
		}
		priceDiff := math.Abs(o.Price-t.Price) / math.Max(math.Abs(t.Price), 1e-12)
		if priceDiff > orderPriceTolerance {
			continue
		}
		sizeDiff := math.Abs(o.Quantity-t.Quantity) / math.Max(math.Abs(t.Quantity), 1e-12)
		if sizeDiff > orderSizeTolerance {
			continue
		}
		if priceDiff < bestPriceDiff {
			best = i
			bestPriceDiff = priceDiff
		}
	}

	return best
}

// roundSize округляет объем вниз до шага пары, чтобы не нарушать increment_size.
func (s *ConservativeMarketMaker) roundSize(size, step float64) float64 {
	if step <= 0 {
		return size
	}
	return math.Floor(size/step+1e-9) * step
}

// calculateLevelSpread даёт детерминированный спред уровня.
// Раньше здесь был случайный множитель, из-за которого цены менялись
// каждый цикл и бот был вынужден отменять все заявки.
func (s *ConservativeMarketMaker) calculateLevelSpread(
	conditions *MarketConditions,
	level, totalLevels int,
) float64 {
	baseSpread := 0.001 // 0.1%

	if conditions != nil {
		baseSpread = conditions.RecommendedSpread
	}

	// Увеличиваем спред для дальних уровней
	levelFactor := 1.0 + float64(level-1)*0.5

	return baseSpread * levelFactor
}

func (s *ConservativeMarketMaker) adjustPriceToSupport(
	price float64,
	supports []float64,
	isBuy bool,
) float64 {
	if len(supports) == 0 {
		return price
	}

	// Находим ближайший уровень поддержки
	closestSupport := 0.0
	minDistance := math.MaxFloat64

	for _, support := range supports {
		distance := math.Abs(price - support)
		if distance < minDistance && distance < price*0.01 { // В пределах 1%
			minDistance = distance
			closestSupport = support
		}
	}

	if closestSupport > 0 {
		if isBuy {
			// Для buy ордеров стараемся ставить чуть выше поддержки
			if price < closestSupport {
				return closestSupport * 1.001
			}
		}
	}

	return price
}

func (s *ConservativeMarketMaker) adjustPriceToResistance(
	price float64,
	resistances []float64,
	isSell bool,
) float64 {
	if len(resistances) == 0 {
		return price
	}

	closestResistance := 0.0
	minDistance := math.MaxFloat64

	for _, resistance := range resistances {
		distance := math.Abs(price - resistance)
		if distance < minDistance && distance < price*0.01 { // В пределах 1%
			minDistance = distance
			closestResistance = resistance
		}
	}

	if closestResistance > 0 {
		if isSell {
			// Для sell ордеров стараемся ставить чуть ниже сопротивления
			if price > closestResistance {
				return closestResistance * 0.999
			}
		}
	}

	return price
}
