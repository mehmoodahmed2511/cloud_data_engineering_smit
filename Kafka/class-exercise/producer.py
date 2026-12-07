"""Pretend to be ThreadLine's 40 tills: send live order events to the `orders` topic.

    python producer.py          # 2 orders a second
    python producer.py 20       # 20 orders a second
"""
import json
import random
import sys
import time
import uuid
from datetime import datetime, timezone

from kafka import KafkaProducer

# Same stores as the dbt project: store 1 is the website, cities repeat so Karachi and Lahore are busier.
CITIES = ["Karachi", "Karachi", "Karachi", "Lahore", "Lahore", "Lahore", "Islamabad", "Islamabad",
          "Rawalpindi", "Faisalabad", "Multan", "Peshawar", "Quetta", "Hyderabad", "Sialkot", "Gujranwala"]


def city_of(store_id):
    return "Online" if store_id == 1 else CITIES[store_id % 16]


def make_order():
    store_id = random.randint(1, 40)
    items = random.randint(1, 5)
    return {
        "order_id": str(uuid.uuid4())[:8],
        "store_id": store_id,
        "city": city_of(store_id),
        "customer_id": random.randint(1, 500_000),
        "items": items,
        "amount_pkr": items * random.choice([1490, 2490, 3290, 4990, 7990]),
        "payment": "COD" if store_id == 1 and random.random() < 0.6 else random.choice(["CARD", "CASH"]),
        "ordered_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    }


def main():
    per_second = float(sys.argv[1]) if len(sys.argv) > 1 else 2
    producer = KafkaProducer(
        bootstrap_servers="localhost:9092",
        key_serializer=lambda k: str(k).encode(),
        value_serializer=lambda v: json.dumps(v).encode(),
        acks="all",  # wait until the broker has stored it
    )
    print(f"Sending {per_second:g} orders/second to topic 'orders'. Ctrl+C to stop.")
    try:
        while True:
            order = make_order()
            # The key decides the partition: every order from one store lands in the same
            # partition, so a store's orders are always read in the order they happened.
            meta = producer.send("orders", key=order["store_id"], value=order).get(timeout=10)
            print(f"store {order['store_id']:>2} {order['city']:<11} PKR {order['amount_pkr']:>6}"
                  f"  ->  partition {meta.partition} offset {meta.offset}")
            time.sleep(1 / per_second)
    except KeyboardInterrupt:
        pass
    finally:
        producer.flush()
        producer.close()


if __name__ == "__main__":
    main()
