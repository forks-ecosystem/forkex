#!/usr/bin/env python3
"""Патч файловой админки ForkEx: запуск только выбранных пар.

Страницы `adm/index.php` и `adm/scenario.php` — файловая (не SQLite)
часть админки. Именно её открывает оператор: scenario.php формирует
таблицу пар и отправляет `run_scenario` в index.php.

Что меняется:
  1. Обработчик `run_scenario` в index.php заменяется на общий обработчик
     из `run_scenario.php` (per-pair bot_configs, order_size >= min_size,
     удаление только заявок выбранных ботов).
  2. `runAllEnabled` в scenario.php отправляет один запрос на все
     выбранные пары с `scope=selection` и `pair_params`, а не по одному
     POST на пару.
  3. Дефолтный объём LBTC-пары поднимается с 10 до 20 (min_size).
  4. По умолчанию включены все три беты-пары: lbtc-usdt, lbtc-rvn, rvn-usdt.

Скрипт идемпотентен: повторный запуск ничего не меняет.
Перед изменением создаются резервные копии файлов.

Пример:
  python3 patch-admin-files.py --dry-run
  python3 patch-admin-files.py
"""

import argparse
import os
import re
import shutil
import sys
from datetime import datetime

HERE = os.path.dirname(os.path.abspath(__file__))
HANDLER_FILE = os.path.join(HERE, "run_scenario.php")
INDEX_FILE = "/var/www/html/hollaex/adm/index.php"
SCENARIO_FILE = "/var/www/html/hollaex/adm/scenario.php"
MARKER = "pairs-launch-fix"
SAVE_ACTORS_MARKER = "actors-save-fix"
NEW_SAVE_ACTORS = """if($act==='save_actors_config'){
        // actors-save-fix: выбор акторов хранится на клиенте (localStorage)
        // и передаётся в run_scenario. Здесь ничего не активируем, иначе
        // кнопка Save гасит ботов других пар и включает случайный bot_config.
        $ids=array_values(array_filter(array_map('intval',explode(',',$_POST['actors']??'')),function($v){return $v>=100&&$v<=109;}));
        adm_json(true,'акторы сохранены: '.count($ids));
    }"""

NEW_RUN_ALL = """function runAllEnabled(){
  // pairs-launch-fix: один запрос на все выбранные пары.
  const selected=[];
  document.querySelectorAll('.pair-tbl tr').forEach(function(row){
    const chk=row.querySelector('.pt-enable');
    if(!chk||!chk.checked)return;
    const sym=chk.dataset.pair;
    if(!sym)return;
    selected.push({
      symbol:sym,
      price:(row.querySelector('.pt-price')||{}).value||'',
      spread:(row.querySelector('.pt-spread')||{}).value||'',
      depth:(row.querySelector('.pt-levels')||{}).value||'',
      size:(row.querySelector('.pt-volume')||{}).value||'',
      candles:(row.querySelector('.pt-candles')||{}).value||''
    });
  });
  if(!selected.length){alert('Не выбрано ни одной пары');return;}
  const tasks=[...document.querySelectorAll('#taskList .task input:checked')].map(function(i){return i.dataset.task;});
  const actors=[...document.querySelectorAll('#actors .actor-chk input:checked')].map(function(i){return i.dataset.actor;});
  const pairParams={};
  selected.forEach(function(p){pairParams[p.symbol]={price:p.price,spread:p.spread,depth:p.depth,size:p.size,candles:p.candles};});
  function rowFor(sym){
    return [...document.querySelectorAll('.pair-tbl tr')].find(function(r){
      const c=r.querySelector('.pt-enable');
      return c&&c.dataset.pair===sym;
    })||null;
  }
  const fd=new FormData();
  fd.append('action','run_scenario');
  fd.append('scenario','cold');
  fd.append('scope','selection');
  fd.append('tasks',JSON.stringify(tasks));
  fd.append('pairs',JSON.stringify(selected.map(function(p){return p.symbol;})));
  fd.append('pair_params',JSON.stringify(pairParams));
  fd.append('actors',JSON.stringify(actors));
  fd.append('price',selected[0].price);
  fd.append('spread',selected[0].spread);
  fd.append('depth',selected[0].depth);
  fd.append('size',selected[0].size);
  fd.append('candles',selected[0].candles);
  document.querySelectorAll('.btn-pair-launch').forEach(function(b){b.disabled=true;});
  selected.forEach(function(p){
    const row=rowFor(p.symbol);
    const logEl=row?row.querySelector('.pt-log'):null;
    if(logEl)logEl.innerHTML='<span style="color:#8b94a3">Запуск '+p.symbol+'…</span>';
  });
  log('Запуск выбранных пар: '+selected.map(function(p){return p.symbol;}).join(', '));
  fetch('index.php',{method:'POST',body:fd}).then(function(r){return r.json();}).then(function(j){
    if(j.ok){
      const steps=(j.msg&&j.msg.steps)||[];
      steps.forEach(function(s){log('✓ '+s,'ok');});
      selected.forEach(function(p){
        const row=rowFor(p.symbol);
        const logEl=row?row.querySelector('.pt-log'):null;
        if(logEl)logEl.innerHTML='<span style="color:#2ecc71">✅ Готово</span>';
      });
    }else{
      log('✗ '+(j.msg||'Ошибка'),'err');
      selected.forEach(function(p){
        const row=rowFor(p.symbol);
        const logEl=row?row.querySelector('.pt-log'):null;
        if(logEl)logEl.innerHTML='<span style="color:#e74c3c">✗ '+(j.msg||'Ошибка')+'</span>';
      });
    }
  }).catch(function(e){log('✗ Ошибка: '+e.message,'err');}).finally(function(){
    document.querySelectorAll('.btn-pair-launch').forEach(function(b){
      const chk=b.closest('tr').querySelector('.pt-enable');
      b.disabled=!chk||!chk.checked;
    });
  });
}"""

