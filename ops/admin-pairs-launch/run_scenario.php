<?php
// pairs-launch-fix: выбор пар в админке — источник истины.
// Обработчик cold-сценария: запускает ботов только для выбранных пар,
// создаёт/обновляет bot_configs на каждую пару и не трогает заявки
// живых пользователей. Размер заявки поднимается до pairs.min_size,
// иначе триггер fx_order_price_guard отклоняет её с SIZE_BELOW_MIN.
    if($act==='run_scenario'){
        $scenario=$_POST['scenario']??'';
        $steps=[];
        if($scenario==='cold'){
            $usePairs=json_decode($_POST['pairs']??'[]',true);
            if(!is_array($usePairs)||!count($usePairs))$usePairs=['lbtc-usdt'];
            $actors=json_decode($_POST['actors']??'[]',true);
            if(!is_array($actors))$actors=[];
            $actors=array_values(array_unique(array_filter(array_map('intval',$actors),function($v){return $v>=100&&$v<=109;})));
            $pairParams=json_decode($_POST['pair_params']??'{}',true);
            if(!is_array($pairParams))$pairParams=[];
            // selection — кнопка «Запустить выбранные пары»: выбранный набор
            // полностью определяет, какие боты должны работать.
            // pair — запуск из карточки пары: не трогаем ботов других пар.
            $scope=($_POST['scope']??'pair')==='selection'?'selection':'pair';

            // Проверяем пары и собираем их параметры.
            $selectedPairs=[];
            foreach($usePairs as $pairSymRaw){
                $pairSym=pg_escape_string($dbconn,(string)$pairSymRaw);
                $pr=@pg_fetch_assoc(@pg_query($dbconn,"SELECT id,symbol,min_size,increment_size FROM pairs WHERE symbol='$pairSym' LIMIT 1"));
                if(!$pr){$steps[]="пара $pairSymRaw не найдена в pairs";continue;}
                $selectedPairs[$pr['symbol']]=[
                    'id'=>intval($pr['id']),
                    'min_size'=>floatval($pr['min_size']),
                    'increment_size'=>floatval($pr['increment_size'])
                ];
            }
            if(!count($selectedPairs))adm_json(false,'Не выбрано ни одной существующей пары');

            // Выбор в админке — источник истины: сначала выключаем все
            // bot_configs акторов, затем включим только выбранные пары.
            // Для запуска из карточки пары выключаем только конфиги этой
            // пары у невыбранных акторов, чтобы не гасить другие пары.
            if(count($actors)){
                $allRange=implode(',',range(100,109));
                if($scope==='selection'){
                    @pg_query($dbconn,"UPDATE bot_configs SET is_active=false,updated_at=NOW() WHERE bot_user_id IN ($allRange)");
                    @pg_query($dbconn,"UPDATE market_makers SET active=false,updated_at=NOW() WHERE buyer_id IN ($allRange) OR seller_id IN ($allRange)");
                } else {
                    $selActors=implode(',',$actors);
                    foreach($selectedPairs as $pairSym=>$meta){
                        $pairSymEsc=pg_escape_string($dbconn,$pairSym);
                        @pg_query($dbconn,"UPDATE bot_configs SET is_active=false,updated_at=NOW() WHERE bot_user_id IN ($allRange) AND bot_user_id NOT IN ($selActors) AND parameters->>'symbol'='$pairSymEsc'");
                    }
                }
            }

            // Возврат стартовых балансов (идемпотентно).
            $n=@pg_fetch_row(@pg_query($dbconn,"SELECT count(*) FROM adm_start_balances"));
            if($n && $n[0]>0){
                @pg_query($dbconn,"INSERT INTO balances (user_id,currency,balance,available,locked,updated_at)
                      SELECT user_id,currency,balance,available,locked,NOW() FROM adm_start_balances
                      ON CONFLICT (user_id,currency) DO UPDATE SET balance=EXCLUDED.balance,available=EXCLUDED.available,locked=EXCLUDED.locked,updated_at=NOW()");
                $steps[]='балансы восстановлены ('.$n[0].' записей)';
            } else { $steps[]='снимок балансов пуст — пропущено'; }

            $strategyJsonDefault=pg_escape_string($dbconn,json_encode(['name'=>'Conservative Market Maker','version'=>'1.0','settings'=>['update_rate'=>300],'code_name'=>'conservative_market_maker'],JSON_UNESCAPED_UNICODE));
            $interval=300;
            $totalCandles=0;
            $totalBots=0;

            foreach($selectedPairs as $pairSym=>$meta){
                $pairId=$meta['id'];
                $minSize=$meta['min_size'];
                $incrSize=$meta['increment_size'];
                $pp=isset($pairParams[$pairSym])&&is_array($pairParams[$pairSym])?$pairParams[$pairSym]:[];
                $price=floatval($pp['price']??$_POST['price']??0.0001);
                $spread=floatval($pp['spread']??$_POST['spread']??0.05);
                $depth=intval($pp['depth']??$_POST['depth']??10); if($depth<1)$depth=10;
                $size=floatval($pp['size']??$_POST['size']??10);
                $candlesCount=intval($pp['candles']??$_POST['candles']??50);
                if($price<=0)$price=0.0001;
                if($spread<0)$spread=0.05;

                // Минимальный размер заявки задаётся в базовой валюте.
                // Поднимаем размер до min_size и выравниваем по increment_size,
                // иначе триггер fx_order_price_guard отклонит заявку
                // (SIZE_BELOW_MIN) и бот будет выглядеть «не запущенным».
                if($minSize>0 && $size<$minSize)$size=$minSize;
                if($incrSize>0 && $size>0){
                    $size=round(ceil($size/$incrSize-1e-12)*$incrSize,12);
                }
                if($size<=0)$size=($minSize>0?$minSize:1);

                // Сбрасываем только заявки выбранных ботов этой пары;
                // заявки живых пользователей не трогаем.
                if(count($actors)){
                    $ids=implode(',',$actors);
                    @pg_query($dbconn,"DELETE FROM orders WHERE pair_id=$pairId AND (bot_user_id IN ($ids) OR user_id IN ($ids) OR config_id IN (SELECT id FROM bot_configs WHERE bot_user_id IN ($ids)))");
                    @pg_query($dbconn,"DELETE FROM trades WHERE symbol='$pairSym' AND maker_id IN ($ids) AND taker_id IN ($ids)");
                }
                @pg_query($dbconn,"DELETE FROM candles WHERE pair_id=$pairId");
                $steps[]="$pairSym: данные пары сброшены (ордера только выбранных ботов)";

                // Свечи.
                $halfSpread=$spread/200;
                $added=0; $start=strtotime('today 00:00:00'); $now=time();
                for($t=$start;$t<$now&&$added<$candlesCount;$t+=$interval){
                    $r=@pg_fetch_row(pg_query($dbconn,"SELECT 1 FROM candles WHERE pair_id=$pairId AND timestamp=$t AND timeframe='5m'"));
                    if(!$r){
                        $noise=1+(mt_rand(-50,50)/10000);
                        $o=$price*$noise; $h=$o*(1+$halfSpread); $l=$o*(1-$halfSpread); $c=$o*(1+mt_rand(-30,30)/10000); $v=mt_rand(100,5000);
                        @pg_query($dbconn,"INSERT INTO candles (pair_id,timeframe,timestamp,open,high,low,close,volume) VALUES ($pairId,'5m',$t,$o,$h,$l,$c,$v)");
                        $added++;
                    }
                }
                $totalCandles+=$added;
                if($added>0)$steps[]="свечи $pairSym: $added";

                // bot_configs: отдельная запись на каждую выбранную пару.
                if(count($actors)){
                    foreach($actors as $uid){
                        $existing=@pg_fetch_assoc(@pg_query($dbconn,"SELECT id,strategy,parameters FROM bot_configs WHERE bot_user_id=$uid AND parameters->>'symbol'='$pairSym' ORDER BY id LIMIT 1"));
                        $template=null;
                        if(!$existing){
                            $template=@pg_fetch_assoc(@pg_query($dbconn,"SELECT strategy,parameters FROM bot_configs WHERE bot_user_id=$uid ORDER BY id LIMIT 1"));
                        }
                        $strategy=$existing?$existing['strategy']:($template?$template['strategy']:$strategyJsonDefault);
                        $params=[];
                        if($existing)$params=(array)json_decode($existing['parameters'],true);
                        elseif($template)$params=(array)json_decode($template['parameters'],true);
                        $params['symbol']=$pairSym;
                        $params['pair_id']=$pairId;
                        $params['spread']=$spread;
                        $params['levels']=$depth;
                        $params['order_size']=$size;
                        // Динамический сайзинг стратегий читает order_size_min/max
                        // и игнорирует order_size, если границы остались старыми.
                        // Фиксируем обе границы на размере пары, чтобы заявка
                        // не опускалась ниже pairs.min_size.
                        $params['order_size_min']=$size;
                        $params['order_size_max']=$size;
                        if(!isset($params['max_position'])||floatval($params['max_position'])<$size*$depth)$params['max_position']=$size*$depth;
                        $strategyEsc=pg_escape_string($dbconn,$strategy);
                        $paramsJson=pg_escape_string($dbconn,json_encode($params,JSON_UNESCAPED_UNICODE));
                        $cfgName=pg_escape_string($dbconn,"Actor #$uid · $pairSym");
                        if($existing){
                            @pg_query($dbconn,"UPDATE bot_configs SET strategy='$strategyEsc'::jsonb,parameters='$paramsJson'::jsonb,is_active=true,updated_at=NOW() WHERE id={$existing['id']}");
                        }else{
                            @pg_query($dbconn,"INSERT INTO bot_configs (name,bot_user_id,strategy,parameters,is_active) VALUES ('$cfgName',$uid,'$strategyEsc'::jsonb,'$paramsJson'::jsonb,true)");
                        }
                        $totalBots++;
                    }
                }
            }

            // Включаем маркет-мейкеров только для выбранных акторов.
            if(count($actors)){
                $ids=implode(',',$actors);
                @pg_query($dbconn,"UPDATE market_makers SET active=true,updated_at=NOW() WHERE buyer_id IN ($ids) OR seller_id IN ($ids)");
                $steps[]='маркет-мейкеры активированы для выбранных Trading Actors';
            }
            $steps[]="всего свечей: $totalCandles";
            $steps[]="bot_configs подготовлено: $totalBots";
            $steps[]='бот перечитает bot_configs автоматически в течение 10 секунд';
            adm_json(true,['ok'=>true,'steps'=>$steps]);
        }
        if($scenario==='basic'){
            adm_json(true,['ok'=>true,'steps'=>['Базовые требования уже выполнены']]);
        }
        adm_json(false,'Неизвестный сценарий');
    }
