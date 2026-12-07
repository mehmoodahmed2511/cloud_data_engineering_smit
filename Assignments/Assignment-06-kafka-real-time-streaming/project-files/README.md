# Class exercise: ThreadLine goes live

In the dbt class, ThreadLine (our made-up clothing retailer, 40 stores) loaded yesterday's orders
into Snowflake once a night. Today the tills send every order **the moment it happens**, and three
different teams read the same stream for three different jobs:

```
 producer.py  ──►  topic "orders" (3 partitions)  ──►  dashboard.py        group "dashboard"
 (40 tills)                                       ──►  archive.py          group "archive"   → CSV files
                                                  ──►  your alert script   group "alerts"
```

Allow about 60 minutes. Work in pairs if you like.

## 0. What you need

- Docker Desktop, running
- Python 3.10 or newer

```bash
cd kafka/class-exercise
python -m venv .venv
.venv\Scripts\activate          # macOS/Linux: source .venv/bin/activate
pip install -r requirements.txt
```

### Why Docker, and not Kafka installed on Windows?

Kafka is built for Linux, and every real cluster runs on Linux. Docker Desktop runs our Kafka inside a
small Linux machine, so you stay on Windows and Kafka gets the system it expects. Kafka does ship
Windows `.bat` scripts, but we tested them and they are not good enough for class: they break if
Kafka is in a long folder path, they rely on `wmic` (which Windows 11 no longer has), and
**deleting a topic crashes the broker** because Windows locks files that Kafka needs to rename.

The commands below are for **PowerShell**. In Git Bash, run `export MSYS_NO_PATHCONV=1` first,
or Git Bash rewrites `/opt/kafka/...` into a Windows path and `docker exec` fails.

## 1. Start Kafka (5 min)

```bash
docker compose up -d
docker ps                       # kafka and kafka-ui should both be "Up"
```

Open the UI at <http://localhost:8085>. One cluster called `threadline`, no topics yet.

## 2. Create a topic and talk to it by hand (10 min)

```bash
docker exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --create --topic hello --partitions 1 --replication-factor 1
docker exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --list
```

Open **two terminals**.

Terminal A (consumer):
```bash
docker exec -it kafka /opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server localhost:9092 --topic hello --from-beginning
```

Terminal B (producer). Type a few lines and press Enter after each:
```bash
docker exec -it kafka /opt/kafka/bin/kafka-console-producer.sh --bootstrap-server localhost:9092 --topic hello
```

Each line appears in terminal A straight away. Stop both with Ctrl+C, then start the consumer again.

**Question 1:** your messages are all still there. Kafka did not delete them after they were read.
Why is that different from a normal queue, and why is it useful?

## 3. Start the tills (5 min)

Now the real topic, with **3 partitions** so three consumers can share the work later:

```bash
docker exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --create --topic orders --partitions 3 --replication-factor 1
docker exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --describe --topic orders
python producer.py              # 2 orders a second. Leave it running.
```

Every line shows which **partition** and **offset** the order landed in.

**Question 2:** find two orders from the same store. Are they always in the same partition? Why?
(Hint: read the comment above `producer.send` in `producer.py`.)

## 4. One dashboard, then four (15 min)

New terminal (activate the venv in every new terminal):
```bash
python dashboard.py
```

It says it owns partitions `[0, 1, 2]`, all of them. Now open a **second** `dashboard.py`, then a **third**.
Watch the `*** this consumer now owns ... ***` lines in every window.

Fill in this table:

| Dashboards running | Partitions each one owns |
|---|---|
| 1 | |
| 2 | |
| 3 | |
| 4 | |

**Question 3:** what does the 4th dashboard do, and why? What does that tell you about how many
partitions a topic needs?

Close all dashboards except one.

## 5. A second team reads the same stream (10 min)

```bash
python archive.py
```

It writes a new CSV file into `archive/` every minute. Open one: it is the same kind of file we
loaded into Snowflake with `COPY INTO` in the warehousing class.

**Question 4:** the archive started late, so why did it still get every order from the beginning?
And why did the dashboard not lose any orders to it?

## 6. Offsets: stop, catch up, replay (10 min)

1. Stop `dashboard.py` (Ctrl+C). Leave the producer running for 30 seconds.
2. See how far behind the group is: the **LAG** column.
   ```bash
   docker exec kafka /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server localhost:9092 --describe --group dashboard
   ```
3. Start `dashboard.py` again. It carries on from where it stopped and works through the lag.
   Nothing was lost while it was down.
4. Replay all of history: stop `dashboard.py`, then:
   ```bash
   docker exec kafka /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server localhost:9092 --group dashboard --topic orders --reset-offsets --to-earliest --execute
   ```
   Start it again: it re-reads every order from offset 0.

**Question 5:** a bug in the dashboard showed the wrong revenue for a whole day. With a nightly CSV
you would have to reload the file. What do you do with Kafka?

## 7. Challenge: build your own consumer (15 min)

The fraud team wants an alert, printed on screen, for every order over **PKR 20,000**.

Write `big_order_alert.py`. Start from `dashboard.py`. You need to decide:

- the `group_id` (should it be `dashboard`? what happens if it is?)
- `auto_offset_reset`: should a brand-new alert consumer start from the beginning or from now?

Stuck? `solutions/big_order_alert.py`.

**Extra:** count orders per `payment` type for the website (store 1) only.

## Clean up

```bash
docker compose down -v           # stops Kafka and deletes every message
```

## Answers (for after class)

1. Kafka is a log, not a queue. Reading does not delete. Messages stay until the retention period
   ends (7 days by default), so any number of teams can read them, and anyone can read them again.
2. Yes. The key is `store_id`, and the same key always goes to the same partition. Kafka only
   guarantees order *within* a partition, so this keeps each store's orders in order.
3. It owns nothing and sits idle. One partition goes to at most one consumer in a group, so the
   number of partitions is the limit on how many consumers can share the work.
4. It is a different consumer group, and every group keeps its own offsets. A new group with
   `auto_offset_reset="earliest"` starts at offset 0. Groups never take messages from each other.
5. Fix the code, reset the group's offsets to the start of that day (`--to-datetime`), and let it
   re-read. The source data never had to be sent again.