OLD_RUN_ALL_RE = re.compile(r"function runAllEnabled\(\)\{.*?\n\}", re.S)
OLD_DEFAULT = "'lbtc-usdt'=>['price'=>'0.000100','spread'=>'0.50','levels'=>'10','volume'=>'10'"
NEW_DEFAULT = "'lbtc-usdt'=>['price'=>'0.000100','spread'=>'0.50','levels'=>'10','volume'=>'20'"
OLD_ENABLED = "$defaultEnabled=['lbtc-usdt'];"
NEW_ENABLED = "$defaultEnabled=['lbtc-usdt','lbtc-rvn','rvn-usdt'];"


def load_handler():
    with open(HANDLER_FILE, "r", encoding="utf-8") as f:
        code = f.read()
    if code.startswith("<?php"):
        code = code[5:]
    return code.strip() + "\n"


def patch_save_actors(code):
    if SAVE_ACTORS_MARKER in code:
        return code, False
    start = code.find("if($act==='save_actors_config'){")
    if start < 0:
        return code, False
    marker = 'adm_json(true,"сохранено $count акторов");'
    mid = code.find(marker, start)
    if mid < 0:
        return code, False
    end = code.find("}", mid)
    if end < 0:
        return code, False
    return code[:start] + NEW_SAVE_ACTORS + code[end + 1:], True


def patch_index(code, handler):
    code, save_changed = patch_save_actors(code)
    start = code.find("if($act==='run_scenario'){")
    if start < 0:
        raise RuntimeError("index.php: не найден if($act==='run_scenario'){")
    # Заменяем обработчик целиком даже при наличии маркера pairs-launch-fix,
    # чтобы обновления run_scenario.php доезжали до уже пропатченной админки.
    comment_pos = code.rfind("// pairs-launch-fix", 0, start)
    if comment_pos >= 0 and start - comment_pos < 2000:
        start = code.rfind("\n", 0, comment_pos) + 1
    end = code.find("adm_json(false,'Неизвестное действие');", start)
    if end < 0:
        raise RuntimeError("index.php: не найден adm_json(false,'Неизвестное действие');")
    new_code = code[:start] + handler.rstrip() + "\n    " + code[end:]
    return new_code, save_changed or new_code != code


def patch_scenario(code):
    changed = False
    if MARKER not in code:
        if not OLD_RUN_ALL_RE.search(code):
            raise RuntimeError("scenario.php: не найден runAllEnabled")
        code = OLD_RUN_ALL_RE.sub(NEW_RUN_ALL, code, count=1)
        changed = True
    if OLD_DEFAULT in code:
        code = code.replace(OLD_DEFAULT, NEW_DEFAULT)
        changed = True
    if OLD_ENABLED in code:
        code = code.replace(OLD_ENABLED, NEW_ENABLED)
        changed = True
    return code, changed


def backup(path):
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    dst = f"{path}.bak-pairs-launch-{stamp}"
    shutil.copy2(path, dst)
    print(f"✓ Бэкап: {dst}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--index", default=INDEX_FILE)
    parser.add_argument("--scenario", default=SCENARIO_FILE)
    args = parser.parse_args()

    for path in (args.index, args.scenario):
        if not os.path.exists(path):
            print(f"✗ Файл не найден: {path}", file=sys.stderr)
            return 1

    handler = load_handler()
    with open(args.index, "r", encoding="utf-8") as f:
        index_code = f.read()
    with open(args.scenario, "r", encoding="utf-8") as f:
        scenario_code = f.read()

    new_index, index_changed = patch_index(index_code, handler)
    new_scenario, scenario_changed = patch_scenario(scenario_code)

    if not index_changed and not scenario_changed:
        print("✓ Изменений нет: файловая админка уже пропатчена")
        return 0

    if index_changed:
        print(f"✓ index.php: {len(index_code)} → {len(new_index)} байт")
    if scenario_changed:
        print(f"✓ scenario.php: {len(scenario_code)} → {len(new_scenario)} байт")

    if args.dry_run:
        print("(dry-run: изменения не записаны)")
        return 0

    if index_changed:
        backup(args.index)
        with open(args.index, "w", encoding="utf-8") as f:
            f.write(new_index)
    if scenario_changed:
        backup(args.scenario)
        with open(args.scenario, "w", encoding="utf-8") as f:
            f.write(new_scenario)
    print("✓ Изменения записаны")
    return 0


if __name__ == "__main__":
    sys.exit(main())
