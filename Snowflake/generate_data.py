"""Generate the class dataset: a made-up Pakistani online store.

    python generate_data.py

Writes ./data (about 1M order lines). Fixed seed, so every run produces the same files.
All names, emails and phone numbers are synthetic.

data/batch_1/  the history: 2024
  customers/customers.csv            50,000 customers
  products/products.csv                 300 products
  orders/orders_2024_01..12.csv.gz   ~1,000,000 order lines, one file per month
  payments/payments_2024.json.gz      one JSON payment per order

data/batch_2/  "next month's delivery", messy on purpose
  customers/customers_update.csv     1,000 changed customers + 2 broken rows
  orders/orders_2025_01.csv.gz       January 2025 + 500 re-sent Dec lines + 3 broken rows
  payments/payments_2025_01.json.gz
"""
import csv, gzip, io, json, os, random
from datetime import date, datetime, timedelta

random.seed(2024)
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data")

FIRST = ["Ali", "Ahmed", "Hassan", "Usman", "Bilal", "Hamza", "Zain", "Omar", "Fahad", "Saad",
         "Ayesha", "Fatima", "Zainab", "Maryam", "Hira", "Sana", "Iqra", "Noor", "Amna", "Mahnoor",
         "Abdullah", "Ibrahim", "Danish", "Asad", "Kashif", "Sara", "Rabia", "Mehwish", "Anum", "Khadija"]
LAST = ["Khan", "Ahmed", "Ali", "Hussain", "Shah", "Malik", "Qureshi", "Siddiqui", "Butt", "Chaudhry",
        "Sheikh", "Mirza", "Raza", "Iqbal", "Javed", "Akhtar", "Baig", "Abbasi", "Rana", "Zaidi"]
CITIES = [("Karachi", 30), ("Lahore", 25), ("Islamabad", 10), ("Rawalpindi", 8), ("Faisalabad", 8),
          ("Multan", 5), ("Peshawar", 5), ("Hyderabad", 4), ("Quetta", 3), ("Sialkot", 2)]
SEGMENTS = [("REGULAR", 80), ("PREMIUM", 15), ("WHOLESALE", 5)]
CATALOG = {
    "Electronics": (["Wireless Earbuds", "Power Bank", "Smart Watch", "Bluetooth Speaker", "USB-C Charger", "LED Monitor", "Keyboard", "Mouse"], 1500, 45000),
    "Fashion": (["Lawn Suit", "Kurta", "Sneakers", "Chappal", "Shawl", "Handbag", "Jeans", "Polo Shirt"], 800, 12000),
    "Home": (["Non-stick Pan", "Bedsheet Set", "Table Lamp", "Wall Clock", "Pressure Cooker", "Cushion Cover"], 600, 15000),
    "Grocery": (["Basmati Rice 5kg", "Cooking Oil 3L", "Green Tea", "Honey 500g", "Dates 1kg", "Spice Box"], 250, 4000),
    "Beauty": (["Face Wash", "Perfume", "Hair Oil", "Sunblock", "Lipstick", "Moisturiser"], 300, 9000),
    "Books": (["Urdu Novel", "Python Handbook", "SQL Basics", "Cookbook", "Kids Storybook", "Islamic History"], 400, 3500),
}
BRANDS = ["Ravi", "Bahar", "Noor", "Sitara", "Indus", "Rawal", "Chenab", "Margalla", "Kohinoor", "Saba"]
PAYMENTS = [("COD", 45), ("JazzCash", 20), ("Easypaisa", 15), ("Card", 20)]
CARD_BRANDS = ["Visa", "Mastercard", "UnionPay"]


def pick(weighted):
    return random.choices([v for v, _ in weighted], [w for _, w in weighted])[0]


