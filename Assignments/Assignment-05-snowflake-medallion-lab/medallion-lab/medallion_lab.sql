/* MEDALLION LAB - food delivery app. Run step by step in a Snowsight worksheet.
   Files: data/restaurants, data/orders, data/reviews (see README.md).          */

-- STEP 1 - Database, schemas, file formats, stage
USE WAREHOUSE compute_wh;
CREATE DATABASE IF NOT EXISTS food_lab;
USE DATABASE food_lab;
CREATE SCHEMA IF NOT EXISTS landing;
CREATE SCHEMA IF NOT EXISTS bronze;
CREATE SCHEMA IF NOT EXISTS silver;
CREATE SCHEMA IF NOT EXISTS gold;

CREATE OR REPLACE FILE FORMAT landing.csv_ff TYPE = CSV SKIP_HEADER = 1 NULL_IF = ('');
CREATE OR REPLACE FILE FORMAT landing.json_ff TYPE = JSON;
CREATE STAGE IF NOT EXISTS landing.files DIRECTORY = (ENABLE = TRUE);

-- >>> UPLOAD data/restaurants, data/orders, data/reviews into folders of the same name <<<
LIST @landing.files;                                              -- 3 files

-- STEP 2 - BRONZE: everything as text / VARIANT, plus the file it came from
CREATE OR REPLACE TABLE bronze.restaurants_raw (
    restaurant_id STRING, name STRING, cuisine STRING, city STRING, _file STRING);
CREATE OR REPLACE TABLE bronze.orders_raw (
    order_id STRING, order_ts STRING, restaurant_id STRING, customer_id STRING,
    amount_pkr STRING, delivery_fee STRING, status STRING,
    _file STRING, _loaded_at TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP());
CREATE OR REPLACE TABLE bronze.reviews_raw (doc VARIANT, _file STRING);

COPY INTO bronze.restaurants_raw FROM (SELECT $1, $2, $3, $4, METADATA$FILENAME
    FROM @landing.files/restaurants/) FILE_FORMAT = (FORMAT_NAME = landing.csv_ff);
COPY INTO bronze.orders_raw (order_id, order_ts, restaurant_id, customer_id, amount_pkr, delivery_fee, status, _file)
    FROM (SELECT $1, $2, $3, $4, $5, $6, $7, METADATA$FILENAME
    FROM @landing.files/orders/) FILE_FORMAT = (FORMAT_NAME = landing.csv_ff);
COPY INTO bronze.reviews_raw FROM (SELECT $1, METADATA$FILENAME
    FROM @landing.files/reviews/) FILE_FORMAT = (FORMAT_NAME = landing.json_ff);

SELECT COUNT(*) FROM bronze.orders_raw;                           -- 5,022

-- STEP 3 - SILVER: typed, cleaned, one row per order, bad rows left out
CREATE OR REPLACE TABLE silver.restaurants AS
SELECT restaurant_id::NUMBER AS restaurant_id, name, cuisine, city
FROM bronze.restaurants_raw;

CREATE OR REPLACE TABLE silver.orders AS
SELECT order_id::NUMBER              AS order_id,
       TRY_TO_TIMESTAMP(order_ts)    AS order_ts,
       restaurant_id::NUMBER         AS restaurant_id,
       customer_id::NUMBER           AS customer_id,
       TRY_TO_NUMBER(amount_pkr)     AS amount_pkr,
       TRY_TO_NUMBER(delivery_fee)   AS delivery_fee,
       UPPER(TRIM(status))           AS status            -- ' Delivered' -> 'DELIVERED'
FROM bronze.orders_raw
WHERE TRY_TO_NUMBER(amount_pkr) IS NOT NULL
  AND TRY_TO_TIMESTAMP(order_ts) IS NOT NULL
QUALIFY ROW_NUMBER() OVER (PARTITION BY order_id ORDER BY _loaded_at DESC) = 1;

CREATE OR REPLACE TABLE silver.reviews AS
SELECT doc:order_id::NUMBER AS order_id,
       doc:stars::NUMBER    AS stars,
       doc:tags             AS tags                       -- array, NULL if absent
FROM bronze.reviews_raw;

SELECT COUNT(*) FROM silver.orders;                               -- 5,000 (20 dupes, 2 broken)

-- STEP 4 - GOLD: answers for the business
CREATE OR REPLACE TABLE gold.restaurant_performance AS
SELECT r.restaurant_id, r.name, r.cuisine, r.city,
       COUNT(o.order_id)               AS delivered_orders,
       SUM(o.amount_pkr)               AS revenue_pkr,
       ROUND(AVG(v.stars), 2)          AS avg_stars
FROM silver.restaurants r
LEFT JOIN silver.orders  o ON o.restaurant_id = r.restaurant_id AND o.status = 'DELIVERED'
LEFT JOIN silver.reviews v ON v.order_id = o.order_id
GROUP BY ALL;

CREATE OR REPLACE TABLE gold.daily_orders_by_city AS
SELECT o.order_ts::DATE AS order_date, r.city,
       COUNT(*) AS orders, SUM(o.amount_pkr + o.delivery_fee) AS gross_pkr
FROM silver.orders o JOIN silver.restaurants r USING (restaurant_id)
WHERE o.status = 'DELIVERED'
GROUP BY ALL;

SELECT * FROM gold.restaurant_performance ORDER BY revenue_pkr DESC LIMIT 10;
SELECT city, SUM(gross_pkr) FROM gold.daily_orders_by_city GROUP BY city ORDER BY 2 DESC;

-- CLEAN UP:  DROP DATABASE food_lab;
