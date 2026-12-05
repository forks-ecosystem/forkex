#!/usr/bin/env python3
"""Привести SQLite-сниппеты wallet.forkex.life к схеме doc206.

Скрипт идемпотентен: повторный запуск ничего не меняет. Перед изменениями
делает резервную копию базы рядом с оригиналом.

Что меняется:
  w-symbol   — в запрос /v2/wallet добавляется reveal_mnemonic: true;
  w-wallet-set — удаляется второй writer system_wallets (Postgres);
  w-home     — null-guard для #DD/#KN (панель и drag-handle закомментированы).

Запуск:
  python3 patch-wallet-ui.py [--db /srv/m-w/ixbase.db] [--dry-run]
"""

import argparse
import os
import shutil
import sqlite3
import sys
from datetime import datetime

DEFAULT_DB = "/srv/m-w/ixbase.db"


def patch_w_symbol(code):
    old = "body: JSON.stringify({ user_id: user_id, server_name: server_name })"
    new = "body: JSON.stringify({ user_id: user_id, server_name: server_name, reveal_mnemonic: true })"
    if "reveal_mnemonic: true" in code:
        return code, False
    if old not in code:
        raise RuntimeError("w-symbol: не найден вызов /v2/wallet")
    return code.replace(old, new, 1), True


def patch_w_wallet_set(code):
    new_marker = "// Проводка в wallet_db.system_wallets теперь выполняется server-coin (doc206)."
    if new_marker in code:
        return code, False
    start = "// Проводка также в wallet_db.system_wallets"
    end = "if ($result) {"
    i = code.find(start)
    j = code.find(end, i)
    if i < 0 or j < 0:
        raise RuntimeError("w-wallet-set: не найден блок записи в system_wallets")
    replacement = (
        "// Проводка в wallet_db.system_wallets теперь выполняется server-coin (doc206).\n"
        "// PHP-слой пишет только в legacy SQLite и не является вторым writer'ом.\n"
    )
    return code[:i] + replacement + code[j:], True


def patch_w_home(code):
    changed = False

    old_place = (
        "function place(v){ var W=document.documentElement.clientWidth,"
        "d=KN.offsetWidth; KN.style.left=Math.round((v/100)*(W-d))+'px'; }"
    )
    new_place = """function place(v){
    var el=document.getElementById('KN');
    if(!el) return;
    var W=document.documentElement.clientWidth,d=el.offsetWidth;
    el.style.left=Math.round((v/100)*(W-d))+'px';
}"""
    if old_place in code:
        code = code.replace(old_place, new_place, 1)
        changed = True

    old_from = """function fromX(x){
    var W=document.documentElement.clientWidth;
    var d=KN.offsetWidth;
    return lim((x-d/2)/(W-d)*100);
}"""
    new_from = """function fromX(x){
    var el=document.getElementById('KN');
    if(!el) return 50;
    var W=document.documentElement.clientWidth;
    var d=el.offsetWidth;
    return lim((x-d/2)/(W-d)*100);
}"""
    if old_from in code:
        code = code.replace(old_from, new_from, 1)
        changed = True

    old_drag = """(function(){
  var dd=document.getElementById('DD');
  dd.addEventListener('mousedown',function(e){"""
    new_drag = """(function(){
  var dd=document.getElementById('DD');
  if(!dd) return;
  dd.addEventListener('mousedown',function(e){"""
    if old_drag in code:
        code = code.replace(old_drag, new_drag, 1)
        changed = True

    return code, changed


PATCHES = {
    "w-symbol": patch_w_symbol,
    "w-wallet-set": patch_w_wallet_set,
    "w-home": patch_w_home,
}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default=os.environ.get("WALLET_UI_DB", DEFAULT_DB))
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    if not os.path.exists(args.db):
        print(f"нет файла БД: {args.db}", file=sys.stderr)
        return 1

    con = sqlite3.connect(args.db)
    cur = con.cursor()
    rows = cur.execute(
        "SELECT p0, p4, p5 FROM blkinf00 WHERE p4 IN ('w-symbol','w-wallet-set','w-home')"
    ).fetchall()
    by_name = {name: (row_id, code) for row_id, name, code in rows}
    missing = [name for name in PATCHES if name not in by_name]
    if missing:
        print(f"нет сниппетов: {', '.join(missing)}", file=sys.stderr)
        return 1

    planned = []
    for name, patcher in PATCHES.items():
        row_id, original = by_name[name]
        crlf = "\r\n" in original
        code = original.replace("\r\n", "\n")
        new_code, changed = patcher(code)
        if changed:
            if crlf:
                new_code = new_code.replace("\n", "\r\n")
            planned.append((name, row_id, new_code))

    if not planned:
        print("все патчи уже применены")
        return 0

    for name, row_id, _ in planned:
        print(f"будет обновлён {name} (id={row_id})")
    if args.dry_run:
        print("dry-run: изменения не записаны")
        return 0

    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    backup = f"{args.db}.bak-wallet-ui-{stamp}"
    shutil.copy2(args.db, backup)
    os.chmod(backup, 0o600)

    for name, row_id, new_code in planned:
        cur.execute("UPDATE blkinf00 SET p5=? WHERE p0=?", (new_code, row_id))
    con.commit()
    print(f"обновлено: {', '.join(name for name, _, _ in planned)}")
    print(f"резервная копия: {backup}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
