"""Stream back to batch: write every order into one CSV file per minute. Consumer group `archive`.

These files are exactly what we loaded into Snowflake with COPY INTO in earlier classes.
"""
import csv
import json
from datetime import datetime
from pathlib import Path

from kafka import KafkaConsumer

OUT = Path(__file__).parent / "archive"
OUT.mkdir(exist_ok=True)
FIELDS = ["order_id", "store_id", "city", "customer_id", "items", "amount_pkr", "payment", "ordered_at"]

consumer = KafkaConsumer(
    "orders",
    bootstrap_servers="localhost:9092",
    group_id="archive",
    auto_offset_reset="earliest",
    value_deserializer=lambda b: json.loads(b),
)

print(f"Writing orders to {OUT}. Ctrl+C to stop.")
try:
    for msg in consumer:
        path = OUT / f"orders_{datetime.now():%Y%m%d_%H%M}.csv"
        new = not path.exists()
        with path.open("a", newline="") as f:
            w = csv.DictWriter(f, fieldnames=FIELDS)
            if new:
                w.writeheader()
                print(f"started {path.name}")
            w.writerow(msg.value)
except KeyboardInterrupt:
    pass
finally:
    consumer.close()
