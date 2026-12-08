// internal/bot/strategies/conservative_mm/smart_placement.go
package conservative_mm

import (
    "log"
    "math"
    "github.com/ixbaseANT/bot/internal/market"
    "github.com/ixbaseANT/bot/internal/models"
)

// humanLiquidityProvider — необязательный интерфейс провайдера рыночных
// данных. Если он реализован, маркет-мейкер видит внешние границы заявок
// живых пользователей и встаёт позади них, не подрезая их.
type humanLiquidityProvider interface {
    GetHumanPriceBounds(symbol string) (bidFloor, askCeiling float64, err error)
}

func (s *ConservativeMarketMaker) placeSmartOrders(
    ctx *models.BotContext, 
    snapshot *market.MarketSnapshot,
    conditions *MarketConditions,
) {
    pairID, symbol, _ := s.getConfigParams(ctx)
    currentPrice := snapshot.MarketData.CurrentPrice
    
    // Получаем текущие позиции
    position := s.GetPosition(ctx.ConfigID)
    
    // Рассчитываем количество уровней
    levels := int(s.getConfigValue(ctx, "levels", 5))
    
    // Получаем базовый размер ордера из конфига пары.
    // order_size задаётся в базовой валюте: 0.1 LBTC / 100 RVN / 0.1 LBTC.
    baseSize := s.getConfigValue(ctx, "order_size", 0.01)
    
    // Размеры из анализатора — только рекомендация; конфиг пары имеет
    // приоритет, иначе книга заполняется пылью (0.008–0.012).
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
    
    // Сначала рассчитываем всю лестницу. Это позволяет сдвинуть её целиком
    // за человеческие заявки, сохранив расстояния между уровнями.
    type quote struct {
        level int
        bid   float64
        ask   float64
    }
    quotes := make([]quote, 0, levels)
    minAsk, maxBid := math.MaxFloat64, 0.0
    for i := 1; i <= levels; i++ {
        // Рассчитываем спред для уровня
        levelSpread := s.calculateLevelSpread(conditions, i, levels, s.getConfigValue(ctx, "min_spread_pct", 0))
        
        // Рассчитываем цены
        bidPrice := currentPrice * (1 - levelSpread)
        askPrice := currentPrice * (1 + levelSpread)
        
        // Корректируем цены относительно уровней поддержки/сопротивления
        if conditions != nil {
            bidPrice = s.adjustPriceToSupport(bidPrice, conditions.SupportLevels, true)
            askPrice = s.adjustPriceToResistance(askPrice, conditions.ResistanceLevels, false)
        }
        
        if bidPrice > maxBid {
            maxBid = bidPrice
        }
        if askPrice < minAsk {
            minAsk = askPrice
        }
        quotes = append(quotes, quote{level: i, bid: bidPrice, ask: askPrice})
    }
    
    // Человеческие заявки имеют приоритет перед ботами. Бот встаёт позади
    // всех human-заявок: ask строго выше максимального human ask, bid строго
    // ниже минимального human bid. Дополнительно исключаем пересечение с
    // встречной человеческой заявкой, иначе лимитка исполнится как taker.
    humanBidFloor, humanAskCeiling := 0.0, 0.0
    if hp, ok := s.marketProvider.(humanLiquidityProvider); ok {
        if bid, ask, err := hp.GetHumanPriceBounds(symbol); err == nil {
            humanBidFloor, humanAskCeiling = bid, ask
        } else {
            log.Printf("[ConservativeMM] Не удалось получить human-заявки: %v", err)
        }
    }
    // Заявки, ушедшие от рынка больше чем на 15%, не должны уводить
    // лестницу бота в бесконечность: это защита от «мусорных» цен.
    if humanBidFloor > 0 && humanBidFloor < currentPrice*0.85 {
        humanBidFloor = 0
    }
    if humanAskCeiling > 0 && humanAskCeiling > currentPrice*1.15 {
        humanAskCeiling = 0
    }
    if humanBidFloor > 0 || humanAskCeiling > 0 {
        // Минимальный шаг, чтобы bid был строго ниже встречного ask,
        // а ask — строго выше встречного bid.
        tick := currentPrice * 1e-6
        askFloor := 0.0
        bidCeiling := 0.0
        if humanAskCeiling > 0 {
            askFloor = humanAskCeiling + tick
            bidCeiling = humanAskCeiling - tick
        }
        if humanBidFloor > 0 {
            if bidCeiling == 0 || humanBidFloor-tick < bidCeiling {
                bidCeiling = humanBidFloor - tick
            }
            if humanBidFloor+tick > askFloor {
                askFloor = humanBidFloor + tick
            }
        }
        if askFloor > 0 && minAsk < askFloor {
            shift := askFloor - minAsk
            for i := range quotes {
                quotes[i].ask += shift
            }
            minAsk += shift
        }
        if bidCeiling > 0 && maxBid > bidCeiling {
            shift := maxBid - bidCeiling
            for i := range quotes {
                quotes[i].bid -= shift
            }
            maxBid -= shift
        }
        log.Printf("[ConservativeMM] Human-границы: bid<=%g ask>=%g; лестница: bid<=%g ask>=%g",
            humanBidFloor, humanAskCeiling, maxBid, minAsk)
    }
    
    // Шаги пары: цена и объём заявки должны быть кратны increment_price /
    // increment_size, иначе серверный валидатор отклонит заявку.
    priceInc, sizeInc := 0.0, 0.0
    if ip, ok := s.marketProvider.(interface {
        GetPairIncrements(string) (float64, float64, error)
    }); ok {
        if pi, si, err := ip.GetPairIncrements(symbol); err == nil {
            priceInc, sizeInc = pi, si
        }
    }
    roundInc := func(v, inc float64) float64 {
        if inc > 0 {
            return math.Round(v/inc) * inc
        }
        return v
    }

    for _, q := range quotes {
        // Размер одинаковый на всех уровнях: конфиг задаёт объём заявки,
        // а не суммарный объём лестницы.
        levelSizeFactor := 1.0
        
        // Размещаем buy ордер
        if positionRatio < 0.9 { // Не покупаем, если почти достигли максимума
            s.placeOrder(ctx, pairID, symbol, "buy",
                roundInc(q.bid, priceInc),
                roundInc(buySize*levelSizeFactor, sizeInc),
                q.level)
        }
        
        // Размещаем sell ордер
        // Всегда размещаем ордера на продажу для двустороннего рынка
        s.placeOrder(ctx, pairID, symbol, "sell",
            roundInc(q.ask, priceInc),
            roundInc(sellSize*levelSizeFactor, sizeInc),
            q.level)
    }
}

func (s *ConservativeMarketMaker) calculateLevelSpread(
    conditions *MarketConditions, 
    level, totalLevels int,
    minSpread float64,
) float64 {
    baseSpread := 0.001 // 0.1%
    
    if conditions != nil {
        baseSpread = conditions.RecommendedSpread
    }

    // Минимальный спред из конфига пары: бот не должен стоять вплотную к
    // рынку и перехватывать заявки живых пользователей.
    if minSpread > 0 && baseSpread < minSpread {
        baseSpread = minSpread
    }
    
    // Увеличиваем спред для дальних уровней
    levelFactor := 1.0 + float64(level-1)*0.5
    
    // Добавляем случайную составляющую для избежания скопления ордеров
    randomFactor := 0.9 + s.rand.Float64()*0.2
    
    return baseSpread * levelFactor * randomFactor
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
        if distance < minDistance && distance < price*0.01 {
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
