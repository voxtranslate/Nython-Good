# nython: python
# sqlite3 inventory: schema migrations (PRAGMA user_version), transactions with rollback, a CSV
# import/export round trip, constraints, aggregates, window functions, user functions, row factories.
import sqlite3, csv, io, os, tempfile

MIGRATIONS = [
    "CREATE TABLE items (id INTEGER PRIMARY KEY, sku TEXT UNIQUE NOT NULL, name TEXT NOT NULL, qty INTEGER NOT NULL CHECK (qty >= 0))",
    "ALTER TABLE items ADD COLUMN price_cents INTEGER NOT NULL DEFAULT 0",
    "CREATE TABLE moves (id INTEGER PRIMARY KEY, item_id INTEGER REFERENCES items(id), delta INTEGER NOT NULL, note TEXT)",
    "CREATE INDEX idx_moves_item ON moves(item_id)",
]


def migrate(db):
    ver = db.execute("PRAGMA user_version").fetchone()[0]
    applied = []
    for i in range(ver, len(MIGRATIONS)):
        with db:
            db.execute(MIGRATIONS[i])
            db.execute("PRAGMA user_version = %d" % (i + 1))
        applied.append(i + 1)
    return applied


def move(db, sku, delta, note=""):
    with db:                                     # one transaction; rolls back on error
        row = db.execute("SELECT id, qty FROM items WHERE sku=?", (sku,)).fetchone()
        if row is None:
            raise KeyError(sku)
        db.execute("UPDATE items SET qty = qty + ? WHERE id = ?", (delta, row[0]))
        db.execute("INSERT INTO moves(item_id, delta, note) VALUES (?,?,?)", (row[0], delta, note))


CSV_IN = """sku,name,qty,price
A-100,Widget,50,2.50
A-200,Gadget,10,19.99
B-300,"Thing, large",5,100.00
C-400,Doohickey,0,0.75
"""

tmp = tempfile.mkdtemp()
path = os.path.join(tmp, "inv.db")
db = sqlite3.connect(path)
db.row_factory = sqlite3.Row
print("migrations applied:", migrate(db))
print("again:", migrate(db))

rows = list(csv.DictReader(io.StringIO(CSV_IN)))
with db:
    db.executemany("INSERT INTO items(sku, name, qty, price_cents) VALUES (:sku, :name, :qty, :cents)",
                   [dict(r, cents=int(round(float(r["price"]) * 100))) for r in rows])
print("items:", db.execute("SELECT COUNT(*) FROM items").fetchone()[0])

move(db, "A-100", -20, "sold")
move(db, "A-200", +5, "restock")
try:
    move(db, "C-400", -1, "oversell")           # CHECK constraint -> IntegrityError, rolled back
except sqlite3.IntegrityError as e:
    print("rejected:", type(e).__name__)
try:
    move(db, "ZZZ", 1)
except KeyError as e:
    print("unknown sku:", e)
try:
    db.execute("INSERT INTO items(sku, name, qty) VALUES ('A-100','dup',1)")
except sqlite3.IntegrityError as e:
    print("duplicate:", "UNIQUE" in str(e))
print("moves logged:", db.execute("SELECT COUNT(*) FROM moves").fetchone()[0])

db.rollback()   # the failed INSERT opened an implicit transaction (legacy isolation)
db.execute("BEGIN")
db.execute("UPDATE items SET qty = 0")
print("inside txn total:", db.execute("SELECT SUM(qty) FROM items").fetchone()[0])
db.rollback()
print("after rollback total:", db.execute("SELECT SUM(qty) FROM items").fetchone()[0])

# user function + aggregate + window function
db.create_function("money", 1, lambda c: "$%d.%02d" % divmod(c, 100))


class Total:
    def __init__(self):
        self.t = 0

    def step(self, qty, cents):
        self.t += qty * cents

    def finalize(self):
        return self.t


db.create_aggregate("stock_value", 2, Total)
print("stock value:", db.execute("SELECT money(stock_value(qty, price_cents)) FROM items").fetchone()[0])
for r in db.execute("SELECT sku, name, qty, money(price_cents) AS price, "
                    "SUM(qty) OVER (ORDER BY sku) AS running FROM items ORDER BY sku"):
    print(" ", r["sku"], r["name"], r["qty"], r["price"], r["running"])

# export: CSV with the csv module, quoting where needed
buf = io.StringIO()
w = csv.writer(buf, lineterminator="\n")
w.writerow(["sku", "name", "qty", "value"])
for r in db.execute("SELECT sku, name, qty, qty*price_cents/100.0 AS v FROM items WHERE qty > 0 ORDER BY v DESC"):
    w.writerow([r["sku"], r["name"], r["qty"], "%.2f" % r["v"]])
print(buf.getvalue(), end="")

# round trip: re-import the export into a second db and compare
db2 = sqlite3.connect(":memory:")
db2.execute("CREATE TABLE e (sku TEXT, name TEXT, qty INT, value REAL)")
db2.executemany("INSERT INTO e VALUES (?,?,?,?)", list(csv.reader(io.StringIO(buf.getvalue())))[1:])
print("reimported:", db2.execute("SELECT COUNT(*), ROUND(SUM(value),2) FROM e").fetchone())

# persistence: close, reopen, check data and version
db.close()
db = sqlite3.connect(path)
print("reopened version:", db.execute("PRAGMA user_version").fetchone()[0],
      "qty A-100:", db.execute("SELECT qty FROM items WHERE sku='A-100'").fetchone()[0])
print("integrity:", db.execute("PRAGMA integrity_check").fetchone()[0])
db.close()
os.remove(path)
os.rmdir(tmp)
print("OK")
