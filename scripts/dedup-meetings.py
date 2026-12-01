#!/usr/bin/env python3
"""
Gộp các dòng transcript bị duplicate:
- Cùng meeting_id + speaker + text
- start_ts cách nhau dưới 10 giây
Giữ dòng sớm nhất, xóa các dòng còn lại.
Chạy với --dry-run để chỉ in ra, không xóa.
"""
import sqlite3, sys, os
from datetime import datetime, timezone

DB = os.path.expanduser("~/.deskbuddy/inbox.db")
DRY_RUN = "--dry-run" in sys.argv

con = sqlite3.connect(DB)
con.row_factory = sqlite3.Row

rows = con.execute("""
    SELECT rowid as rid, meeting_id, speaker, text, start_ts
    FROM meeting_lines
    ORDER BY meeting_id, speaker, text, start_ts
""").fetchall()

to_delete = []
i = 0
while i < len(rows):
    j = i + 1
    while j < len(rows):
        a, b = rows[i], rows[j]
        if a["meeting_id"] != b["meeting_id"] or a["speaker"] != b["speaker"] or a["text"] != b["text"]:
            break
        # Parse timestamps
        def parse(ts):
            ts = ts.replace("Z", "+00:00")
            return datetime.fromisoformat(ts)
        ta, tb = parse(a["start_ts"]), parse(b["start_ts"])
        diff = abs((tb - ta).total_seconds())
        if diff <= 10:
            to_delete.append(b["rid"])
            if DRY_RUN:
                print(f"  DELETE rowid={b['rid']} meeting={b['meeting_id']} speaker='{b['speaker']}' text='{b['text'][:60]}' diff={diff:.1f}s")
            j += 1
        else:
            break
    i = j if j > i + 1 else i + 1

print(f"\n{'[DRY RUN] ' if DRY_RUN else ''}Sẽ xóa {len(to_delete)} dòng duplicate / {len(rows)} tổng")

if not DRY_RUN and to_delete:
    con.execute(f"DELETE FROM meeting_lines WHERE rowid IN ({','.join(str(r) for r in to_delete)})")
    con.commit()
    print(f"Đã xóa {len(to_delete)} dòng.")

con.close()
