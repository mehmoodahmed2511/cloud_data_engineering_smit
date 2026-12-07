/* ============================================================================
   MEDALLION PIPELINE ON SNOWFLAKE  -  class project
   Companion to Snowflake-Platform-and-Medallion.pptx

   An online store in Pakistan sends us files. We build:

     data/ files  --upload-->  @landing.source_files  (a stage)
                  --COPY---->  BRONZE  raw text / VARIANT, plus file name + load time
                  --SELECT-->  SILVER  typed, cleaned, one row per key, bad rows set aside
                  --SELECT-->  GOLD    facts, dimensions, a daily summary, a masked view

   THE DATA (in ./data, synthetic, made by generate_data.py)
     batch_1/customers/customers.csv          50,000 customers
     batch_1/products/products.csv               300 products
     batch_1/orders/orders_2024_01..12.csv.gz  1,001,209 order lines (12 files)
     batch_1/payments/payments_2024.json.gz    421,200 payments (JSON)
     batch_2/...                               "next month": new orders, changed
                                               customers, duplicates, broken rows

   HOW TO RUN
     Run one step at a time in a Snowsight worksheet. Steps 1 and 6 ask you to
     upload files: see "UPLOADING FILES" in README.md.
     Needs ACCOUNTADMIN for step 0. Step 5 (masking) needs Enterprise edition,
     which every 30-day trial is.
   ========================================================================== */


-- ============================================================================
-- STEP 0 - Admin: warehouse, budget, roles, database.            (ACCOUNTADMIN)
-- ============================================================================
USE ROLE ACCOUNTADMIN;

CREATE WAREHOUSE IF NOT EXISTS medallion_wh
  WAREHOUSE_SIZE = 'XSMALL'
  AUTO_SUSPEND = 60            -- stop billing 60s after the last query
  AUTO_RESUME = TRUE
  INITIALLY_SUSPENDED = TRUE;

-- A budget with teeth: email at 80%, stop the warehouse at 100%.
CREATE OR REPLACE RESOURCE MONITOR medallion_rm
  WITH CREDIT_QUOTA = 5
       FREQUENCY = MONTHLY
       START_TIMESTAMP = IMMEDIATELY
  TRIGGERS ON 80  PERCENT DO NOTIFY
           ON 100 PERCENT DO SUSPEND
           ON 110 PERCENT DO SUSPEND_IMMEDIATE;
ALTER WAREHOUSE medallion_wh SET RESOURCE_MONITOR = medallion_rm;

-- Two roles: engineers build everything, analysts read GOLD only.
CREATE ROLE IF NOT EXISTS medallion_analyst;
CREATE ROLE IF NOT EXISTS medallion_engineer;
GRANT ROLE medallion_analyst  TO ROLE medallion_engineer;  -- engineer can do what analyst can
GRANT ROLE medallion_engineer TO ROLE SYSADMIN;            -- custom roles roll up to SYSADMIN

CREATE DATABASE IF NOT EXISTS medallion;
GRANT OWNERSHIP ON DATABASE medallion TO ROLE medallion_engineer COPY CURRENT GRANTS;

GRANT USAGE ON WAREHOUSE medallion_wh TO ROLE medallion_engineer;
GRANT USAGE ON WAREHOUSE medallion_wh TO ROLE medallion_analyst;
GRANT APPLY MASKING POLICY ON ACCOUNT TO ROLE medallion_engineer;

SET me = CURRENT_USER();
GRANT ROLE medallion_engineer TO USER IDENTIFIER($me);
GRANT ROLE medallion_analyst  TO USER IDENTIFIER($me);


-- ============================================================================
-- STEP 1 - The landing zone: schemas, file formats, a stage. Then upload files.
-- ============================================================================
USE ROLE medallion_engineer;
USE WAREHOUSE medallion_wh;
USE DATABASE medallion;

CREATE SCHEMA IF NOT EXISTS landing;   -- stages and file formats
CREATE SCHEMA IF NOT EXISTS bronze;
CREATE SCHEMA IF NOT EXISTS silver;
CREATE SCHEMA IF NOT EXISTS gold;

-- A file format says HOW to read a file.
CREATE OR REPLACE FILE FORMAT landing.csv_ff
  TYPE = CSV
  SKIP_HEADER = 1                       -- first line is column names
  FIELD_OPTIONALLY_ENCLOSED_BY = '"'
  NULL_IF = ('', 'NULL');               -- empty field = NULL
  -- COMPRESSION defaults to AUTO: .csv and .csv.gz both just work

