"""Live revenue per city. Consumer group `dashboard`.

Open this in 2, 3, 4 terminals at once and watch Kafka split the partitions between them.
"""
import json
from collections import Counter

from kafka import KafkaConsumer

consumer = KafkaConsumer(
    "orders",
    bootstrap_servers="localhost:9092",
    group_id="dashboard",
    auto_offset_reset="earliest",  # only used the very first time this group connects
    value_deserializer=lambda b: json.loads(b),
)

revenue = Counter()
seen = 0
mine = None
print("Waiting for orders. Ctrl+C to stop.")
try:
    for msg in consumer:
        parts = sorted(tp.partition for tp in consumer.assignment())
        if parts != mine:
            mine = parts
            print(f"\n*** this consumer now owns partitions {mine} ***\n")
        revenue[msg.value["city"]] += msg.value["amount_pkr"]
        seen += 1
        if seen % 10 == 0:
            top = "  ".join(f"{c} {v:,}" for c, v in revenue.most_common(4))
            print(f"[{seen} orders, last p{msg.partition}@{msg.offset}]  {top}")
except KeyboardInterrupt:
    pass
finally:
    consumer.close()  # commits offsets and leaves the group cleanly