def write_csv(path, header, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    opener = (lambda p: gzip.open(p, "wt", newline="", encoding="utf-8")) if path.endswith(".gz") \
        else (lambda p: open(p, "w", newline="", encoding="utf-8"))
    with opener(path) as f:
        w = csv.writer(f)
        w.writerow(header)
        w.writerows(rows)
    return len(rows)


def write_ndjson(path, docs):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with gzip.open(path, "wt", encoding="utf-8") as f:
        for d in docs:
            f.write(json.dumps(d) + "\n")
    return len(docs)


# ---------- customers ----------
customers = []
for cid in range(1, 50_001):
    fn, ln = random.choice(FIRST), random.choice(LAST)
    customers.append([cid, f"{fn} {ln}", f"{fn.lower()}.{ln.lower()}{cid}@example.com",
                      f"03{random.randint(0, 4)}{random.randint(0, 9)}-{random.randint(1000000, 9999999)}",
                      pick(CITIES), (date(2020, 1, 1) + timedelta(days=random.randint(0, 1825))).isoformat(),
                      pick(SEGMENTS)])
C_HEAD = ["customer_id", "full_name", "email", "phone", "city", "signup_date", "segment"]

# ---------- products ----------
products, pid = [], 1
for cat, (items, lo, hi) in CATALOG.items():
    for _ in range(50):                      # 6 categories x 50 = 300 products
        item = random.choice(items)
        products.append([pid, f"{random.choice(BRANDS)} {item} {random.choice(['Classic', 'Pro', 'Lite', 'Plus', 'Max'])}",
                         cat, round(random.uniform(lo, hi), -1)])
        pid += 1
P_HEAD = ["product_id", "product_name", "category", "unit_price"]
price = {p[0]: p[3] for p in products}

# ---------- orders + payments ----------
O_HEAD = ["order_id", "line_number", "order_ts", "customer_id", "product_id", "quantity",
          "unit_price", "discount_pct", "order_status", "channel"]


def make_orders(start_order_id, day_from, day_to, n_orders):
    lines, pays = [], []
    days = (day_to - day_from).days + 1
    for i in range(n_orders):
        oid = start_order_id + i
        ts = datetime.combine(day_from + timedelta(days=random.randrange(days)), datetime.min.time()) \
            + timedelta(seconds=random.randrange(86400))
        cust = random.randint(1, 50_000)
        status = random.choices(["DELIVERED", "SHIPPED", "CANCELLED", "RETURNED"], [80, 10, 6, 4])[0]
        channel = random.choice(["web", "app", "app"])
        total = 0.0
        for ln in range(1, random.choices([1, 2, 3, 4, 5], [30, 30, 20, 12, 8])[0] + 1):
            prod = random.randint(1, 300)
            qty = random.choices([1, 2, 3, 5, 10], [60, 22, 10, 5, 3])[0]
            disc = random.choice([0, 0, 0, 0.05, 0.10, 0.15, 0.20])
            lines.append([oid, ln, ts.strftime("%Y-%m-%d %H:%M:%S"), cust, prod, qty, price[prod], disc, status, channel])
            total += qty * price[prod] * (1 - disc)
        method = pick(PAYMENTS)
        pay = {"payment_id": f"PAY-{oid}", "order_id": oid, "method": method, "amount": round(total, 2),
               "currency": "PKR", "status": "FAILED" if status == "CANCELLED" else "PAID"}
        if method == "Card":
            pay["card"] = {"brand": random.choice(CARD_BRANDS), "last4": f"{random.randint(0, 9999):04d}"}
        if method in ("JazzCash", "Easypaisa"):
            pay["wallet"] = {"provider": method, "msisdn_last4": f"{random.randint(0, 9999):04d}"}
        pays.append(pay)
    return lines, pays


b1 = os.path.join(OUT, "batch_1")
b2 = os.path.join(OUT, "batch_2")
stats = {}
stats["customers.csv"] = write_csv(os.path.join(b1, "customers", "customers.csv"), C_HEAD, customers)
stats["products.csv"] = write_csv(os.path.join(b1, "products", "products.csv"), P_HEAD, products)

all_pays, order_id, total_lines, dec_lines = [], 100001, 0, []
for m in range(1, 13):
    first = date(2024, m, 1)
    last = (date(2024, m + 1, 1) if m < 12 else date(2025, 1, 1)) - timedelta(days=1)
    lines, pays = make_orders(order_id, first, last, 35_100)
    order_id += 35_100
    total_lines += write_csv(os.path.join(b1, "orders", f"orders_2024_{m:02d}.csv.gz"), O_HEAD, lines)
    all_pays += pays
    if m == 12:
        dec_lines = lines
stats["orders 2024 lines"] = total_lines
stats["orders 2024"] = order_id - 100001
stats["payments_2024"] = write_ndjson(os.path.join(b1, "payments", "payments_2024.json.gz"), all_pays)

# ---------- batch 2: messy on purpose ----------
upd = []
for c in random.sample(customers, 1000):
    c = list(c)
    c[4] = random.choice(["  karachi", "LAHORE ", "islamabad", "Multan"])   # moved city, messy text
    c[6] = random.choice(["premium", " PREMIUM", "Premium"])                 # upgraded, messy case
    upd.append(c)
upd.append(["ABC", "Broken Row", "broken@example.com", "0300-0000000", "Karachi", "2024-05-01", "REGULAR"])
upd.append([50001, "Bad Date", "bad.date@example.com", "0300-1111111", "Lahore", "31/02/2024", "REGULAR"])
stats["customers_update.csv"] = write_csv(os.path.join(b2, "customers", "customers_update.csv"), C_HEAD, upd)

jan_lines, jan_pays = make_orders(order_id, date(2025, 1, 1), date(2025, 1, 31), 35_100)
resent = []
for l in random.sample(dec_lines, 500):                                      # re-sent with a new status
    l = list(l); l[8] = "RETURNED"; resent.append(l)
broken = [
    [999999901, 1, "2025-01-15 10:00:00", 123, 45, "two", 1500, 0, "DELIVERED", "web"],
    [999999902, 1, "2025-01-15 11:00:00", 456, 78, 1, "", 0, "DELIVERED", "app"],
    [999999903, 1, "yesterday", 789, 12, 1, 999, 0, "DELIVERED", "web"],
]
stats["orders_2025_01 lines"] = write_csv(os.path.join(b2, "orders", "orders_2025_01.csv.gz"), O_HEAD, jan_lines + resent + broken)
stats["  of which new Jan lines"] = len(jan_lines)
stats["payments_2025_01"] = write_ndjson(os.path.join(b2, "payments", "payments_2025_01.json.gz"), jan_pays)

for k, v in stats.items():
    print(f"{k:28s} {v:>10,}")