CREATE OR REPLACE FILE FORMAT landing.json_ff
  TYPE = JSON;                          -- one JSON document per line

-- A named internal stage: a folder of files that lives inside Snowflake.
-- DIRECTORY lets you browse the files in Snowsight.
CREATE STAGE IF NOT EXISTS landing.source_files
  DIRECTORY = (ENABLE = TRUE)
  COMMENT = 'Files from the store land here';

-- >>> NOW UPLOAD data/batch_1 (see README.md, "Uploading files") <<<
--     data/batch_1/customers/*  ->  @landing.source_files/customers/
--     data/batch_1/products/*   ->  @landing.source_files/products/
--     data/batch_1/orders/*     ->  @landing.source_files/orders/
--     data/batch_1/payments/*   ->  @landing.source_files/payments/

-- What landed? 15 files.
LIST @landing.source_files;
ALTER STAGE landing.source_files REFRESH;   -- updates the stage's file browser in Snowsight

-- Look INSIDE a file before loading it. $1, $2... are the columns.
SELECT $1, $2, $3, $5, $6, $7
FROM @landing.source_files/orders/orders_2024_01.csv.gz (FILE_FORMAT => 'landing.csv_ff')
LIMIT 5;

-- JSON: $1 is the whole document. Nested fields with : and .
SELECT $1, $1:method::STRING AS method, $1:card.brand::STRING AS card_brand
FROM @landing.source_files/payments/ (FILE_FORMAT => 'landing.json_ff')
LIMIT 5;

-- How big is it? Count rows in the staged files without loading them.
SELECT COUNT(*) AS order_lines_in_files
FROM @landing.source_files/orders/ (FILE_FORMAT => 'landing.csv_ff');   -- 1,001,209


-- ============================================================================
-- STEP 2 - BRONZE: load the files exactly as they are.
-- Rules: every column as text (or VARIANT for JSON), add where it came from,
-- append only, never edit. Text never fails to load, so the load never breaks.
-- ============================================================================
CREATE OR REPLACE TABLE bronze.customers_raw (
    customer_id STRING, full_name STRING, email STRING, phone STRING,
    city STRING, signup_date STRING, segment STRING,
    _file_name STRING, _file_row NUMBER,
    _loaded_at TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);

CREATE OR REPLACE TABLE bronze.products_raw (
    product_id STRING, product_name STRING, category STRING, unit_price STRING,
    _file_name STRING, _file_row NUMBER,
    _loaded_at TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);

CREATE OR REPLACE TABLE bronze.orders_raw (
    order_id STRING, line_number STRING, order_ts STRING, customer_id STRING,
    product_id STRING, quantity STRING, unit_price STRING, discount_pct STRING,
    order_status STRING, channel STRING,
    _file_name STRING, _file_row NUMBER,
    _loaded_at TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);

CREATE OR REPLACE TABLE bronze.payments_raw (
    doc VARIANT,
    _file_name STRING, _file_row NUMBER,
    _loaded_at TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);

COPY INTO bronze.customers_raw
    (customer_id, full_name, email, phone, city, signup_date, segment, _file_name, _file_row)
FROM (
    SELECT $1, $2, $3, $4, $5, $6, $7, METADATA$FILENAME, METADATA$FILE_ROW_NUMBER
    FROM @landing.source_files/customers/
)
FILE_FORMAT = (FORMAT_NAME = landing.csv_ff);

COPY INTO bronze.products_raw
    (product_id, product_name, category, unit_price, _file_name, _file_row)
FROM (
    SELECT $1, $2, $3, $4, METADATA$FILENAME, METADATA$FILE_ROW_NUMBER
    FROM @landing.source_files/products/
)
FILE_FORMAT = (FORMAT_NAME = landing.csv_ff);

-- 12 files, ~1M rows. Snowflake loads the files in parallel.
COPY INTO bronze.orders_raw
    (order_id, line_number, order_ts, customer_id, product_id, quantity,
     unit_price, discount_pct, order_status, channel, _file_name, _file_row)
FROM (
    SELECT $1, $2, $3, $4, $5, $6, $7, $8, $9, $10,
           METADATA$FILENAME, METADATA$FILE_ROW_NUMBER
    FROM @landing.source_files/orders/
)
FILE_FORMAT = (FORMAT_NAME = landing.csv_ff);

COPY INTO bronze.payments_raw (doc, _file_name, _file_row)
FROM (
    SELECT $1, METADATA$FILENAME, METADATA$FILE_ROW_NUMBER
    FROM @landing.source_files/payments/
)
FILE_FORMAT = (FORMAT_NAME = landing.json_ff);

-- Run the orders COPY again. Result: "Copy executed with 0 files processed."
-- Each table remembers which files it has loaded (for 64 days): no double loads.
COPY INTO bronze.orders_raw
    (order_id, line_number, order_ts, customer_id, product_id, quantity,
     unit_price, discount_pct, order_status, channel, _file_name, _file_row)
FROM (
    SELECT $1, $2, $3, $4, $5, $6, $7, $8, $9, $10,
           METADATA$FILENAME, METADATA$FILE_ROW_NUMBER
    FROM @landing.source_files/orders/
)
FILE_FORMAT = (FORMAT_NAME = landing.csv_ff);

SELECT 'customers' AS t, COUNT(*) AS n FROM bronze.customers_raw     --    50,000
UNION ALL SELECT 'products', COUNT(*) FROM bronze.products_raw       --       300
UNION ALL SELECT 'orders',   COUNT(*) FROM bronze.orders_raw         -- 1,001,209
UNION ALL SELECT 'payments', COUNT(*) FROM bronze.payments_raw;      --   421,200


-- ============================================================================
-- STEP 3 - SILVER: typed, cleaned, one row per key. Built as DYNAMIC TABLES:
-- you write the SELECT, Snowflake keeps the result up to date.
--   TRY_TO_xxx   -> NULL instead of an error when a value is bad
--   WHERE ...    -> rows that cannot be fixed are left out (see the *_rejected views)
--   QUALIFY ...  -> if a record arrives twice, the latest one wins
-- TARGET_LAG = 'DOWNSTREAM': refresh when a gold table needs me.
-- ============================================================================
CREATE OR REPLACE DYNAMIC TABLE silver.customers
  TARGET_LAG = 'DOWNSTREAM'
  WAREHOUSE = medallion_wh
AS
SELECT
    TRY_TO_NUMBER(customer_id)   AS customer_id,
    TRIM(full_name)              AS full_name,
    LOWER(TRIM(email))           AS email,
    TRIM(phone)                  AS phone,
    INITCAP(TRIM(city))          AS city,          -- '  karachi' -> 'Karachi'
    TRY_TO_DATE(signup_date)     AS signup_date,
    UPPER(TRIM(segment))         AS segment,       -- ' Premium' -> 'PREMIUM'
    _file_name                   AS source_file,
    _loaded_at
FROM bronze.customers_raw
WHERE TRY_TO_NUMBER(customer_id) IS NOT NULL
  AND TRY_TO_DATE(signup_date) IS NOT NULL
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY TRY_TO_NUMBER(customer_id)
    ORDER BY _loaded_at DESC, _file_name DESC, _file_row DESC) = 1;

CREATE OR REPLACE DYNAMIC TABLE silver.products
  TARGET_LAG = 'DOWNSTREAM'
  WAREHOUSE = medallion_wh
AS
SELECT
    TRY_TO_NUMBER(product_id)          AS product_id,
    TRIM(product_name)                 AS product_name,
    TRIM(category)                     AS category,
    TRY_TO_NUMBER(unit_price, 12, 2)   AS list_price
FROM bronze.products_raw
WHERE TRY_TO_NUMBER(product_id) IS NOT NULL
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY TRY_TO_NUMBER(product_id)
    ORDER BY _loaded_at DESC, _file_name DESC) = 1;

CREATE OR REPLACE DYNAMIC TABLE silver.order_lines
  TARGET_LAG = 'DOWNSTREAM'
  WAREHOUSE = medallion_wh
AS
SELECT
    TRY_TO_NUMBER(order_id)              AS order_id,
    TRY_TO_NUMBER(line_number)           AS line_number,
    TRY_TO_TIMESTAMP(order_ts)           AS order_ts,
    TRY_TO_NUMBER(customer_id)           AS customer_id,
    TRY_TO_NUMBER(product_id)            AS product_id,
    TRY_TO_NUMBER(quantity)              AS quantity,
    TRY_TO_NUMBER(unit_price, 12, 2)     AS unit_price,
    TRY_TO_NUMBER(discount_pct, 5, 2)    AS discount_pct,
    UPPER(TRIM(order_status))            AS order_status,
    LOWER(TRIM(channel))                 AS channel,
    _file_name                           AS source_file,
    _loaded_at
FROM bronze.orders_raw
WHERE TRY_TO_NUMBER(quantity) IS NOT NULL
  AND TRY_TO_NUMBER(unit_price, 12, 2) IS NOT NULL
  AND TRY_TO_TIMESTAMP(order_ts) IS NOT NULL
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY TRY_TO_NUMBER(order_id), TRY_TO_NUMBER(line_number)
    ORDER BY _loaded_at DESC, _file_name DESC) = 1;

-- JSON in, columns out. card and wallet only exist for some payments: NULL otherwise.
CREATE OR REPLACE DYNAMIC TABLE silver.payments
  TARGET_LAG = 'DOWNSTREAM'
  WAREHOUSE = medallion_wh
AS
SELECT
    doc:payment_id::STRING        AS payment_id,
    doc:order_id::NUMBER          AS order_id,
    doc:method::STRING            AS method,
    doc:amount::NUMBER(12,2)      AS amount,
    doc:status::STRING            AS status,
    doc:card.brand::STRING        AS card_brand,
    doc:wallet.provider::STRING   AS wallet_provider
FROM bronze.payments_raw
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY doc:payment_id::STRING
    ORDER BY _loaded_at DESC) = 1;

-- Nothing is silently dropped: every refused row, with the reason.
CREATE OR REPLACE VIEW silver.customers_rejected AS
SELECT *,
       CASE WHEN TRY_TO_NUMBER(customer_id) IS NULL THEN 'customer_id is not a number'
            ELSE 'signup_date is not a valid date' END AS reject_reason
FROM bronze.customers_raw
WHERE TRY_TO_NUMBER(customer_id) IS NULL
   OR TRY_TO_DATE(signup_date) IS NULL;

CREATE OR REPLACE VIEW silver.order_lines_rejected AS
SELECT *,
       CASE WHEN TRY_TO_NUMBER(quantity) IS NULL THEN 'quantity is not a number'
            WHEN TRY_TO_NUMBER(unit_price, 12, 2) IS NULL THEN 'unit_price is missing'
            ELSE 'order_ts is not a timestamp' END AS reject_reason
FROM bronze.orders_raw
WHERE TRY_TO_NUMBER(quantity) IS NULL
   OR TRY_TO_NUMBER(unit_price, 12, 2) IS NULL
   OR TRY_TO_TIMESTAMP(order_ts) IS NULL;


-- ============================================================================
-- STEP 4 - GOLD: shaped for the business. A star schema plus two summaries.
-- TARGET_LAG = '1 hour': never more than an hour behind bronze.
-- ============================================================================
CREATE OR REPLACE DYNAMIC TABLE gold.dim_customer
  TARGET_LAG = '1 hour'
  WAREHOUSE = medallion_wh
AS
SELECT customer_id, full_name, city, segment, signup_date
FROM silver.customers;

CREATE OR REPLACE DYNAMIC TABLE gold.dim_product
  TARGET_LAG = '1 hour'
  WAREHOUSE = medallion_wh
AS
SELECT product_id, product_name, category, list_price
FROM silver.products;

CREATE OR REPLACE DYNAMIC TABLE gold.fct_sales
  TARGET_LAG = '1 hour'
  WAREHOUSE = medallion_wh
AS
SELECT
    order_id,
    line_number,
    order_ts::DATE                                         AS order_date,
    customer_id,
    product_id,
    quantity,
    unit_price,
    discount_pct,
    ROUND(quantity * unit_price * (1 - discount_pct), 2)   AS net_amount,
    order_status,
    channel
FROM silver.order_lines;

CREATE OR REPLACE DYNAMIC TABLE gold.daily_sales_by_city
  TARGET_LAG = '1 hour'
  WAREHOUSE = medallion_wh
AS
SELECT
    f.order_date,
    c.city,
    p.category,
    COUNT(DISTINCT f.order_id)  AS orders,
    SUM(f.quantity)             AS units,
    SUM(f.net_amount)           AS net_revenue
FROM gold.fct_sales f
JOIN gold.dim_customer c ON f.customer_id = c.customer_id
JOIN gold.dim_product  p ON f.product_id  = p.product_id
WHERE f.order_status IN ('DELIVERED', 'SHIPPED')
GROUP BY f.order_date, c.city, p.category;

CREATE OR REPLACE DYNAMIC TABLE gold.payment_mix
  TARGET_LAG = '1 hour'
  WAREHOUSE = medallion_wh
AS
SELECT method, status, COUNT(*) AS payments, SUM(amount) AS amount
FROM silver.payments
GROUP BY method, status;

-- The graph Snowflake now maintains for you (also: open a dynamic table -> Graph tab)
SHOW DYNAMIC TABLES IN DATABASE medallion;

-- Business questions, answered from gold:
SELECT city, SUM(net_revenue) AS revenue_pkr
FROM gold.daily_sales_by_city
GROUP BY city ORDER BY revenue_pkr DESC;

SELECT category, DATE_TRUNC('month', order_date) AS month, SUM(net_revenue) AS revenue_pkr
FROM gold.daily_sales_by_city
GROUP BY 1, 2 ORDER BY 2, 3 DESC;

SELECT * FROM gold.payment_mix ORDER BY payments DESC;


-- ============================================================================
-- STEP 5 - Security: analysts see GOLD only, and never a real email or phone.
-- ============================================================================
CREATE OR REPLACE MASKING POLICY gold.mask_pii AS (val STRING) RETURNS STRING ->
    CASE WHEN IS_ROLE_IN_SESSION('MEDALLION_ENGINEER') THEN val
         ELSE '*** masked ***'
    END;

-- Contact details get their own secure view, with the policy on the columns.
CREATE OR REPLACE SECURE VIEW gold.customer_contacts AS
SELECT customer_id, full_name, email, phone
FROM silver.customers;

ALTER VIEW gold.customer_contacts MODIFY COLUMN email SET MASKING POLICY gold.mask_pii;
ALTER VIEW gold.customer_contacts MODIFY COLUMN phone SET MASKING POLICY gold.mask_pii;

GRANT USAGE  ON DATABASE medallion                          TO ROLE medallion_analyst;
GRANT USAGE  ON SCHEMA   medallion.gold                     TO ROLE medallion_analyst;
GRANT SELECT ON ALL DYNAMIC TABLES IN SCHEMA medallion.gold TO ROLE medallion_analyst;
GRANT SELECT ON ALL VIEWS          IN SCHEMA medallion.gold TO ROLE medallion_analyst;

-- Be the analyst. Secondary roles are ON by default for new users, which would
-- quietly give you your other roles too, so switch them off for the test.
USE ROLE medallion_analyst;
USE SECONDARY ROLES NONE;

SELECT * FROM medallion.gold.customer_contacts LIMIT 5;   -- email/phone: *** masked ***
SELECT * FROM medallion.gold.dim_customer LIMIT 5;        -- works
SELECT * FROM medallion.silver.customers LIMIT 5;         -- FAILS: not authorized. Expected!

USE ROLE medallion_engineer;
USE SECONDARY ROLES ALL;
SELECT * FROM medallion.gold.customer_contacts LIMIT 5;   -- real values


-- ============================================================================
-- STEP 6 - Next month's files arrive. They are messy, like real files are.
--   customers_update.csv : 1,000 customers moved city / became PREMIUM,
--                          typed messily ('  karachi', ' Premium'),
--                          plus id 'ABC' and a date '31/02/2024'
--   orders_2025_01.csv.gz: January 2025, 500 December lines re-sent as RETURNED,
--                          plus 3 broken lines: quantity 'two', no price, ts 'yesterday'
-- ============================================================================
USE DATABASE medallion;

-- >>> NOW UPLOAD data/batch_2 INTO THE SAME FOLDERS <<<
--     data/batch_2/customers/*  ->  @landing.source_files/customers/
--     data/batch_2/orders/*     ->  @landing.source_files/orders/
--     data/batch_2/payments/*   ->  @landing.source_files/payments/
LIST @landing.source_files/orders/;    -- 13 files now

-- What if bronze had TYPED columns? Dry-run the new orders file into a typed table.
-- VALIDATION_MODE checks the file and returns the errors, loading nothing.
CREATE OR REPLACE TEMPORARY TABLE landing.orders_typed_check (
    order_id NUMBER, line_number NUMBER, order_ts TIMESTAMP_NTZ, customer_id NUMBER,
    product_id NUMBER, quantity NUMBER, unit_price NUMBER(12,2), discount_pct NUMBER(5,2),
    order_status STRING, channel STRING
);
COPY INTO landing.orders_typed_check
FROM @landing.source_files/orders/orders_2025_01.csv.gz
FILE_FORMAT = (FORMAT_NAME = landing.csv_ff)
VALIDATION_MODE = RETURN_ERRORS;
-- 'two' and 'yesterday' are errors. With default settings the whole file would be
-- rejected. Bronze uses text columns, so it accepts them and silver decides.

-- Load bronze again: the SAME statements as step 2. Only the NEW files load.
COPY INTO bronze.customers_raw
    (customer_id, full_name, email, phone, city, signup_date, segment, _file_name, _file_row)
FROM (
    SELECT $1, $2, $3, $4, $5, $6, $7, METADATA$FILENAME, METADATA$FILE_ROW_NUMBER
    FROM @landing.source_files/customers/
)
FILE_FORMAT = (FORMAT_NAME = landing.csv_ff);

COPY INTO bronze.orders_raw
    (order_id, line_number, order_ts, customer_id, product_id, quantity,
     unit_price, discount_pct, order_status, channel, _file_name, _file_row)
FROM (
    SELECT $1, $2, $3, $4, $5, $6, $7, $8, $9, $10,
           METADATA$FILENAME, METADATA$FILE_ROW_NUMBER
    FROM @landing.source_files/orders/
)
FILE_FORMAT = (FORMAT_NAME = landing.csv_ff);

COPY INTO bronze.payments_raw (doc, _file_name, _file_row)
FROM (
    SELECT $1, METADATA$FILENAME, METADATA$FILE_ROW_NUMBER
    FROM @landing.source_files/payments/
)
FILE_FORMAT = (FORMAT_NAME = landing.json_ff);

-- Don't wait for the 1-hour lag: refresh now. Refreshing gold refreshes the
-- silver tables it reads first.
ALTER DYNAMIC TABLE gold.dim_customer        REFRESH;
ALTER DYNAMIC TABLE gold.dim_product         REFRESH;
ALTER DYNAMIC TABLE gold.fct_sales           REFRESH;
ALTER DYNAMIC TABLE gold.daily_sales_by_city REFRESH;
ALTER DYNAMIC TABLE gold.payment_mix         REFRESH;


-- ============================================================================
-- STEP 7 - Prove each layer did its job. Predict each number before you run it.
-- ============================================================================

-- 1. Bronze keeps everything. Silver keeps one good row per key.
SELECT 'customers' AS what,
       (SELECT COUNT(*) FROM bronze.customers_raw) AS bronze,      --    51,002
       (SELECT COUNT(*) FROM silver.customers)     AS silver       --    50,000
UNION ALL
SELECT 'order lines',
       (SELECT COUNT(*) FROM bronze.orders_raw),                   -- 1,085,357
       (SELECT COUNT(*) FROM silver.order_lines);                  -- 1,084,854

-- 2. Where did the missing rows go? Rejected (with a reason) or deduplicated.
SELECT customer_id, signup_date, reject_reason, _file_name FROM silver.customers_rejected;   -- 2 rows
SELECT order_id, quantity, unit_price, order_ts, reject_reason FROM silver.order_lines_rejected; -- 3 rows
-- 1,085,357 bronze - 3 rejected - 500 re-sent duplicates = 1,084,854 silver

-- 3. A customer who moved: two rows in bronze, one clean row in silver.
SELECT customer_id, city, segment, _file_name
FROM bronze.customers_raw
WHERE customer_id IN (SELECT customer_id FROM bronze.customers_raw
                      WHERE _file_name LIKE '%customers_update%' LIMIT 1);
-- now look that customer_id up in silver.customers: city cleaned, segment PREMIUM

-- 4. Re-sent December lines: two copies in bronze, one in silver, status RETURNED.
SELECT order_id, line_number, COUNT(*) AS copies_in_bronze
FROM bronze.orders_raw
GROUP BY order_id, line_number
HAVING COUNT(*) > 1
LIMIT 5;

-- 5. Every refresh Snowflake ran for you.
SELECT name, state, refresh_action, refresh_trigger, refresh_start_time
FROM TABLE(INFORMATION_SCHEMA.DYNAMIC_TABLE_REFRESH_HISTORY())
ORDER BY refresh_start_time DESC
LIMIT 20;

-- 6. Every file loaded into bronze.orders_raw, and how many rows each had.
SELECT file_name, row_count, status, last_load_time
FROM TABLE(INFORMATION_SCHEMA.COPY_HISTORY(
    TABLE_NAME => 'BRONZE.ORDERS_RAW',
    START_TIME => DATEADD(hour, -6, CURRENT_TIMESTAMP())))
ORDER BY last_load_time;


-- ============================================================================
-- STEP 8 - Unload: hand a gold table to someone else as files.
-- COPY INTO @stage is the reverse of COPY INTO table.
-- ============================================================================
CREATE STAGE IF NOT EXISTS landing.exports;

COPY INTO @landing.exports/daily_sales_by_city/
FROM (SELECT * FROM gold.daily_sales_by_city ORDER BY order_date, city)
FILE_FORMAT = (TYPE = CSV COMPRESSION = GZIP)
HEADER = TRUE
OVERWRITE = TRUE;

LIST @landing.exports;
-- Download it: Snowsight -> the EXPORTS stage -> the file's "..." menu, or
-- GET @landing.exports/daily_sales_by_city/ file://C:/temp/ ; from the CLI.


-- ============================================================================
-- STEP 9 - What did all this cost?                                 (ACCOUNTADMIN)
-- ============================================================================
USE ROLE ACCOUNTADMIN;
SHOW RESOURCE MONITORS LIKE 'MEDALLION_RM';    -- used_credits vs credit_quota

-- ACCOUNT_USAGE has the full history but lags by up to ~3 hours.
SELECT start_time, end_time, credits_used
FROM snowflake.account_usage.warehouse_metering_history
WHERE warehouse_name = 'MEDALLION_WH'
ORDER BY start_time DESC;


-- ============================================================================
-- STEP 10 - Stop the clock. Gold tables keep refreshing (hourly) until suspended.
-- ============================================================================
USE ROLE medallion_engineer;
ALTER DYNAMIC TABLE medallion.gold.daily_sales_by_city SUSPEND;
ALTER DYNAMIC TABLE medallion.gold.payment_mix         SUSPEND;
ALTER DYNAMIC TABLE medallion.gold.fct_sales           SUSPEND;
ALTER DYNAMIC TABLE medallion.gold.dim_customer        SUSPEND;
ALTER DYNAMIC TABLE medallion.gold.dim_product         SUSPEND;

-- Finished for good? Uncomment and run:
-- USE ROLE ACCOUNTADMIN;
-- DROP DATABASE IF EXISTS medallion;
-- DROP WAREHOUSE IF EXISTS medallion_wh;
-- DROP RESOURCE MONITOR IF EXISTS medallion_rm;
-- DROP ROLE IF EXISTS medallion_engineer;
-- DROP ROLE IF EXISTS medallion_analyst;


-- ============================================================================
-- APPENDIX - Production: files land in S3 and Snowpipe loads them by itself.
-- Reference only; needs an AWS account and an IAM role to actually run.
-- ============================================================================
-- CREATE STORAGE INTEGRATION s3_int
--   TYPE = EXTERNAL_STAGE
--   STORAGE_PROVIDER = 'S3'
--   ENABLED = TRUE
--   STORAGE_AWS_ROLE_ARN = 'arn:aws:iam::<aws_account_id>:role/<snowflake_role>'
--   STORAGE_ALLOWED_LOCATIONS = ('s3://<bucket>/orders/');
-- DESC INTEGRATION s3_int;   -- gives the IAM user + external id to trust in AWS
--
-- CREATE STAGE landing.s3_orders
--   URL = 's3://<bucket>/orders/'
--   STORAGE_INTEGRATION = s3_int
--   FILE_FORMAT = landing.csv_ff;
--
-- CREATE PIPE landing.orders_pipe AUTO_INGEST = TRUE AS
--   COPY INTO bronze.orders_raw
--       (order_id, line_number, order_ts, customer_id, product_id, quantity,
--        unit_price, discount_pct, order_status, channel, _file_name, _file_row)
--   FROM (SELECT $1, $2, $3, $4, $5, $6, $7, $8, $9, $10,
--                METADATA$FILENAME, METADATA$FILE_ROW_NUMBER
--         FROM @landing.s3_orders);
--
-- SHOW PIPES;   -- put notification_channel (an SQS ARN) on the bucket's event notifications
