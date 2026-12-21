#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Идемпотентно добавляет клавиатурную навигацию по меню на страницу ix=forkex.

Страница хранится в SQLite /srv/fork/ixbase.db (таблица blkinf00, p4='forkex'),
поля p5 и p9. Скрипт:
  - делает резервную копию БД через sqlite3 backup API;
  - добавляет data-link пунктам меню;
  - добавляет CSS фокуса/прокрутки сайдбара;
  - добавляет JS: стрелки, Home/End, Enter/Space, roving tabindex,
    focus() и scrollIntoView({block:'nearest'}).
"""

import argparse
import datetime
import os
import sqlite3
import sys

DB_DEFAULT = "/srv/fork/ixbase.db"
BACKUP_DIR = "/root/backups"

MARKER = "initForkexMenuKeyboard"
OLD_LINK = "<a href=javascript:void(0) onclick=loadIframe('$lf')>"
NEW_LINK = "<a href='javascript:void(0)' data-link='$lf' onclick=loadIframe('$lf')>"

CSS = """<style>
#sidebar { overflow-y: auto; }
#sidebar ul li a:focus {
  outline: 2px solid #9aa8ff;
  outline-offset: 2px;
  background-color: #34495e;
  border-radius: 4px;
}
#sidebar ul li a[aria-current='true'] { color: #9aa8ff; }
</style>"""

JS = """<script>
/* forkex-menu-keyboard: стрелки/Home/End/Enter/Space по списку меню */
(function(){
  function initForkexMenuKeyboard(){
    var nav=document.getElementById('sidebar');
    if(!nav) return;
    var items=Array.prototype.slice.call(nav.querySelectorAll('ul li > a'));
    if(!items.length) return;
    var current=0;
    function setCurrent(i, moveFocus){
      if(i<0) i=items.length-1;
      if(i>=items.length) i=0;
      current=i;
      items.forEach(function(el,n){
        el.tabIndex=(n===current)?0:-1;
        if(n===current) el.setAttribute('aria-current','true');
        else el.removeAttribute('aria-current');
      });
      if(moveFocus){
        var el=items[current];
        el.focus();
        if(el.scrollIntoView) el.scrollIntoView({block:'nearest', inline:'nearest'});
      }
    }
    items.forEach(function(el,n){
      el.tabIndex=(n===0)?0:-1;
      el.addEventListener('focus',function(){ setCurrent(n,false); });
      el.addEventListener('keydown',function(e){
        var key=e.key;
        if(key==='ArrowDown' || key==='ArrowRight'){ e.preventDefault(); setCurrent(current+1,true); }
        else if(key==='ArrowUp' || key==='ArrowLeft'){ e.preventDefault(); setCurrent(current-1,true); }
        else if(key==='Home'){ e.preventDefault(); setCurrent(0,true); }
        else if(key==='End'){ e.preventDefault(); setCurrent(items.length-1,true); }
        else if(key==='Enter' || key===' '){
          e.preventDefault();
          var link=el.getAttribute('data-link');
          if(link && typeof loadIframe==='function') loadIframe(link);
          else if(typeof el.click==='function') el.click();
        }
      });
    });
    setCurrent(0,false);
  }
  if(document.readyState==='loading') document.addEventListener('DOMContentLoaded', initForkexMenuKeyboard);
  else initForkexMenuKeyboard();
})();
</script>"""


def backup_db(src, dst):
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    src_con = sqlite3.connect(src)
    dst_con = sqlite3.connect(dst)
    try:
        src_con.backup(dst_con)
    finally:
        dst_con.close()
        src_con.close()


def patch_page(text):
    if MARKER in text:
        return text, False
    if text.count(OLD_LINK) != 1:
        raise RuntimeError("не найден уникальный шаблон ссылки меню (найдено %d)" % text.count(OLD_LINK))
    if text.count("<title>ForkEx</title>") != 1:
        raise RuntimeError("не найден уникальный <title>ForkEx</title>")
    if text.count("</body>") != 1:
        raise RuntimeError("не найден уникальный </body>")
    text = text.replace(OLD_LINK, NEW_LINK)
    text = text.replace("<title>ForkEx</title>", "<title>ForkEx</title>\n" + CSS)
    text = text.replace("</body>", JS + "\n</body>")
    return text, True


def main():
    ap = argparse.ArgumentParser(description="Клавиатурная навигация по меню ix=forkex")
    ap.add_argument("--db", default=DB_DEFAULT, help="путь к SQLite базе v.php")
    ap.add_argument("--no-backup", action="store_true", help="не делать резервную копию")
    args = ap.parse_args()

    if not os.path.exists(args.db):
        print("DB не найдена: %s" % args.db, file=sys.stderr)
        return 1

    if not args.no_backup:
        stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        backup_path = os.path.join(BACKUP_DIR, "ixbase-before-forkex-kb-nav-%s.db" % stamp)
        backup_db(args.db, backup_path)
        print("backup: %s" % backup_path)

    con = sqlite3.connect(args.db, timeout=30)
    try:
        con.execute("PRAGMA busy_timeout=30000")
        rows = con.execute(
            "SELECT p0, p5, p9 FROM blkinf00 WHERE p4='forkex'"
        ).fetchall()
        if len(rows) != 1:
            print("ожидалась одна строка p4='forkex', найдено %d" % len(rows), file=sys.stderr)
            return 1
        p0, p5, p9 = rows[0]
        new_p5, ch5 = patch_page(p5 or "")
        new_p9, ch9 = patch_page(p9 or "")
        if not ch5 and not ch9:
            print("уже пропатчено (маркер %s присутствует)" % MARKER)
            return 0
        con.execute("BEGIN IMMEDIATE")
        con.execute("UPDATE blkinf00 SET p5=?, p9=? WHERE p0=?", (new_p5, new_p9, p0))
        con.execute("COMMIT")
        qc = con.execute("PRAGMA quick_check").fetchone()[0]
        print("updated p0=%s p5_changed=%s p9_changed=%s lengths=%d/%d quick_check=%s" % (
            p0, ch5, ch9, len(new_p5), len(new_p9), qc))
        if qc != "ok":
            return 1
        return 0
    finally:
        con.close()


if __name__ == "__main__":
    sys.exit(main())
