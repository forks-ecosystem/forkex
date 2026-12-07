#!/usr/bin/env python3
"""Установить в wallet UI блок servercoin-tb-change.

Блок показывает записи wallet_db.system_wallets: список и карточку записи
со всеми атрибутами. Секреты (public_key/private_key/mnemonic) не
раскрываются — только флаг наличия. Запись в system_wallets по-прежнему
делает только server-coin (doc206).

Скрипт идемпотентен:
  * создаёт blkinf00.p4='servercoin-tb-change', если его нет;
  * обновляет p5, если содержимое отличается от servercoin-tb-change.php;
  * переводит ссылку из wallet-tb-system_wallets на новую карточку.

Запуск:
  python3 apply-servercoin-tb-change.py [--db /srv/m-w/ixbase.db] [--dry-run]
"""

import argparse
import os
import shutil
import sqlite3
import sys
from datetime import datetime

DEFAULT_DB = "/srv/m-w/ixbase.db"
HERE = os.path.dirname(os.path.abspath(__file__))
BLOCK_FILE = os.path.join(HERE, "servercoin-tb-change.php")
BLOCK_NAME = "servercoin-tb-change"
TABLE_NAME = "wallet-tb-system_wallets"

OLD_LINK = "v.php?ix=pgDB-EXP_change&p0=$p[0]&db_name=$tb"
NEW_LINK = "v.php?ix=servercoin-tb-change&p0=$p[0]"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default=os.environ.get("WALLET_UI_DB", DEFAULT_DB))
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    if not os.path.exists(args.db):
        print(f"нет файла БД: {args.db}", file=sys.stderr)
        return 1
    if not os.path.exists(BLOCK_FILE):
        print(f"нет файла блока: {BLOCK_FILE}", file=sys.stderr)
        return 1

    with open(BLOCK_FILE, encoding="utf-8") as f:
        block_code = f.read()

    con = sqlite3.connect(args.db)
    cur = con.cursor()

    actions = []

    row = cur.execute(
        "SELECT p0, p5 FROM blkinf00 WHERE p4 = ?", (BLOCK_NAME,)
    ).fetchone()
    if row is None:
        actions.append(("insert", None, block_code))
    else:
        row_id, current = row
        if current != block_code:
            actions.append(("update", row_id, block_code))

    table = cur.execute(
        "SELECT p0, p5 FROM blkinf00 WHERE p4 = ?", (TABLE_NAME,)
    ).fetchone()
    if table is not None and OLD_LINK in (table[1] or ""):
        table_code = table[1].replace(OLD_LINK, NEW_LINK)
        actions.append(("link", table[0], table_code))

    if not actions:
        print("все изменения уже применены")
        return 0

    for kind, row_id, _ in actions:
        if kind == "insert":
            print(f"будет создан {BLOCK_NAME}")
        elif kind == "update":
            print(f"будет обновлён {BLOCK_NAME} (id={row_id})")
        else:
            print(f"будет обновлена ссылка в {TABLE_NAME} (id={row_id})")

    if args.dry_run:
        print("dry-run: изменения не записаны")
        return 0

    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    backup = f"{args.db}.bak-servercoin-tb-change-{stamp}"
    shutil.copy2(args.db, backup)
    os.chmod(backup, 0o600)

    now = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    for kind, row_id, code in actions:
        if kind == "insert":
            cur.execute(
                "INSERT INTO blkinf00 (p1, p4, p5) VALUES (?, ?, ?)",
                (now, BLOCK_NAME, code),
            )
        else:
            cur.execute(
                "UPDATE blkinf00 SET p5 = ?, p1 = ? WHERE p0 = ?",
                (code, now, row_id),
            )
    con.commit()
    print(f"обновлено: {', '.join(kind for kind, _, _ in actions)}")
    print(f"резервная копия: {backup}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
