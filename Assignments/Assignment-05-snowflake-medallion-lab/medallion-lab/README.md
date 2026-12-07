# Medallion lab: food delivery app

A short in-class exercise: landing stage → bronze → silver → gold, in `medallion_lab.sql`.

| Folder | File | Rows |
|---|---|---|
| `data/restaurants` | restaurants.csv | 40 |
| `data/orders` | orders.csv | 5,022 (20 re-sent duplicates, 2 broken rows) |
| `data/reviews` | reviews.json | one JSON review per line |

Upload in Snowsight: *Database Explorer* → FOOD_LAB → LANDING → Stages → FILES → **+ Files**,
type the folder name (`restaurants`, `orders`, `reviews`) in the path box. Rebuild data: `python generate_data.py`.

**Try it yourself:** before running step 3, find the 2 broken orders and the 20 duplicates in bronze.
