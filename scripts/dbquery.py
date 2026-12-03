#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""按 AI_RUNBOOK §4 G2 闸门 / PITFALLS §3.3 解析 Play 的 library.db。

用法:
    python scripts/dbquery.py <library.db> [--g1-only]

判定:
    CLEAN            无 g1.* 记录 -> G2 通过
    SUBBED n         有 n 条 g1.* 记录 -> G2 不通过，先退订并等到期

注意（PITFALLS 3.3）:
    多商品订阅 inapp_purchase_data 里 productIds 是数组；
    单商品订阅 productIds 为 null，只能从 doc_id（subs:<pkg>:<sku>）反推。
    任何强制要求 productIds 非空的过滤都会漏掉单项订阅。
"""

import json
import sqlite3
import sys
from pathlib import Path

PLAY_PKG = "com.android.vending"
GOOGLE_ONE_PKG = "com.google.android.apps.subscriptions.red"


def sku_from_doc_id(doc_id):
    """doc_id 形如 subs:<pkg>:<sku> 或 inapp:<pkg>:<sku>，取最后一段。"""
    if not doc_id:
        return None
    parts = str(doc_id).split(":")
    return parts[-1] if len(parts) >= 3 else None


def parse_rows(db_path, g1_only=False):
    con = sqlite3.connect("file:%s?mode=ro" % Path(db_path).as_posix(), uri=True)
    con.row_factory = sqlite3.Row
    cols = {r[1] for r in con.execute("pragma table_info(ownership)")}
    if not cols:
        raise SystemExit("ownership 表不存在：%s" % db_path)

    want = ["account", "doc_id", "doc_type", "purchase_time", "inapp_purchase_data"]
    select = [c for c in want if c in cols]
    sql = "select %s from ownership" % ",".join(select)
    if g1_only:
        sql += " where doc_id like '%g1.%'"
    return con.execute(sql).fetchall()


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    db_path = sys.argv[1]
    g1_only = "--g1-only" in sys.argv[2:]
    rows = parse_rows(db_path, g1_only)

    sub_rows = []
    for r in rows:
        doc_id = r["doc_id"] if "doc_id" in r.keys() else ""
        sku = sku_from_doc_id(doc_id)
        if not sku or not sku.startswith("g1."):
            continue

        raw = r["inapp_purchase_data"] if "inapp_purchase_data" in r.keys() else None
        data = {}
        if raw:
            try:
                data = json.loads(raw)
            except (ValueError, TypeError):
                data = {}

        products = data.get("productIds") or data.get("productId")
        if isinstance(products, str):
            products = [products]
        if not products:
            products = [sku]  # 单商品订阅回落

        sub_rows.append({
            "account": r["account"] if "account" in r.keys() else "?",
            "doc_id": doc_id,
            "products": products,
            "state": data.get("purchaseState"),
            "autoRenewing": data.get("autoRenewing"),
            "token": (data.get("purchaseToken") or "")[:24],
            "when": r["purchase_time"] if "purchase_time" in r.keys() else None,
        })

    if not sub_rows:
        print("CLEAN  (ownership 里没有 g1.* 记录 -> G2 通过)")
        return 0

    print("SUBBED %d" % len(sub_rows))
    for s in sub_rows:
        print("  account      : %s" % s["account"])
        print("  doc_id       : %s" % s["doc_id"])
        print("  productIds   : %s" % s["products"])
        print("  purchaseState: %s   autoRenewing: %s" % (s["state"], s["autoRenewing"]))
        print("  token        : %s..." % s["token"])
        print("  purchase_time: %s" % s["when"])
        if s["autoRenewing"] is False:
            print("  ! autoRenewing=False -> 拒绝任何方案变更(responseCode 6)，先恢复续订")
        print("")
    return 1


if __name__ == "__main__":
    sys.exit(main())
