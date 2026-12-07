"""Solution to the challenge: alert on any order over PKR 20,000. Its own consumer group, so it
gets every order without taking any away from the dashboard or the archive."""
import json

from kafka import KafkaConsumer

consumer = KafkaConsumer(
    "orders",
    bootstrap_servers="localhost:9092",
    group_id="alerts",
    auto_offset_reset="latest",  # an alert about last week's order is useless: start from now
    value_deserializer=lambda b: json.loads(b),
)

try:
    for msg in consumer:
        o = msg.value
        if o["amount_pkr"] > 20_000:
            print(f"BIG ORDER  {o['order_id']}  store {o['store_id']} ({o['city']})  "
                  f"PKR {o['amount_pkr']:,}  {o['payment']}")
except KeyboardInterrupt:
    pass
finally:
    consumer.close()
