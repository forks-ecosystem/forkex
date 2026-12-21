#!/usr/bin/env python3
"""Патч админки ForkEx: запуск только выбранных пар.

Что делает:
  1. Заменяет обработчик run_scenario в hollaex-adm-index (p9) и
     hollaex-adm-bot (p5) на версию, которая создаёт bot_configs
     на каждую выбранную пару, берёт рабочий order_size из админки
     (с подъёмом до pairs.min_size только при необходимости), не удаляет
     заявки живых пользователей и не пересоздаёт свечи.
  2. Заменяет JS runAllEnabled в hollaex-adm-scenario: выбранные пары
     отправляются одним запросом с pair_params, а не по одной.
  3. Выставляет рабочие объёмы по умолчанию в scenario/scenCard:
     0.01 для lbtc-usdt/lbtc-rvn/rvn-usdt и 10 для evr-rvn.

Скрипт идемпотентен: повторный запуск ничего не меняет.
Перед изменением создаётся резервная копия SQLite-базы.

Пример:
  python3 patch-admin-pairs-launch.py --dry-run
  python3 patch-admin-pairs-launch.py
"""

import argparse
import os
import re
import shutil
import sqlite3
import sys
from datetime import datetime

DEFAULT_DB = "/srv/forkex/hollaex/ixbase.db"
HERE = os.path.dirname(os.path.abspath(__file__))
HANDLER_FILE = os.path.join(HERE, "run_scenario.php")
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
  const selected=[];
  document.querySelectorAll('.pair-tbl tr[data-pair] .pt-enable:checked').forEach(function(chk){
    const row=chk.closest('tr');
    if(!row)return;
    const drow=row.nextElementSibling;
    function pick(cell,detail){
      const d=drow?drow.querySelector('.'+detail):null;
      if(d&&d.value!=='')return d.value;
      const c=row.querySelector('.'+cell);
      return c?(c.dataset.val||c.textContent||''):'';
    }
    selected.push({
      symbol:row.dataset.pair,
      price:pick('pt-price','dt-price'),
      spread:pick('pt-spread','dt-spread'),
      depth:pick('pt-levels','dt-levels'),
      size:pick('pt-volume','dt-volume'),
      candles:pick('pt-candles','dt-candles')
    });
  });
  if(!selected.length){alert('Не выбрано ни одной пары');return;}
  const tasks=[...document.querySelectorAll('#taskList .task input:checked')].map(function(i){return i.dataset.task;});
  const actors=[...document.querySelectorAll('#actors .actor-chk input:checked')].map(function(i){return i.dataset.actor;});
  const pairParams={};
  selected.forEach(function(p){pairParams[p.symbol]={price:p.price,spread:p.spread,depth:p.depth,size:p.size,candles:p.candles};});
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
  selected.forEach(function(p){
    const row=document.querySelector('tr[data-pair="'+p.symbol+'"]');
    if(!row)return;
    const drow=row.nextElementSibling;
    const logEl=(drow&&drow.querySelector('.pt-log'))||row.querySelector('.pt-log');
    if(logEl)logEl.innerHTML='<span style="color:#8b94a3">Запуск '+p.symbol+'…</span>';
  });
  if(typeof scHistLog==='function')scHistLog('Запуск выбранных пар: '+selected.map(function(p){return p.symbol;}).join(', '),'#8b94a3');
  fetch('v.php?ix=hollaex-adm-index&_sel_=p5',{method:'POST',body:fd}).then(function(r){return r.json();}).then(function(j){
    if(j.ok){
      const steps=(j.msg&&j.msg.steps)||[];
      if(typeof scHistLog==='function')steps.forEach(function(s){scHistLog('✓ '+s,'#2ecc71');});
      selected.forEach(function(p){
        const row=document.querySelector('tr[data-pair="'+p.symbol+'"]');
        if(!row)return;
        const drow=row.nextElementSibling;
        const logEl=(drow&&drow.querySelector('.pt-log'))||row.querySelector('.pt-log');
        if(logEl)logEl.innerHTML='<span style="color:#2ecc71">✅ Готово</span>';
      });
    }else{
      if(typeof scHistLog==='function')scHistLog('✗ '+(j.msg||'Ошибка'),'#e74c3c');
      selected.forEach(function(p){
        const row=document.querySelector('tr[data-pair="'+p.symbol+'"]');
        if(!row)return;
        const drow=row.nextElementSibling;
        const logEl=(drow&&drow.querySelector('.pt-log'))||row.querySelector('.pt-log');
        if(logEl)logEl.innerHTML='<span style="color:#e74c3c">✗ '+(j.msg||'Ошибка')+'</span>';
      });
    }
  }).catch(function(e){
    if(typeof scHistLog==='function')scHistLog('✗ Ошибка: '+e.message,'#e74c3c');
  });
}"""

PAIR_DEFAULT_VOLUMES = {
    "lbtc-usdt": "0.01",
    "lbtc-rvn": "0.01",
    "rvn-usdt": "0.01",
    "evr-rvn": "10",
}
PAIR_DEFAULTS = {
    "lbtc-rvn": {"price": "0.156", "spread": "0.50", "levels": "10", "volume": "0.01", "candles": "50"},
    "rvn-usdt": {"price": "0.00053", "spread": "0.50", "levels": "10", "volume": "0.01", "candles": "50"},
    "evr-rvn": {"price": "0.0218", "spread": "0.50", "levels": "3", "volume": "10", "candles": "50"},
}


def load_handler():
    with open(HANDLER_FILE, "r", encoding="utf-8") as f:
        code = f.read()
    if code.startswith("<?php"):
        code = code[5:]
    return code.strip() + "\n"


def replace_handler(code, handler):
    start = code.find("if($act==='run_scenario'){")
    if start < 0:
        raise RuntimeError("не найден if($act==='run_scenario'){")
    # Если обработчик уже был пропатчен, захватываем и его комментарий
    # pairs-launch-fix, чтобы заменить блок целиком (иначе маркер мешал
    # обновлению устаревшего обработчика).
    comment_pos = code.rfind("// pairs-launch-fix", 0, start)
    if comment_pos >= 0 and start - comment_pos < 2000:
        start = code.rfind("\n", 0, comment_pos) + 1
    end = code.find("adm_json(false,'Неизвестное действие');", start)
    if end < 0:
        raise RuntimeError("не найден adm_json(false,'Неизвестное действие');")
    new_code = code[:start] + handler.rstrip() + "\n    " + code[end:]
    return new_code, new_code != code


def replace_save_actors(code):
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


def replace_run_all(code):
    if "pair_params" in code and "runAllEnabled" in code:
        return code, False
    pattern = re.compile(r"function runAllEnabled\(\)\{.*?\n\}", re.S)
    if not pattern.search(code):
        return code, False
    return pattern.sub(NEW_RUN_ALL, code, count=1), True


def patch_pair_card_size(code):
    """Убирает жёсткий fallback объёма '10' при запуске пары из карточки:
    пустое поле должно брать pairs.volume, а не 10 LBTC/EVR."""
    def repl(m):
        stmt = m.group(0)
        if "||'10';" in stmt:
            return stmt.replace("||'10';", "||'';")
        if "||\\'10\\';" in stmt:
            return stmt.replace("||\\'10\\';", "||\\'\\';")
        return stmt
    new_code = re.sub(r"const size=[^\n;]*;", repl, code)
    return new_code, new_code != code



def patch_pair_defaults(code):
    """Выставляет рабочие объёмы в $pairDefaults и добавляет описания
    lbtc-rvn/rvn-usdt/evr-rvn, сохраняя стиль экранирования кавычек."""
    m = re.search(r"\$pairDefaults\s*=\s*\[.*?\];", code, re.S)
    if not m:
        return code, False
    block = m.group(0)
    esc = "\\'" if "\\'" in block else "'"
    lines = block.splitlines()
    present = set()
    for line in lines:
        mm = re.search(r"(\\?')?(lbtc-usdt|btc-usdt|eth-usdt|eth-btc|sol-usdt|trx-usdt|xht-usdt|gor-usdt|kas-usdt|lbtc-rvn|rvn-usdt|evr-rvn)(\\?')?\s*=>", line)
        if mm:
            present.add(mm.group(2))
    out = []
    for line in lines:
        mm = re.search(r"(\\?')?(lbtc-usdt|btc-usdt|eth-usdt|eth-btc|sol-usdt|trx-usdt|xht-usdt|gor-usdt|kas-usdt|lbtc-rvn|rvn-usdt|evr-rvn)(\\?')?\s*=>", line)
        if mm:
            sym = mm.group(2)
            if sym in PAIR_DEFAULT_VOLUMES:
                line = re.sub(r"(volume\\?['\"]*\s*=>\s*\\?['\"]*)[0-9.]+", lambda x: x.group(1) + PAIR_DEFAULT_VOLUMES[sym], line, count=1)
        out.append(line)
        if "lbtc-usdt" in line and "=>" in line:
            for sym, d in PAIR_DEFAULTS.items():
                if sym in present:
                    continue
                vals = ",".join(f"{esc}{k}{esc}=>{esc}{v}{esc}" for k, v in d.items())
                prefix = line[:len(line) - len(line.lstrip())]
                out.append(f"{prefix}{esc}{sym}{esc} =>[{vals}],")
                present.add(sym)
    new_block = "\n".join(out)
    if new_block == block:
        return code, False
    return code[:m.start()] + new_block + code[m.end():], True

def patch_db(db_path, dry_run=False):
    handler = load_handler()
    conn = sqlite3.connect(db_path)
    conn.execute("PRAGMA busy_timeout = 5000")
    try:
        cur = conn.cursor()
        changes = []

        # 1. Обработчики run_scenario.
        for page, fields in (("hollaex-adm-index", ("p9",)), ("hollaex-adm-bot", ("p5", "p9"))):
            for field in fields:
                row = cur.execute(
                    f"SELECT rowid, {field} FROM blkinf00 WHERE p4=? ORDER BY rowid DESC LIMIT 1",
                    (page,),
                ).fetchone()
                if not row:
                    print(f"⚠️  {page}: страница не найдена, пропуск")
                    continue
                rowid, code = row
                if code is None:
                    print(f"⚠️  {page}.{field}: пусто, пропуск")
                    continue
                new_code, changed = replace_handler(code, handler)
                new_code, save_changed = replace_save_actors(new_code)
                changed = changed or save_changed
                if changed:
                    changes.append((page, field, len(code), len(new_code)))
                    if not dry_run:
                        cur.execute(
                            f"UPDATE blkinf00 SET {field}=? WHERE rowid=?",
                            (new_code, rowid),
                        )

        # 2. JS «Запустить выбранные пары» + дефолт объёма.
        for page in ("hollaex-adm-scenario", "hollaex-adm-scen-"):
            for field in ("p5", "p9"):
                row = cur.execute(
                    f"SELECT rowid, {field} FROM blkinf00 WHERE p4=? ORDER BY rowid DESC LIMIT 1",
                    (page,),
                ).fetchone()
                if not row or row[1] is None:
                    continue
                rowid, code = row
                new_code, changed_js = replace_run_all(code)
                new_code, changed_def = patch_pair_defaults(new_code)
                new_code, changed_size = patch_pair_card_size(new_code)
                if changed_js or changed_def or changed_size:
                    changes.append((page, field, len(code), len(new_code)))
                    if not dry_run:
                        cur.execute(
                            f"UPDATE blkinf00 SET {field}=? WHERE rowid=?",
                            (new_code, rowid),
                        )

        # 3. Дефолт объёма в карточке пары.
        for page in ("hollaex-adm-scenCard",):
            for field in ("p5", "p9"):
                row = cur.execute(
                    f"SELECT rowid, {field} FROM blkinf00 WHERE p4=? ORDER BY rowid DESC LIMIT 1",
                    (page,),
                ).fetchone()
                if not row or row[1] is None:
                    continue
                rowid, code = row
                new_code, changed = patch_pair_defaults(code)
                new_code, changed_size = patch_pair_card_size(new_code)
                changed = changed or changed_size
                if changed:
                    changes.append((page, field, len(code), len(new_code)))
                    if not dry_run:
                        cur.execute(
                            f"UPDATE blkinf00 SET {field}=? WHERE rowid=?",
                            (new_code, rowid),
                        )

        if not changes:
            print("✓ Изменений нет: админка уже пропатчена")
            return 0

        for page, field, old_len, new_len in changes:
            print(f"✓ {page}.{field}: {old_len} → {new_len} байт")
        if dry_run:
            print("(dry-run: изменения не записаны)")
            conn.rollback()
        else:
            conn.commit()
            print("✓ Изменения записаны")
        return 0
    finally:
        conn.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default=DEFAULT_DB)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    if not os.path.exists(args.db):
        print(f"✗ База не найдена: {args.db}", file=sys.stderr)
        return 1
    if not os.path.exists(HANDLER_FILE):
        print(f"✗ Нет файла обработчика: {HANDLER_FILE}", file=sys.stderr)
        return 1

    if not args.dry_run:
        stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
        backup = f"{args.db}.bak-pairs-launch-{stamp}"
        shutil.copy2(args.db, backup)
        print(f"✓ Бэкап: {backup}")

    return patch_db(args.db, dry_run=args.dry_run)


if __name__ == "__main__":
    sys.exit(main())
