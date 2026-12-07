# Medallion pipeline on Snowflake

An online store in Pakistan sends us files. We load them into Snowflake and build
bronze → silver → gold, all in one script: `medallion_pipeline.sql`.

## The data (`data/`, ~24 MB, synthetic)

| Folder | Files | Rows | Format |
|---|---|---|---|
| `batch_1/customers` | customers.csv | 50,000 | CSV (open it in Excel) |
| `batch_1/products` | products.csv | 300 | CSV |
| `batch_1/orders` | orders_2024_01 … 12.csv.gz | **1,001,209** order lines | gzipped CSV, one file per month |
| `batch_1/payments` | payments_2024.json.gz | 421,200 | JSON, one document per line |
| `batch_2/customers` | customers_update.csv | 1,002 | 1,000 changed customers + 2 broken rows |
| `batch_2/orders` | orders_2025_01.csv.gz | 84,148 | January + 500 re-sent December lines + 3 broken rows |
| `batch_2/payments` | payments_2025_01.json.gz | 35,100 | JSON |

`batch_1` is 2024's history. `batch_2` is "next month's delivery" and is messy on purpose.
All names, emails and phone numbers are made up. To rebuild the files: `python generate_data.py`.

## The pipeline

```
data/ files ──upload──▶ @landing.source_files
            ──COPY───▶ BRONZE  customers_raw, products_raw, orders_raw, payments_raw
                               (all text / VARIANT + file name, row, load time)
            ──────────▶ SILVER  customers, products, order_lines, payments     (dynamic tables)
                               + customers_rejected, order_lines_rejected     (views)
            ──────────▶ GOLD    dim_customer, dim_product, fct_sales,
                               daily_sales_by_city, payment_mix               (dynamic tables)
                               customer_contacts                              (secure view, masked)
```

| Step | Concept from the deck |
|---|---|
| 0 | Warehouse, auto-suspend, resource monitor, roles, ownership |
| 1 | Schemas, file formats, named internal stage, LIST, querying files with `$1` |
| 2 | Bronze: COPY INTO, metadata columns, load metadata (re-run loads 0 files) |
| 3 | Silver: dynamic tables, TRY_ casts, cleaning, QUALIFY dedup, JSON paths, reject views |
| 4 | Gold: star schema and summaries, business questions |
| 5 | RBAC, secure view, masking policy, secondary roles |
| 6 | New files arrive: VALIDATION_MODE dry run, incremental load, refresh |
| 7 | Checks that prove each layer worked (expected numbers in the comments) |
| 8 | Unloading: COPY INTO @stage |
| 9–10 | Cost, suspending, teardown |
| Appendix | S3 storage integration, external stage, Snowpipe (reference only) |

## Uploading files

The script stops twice (steps 1 and 6) for you to upload files. Put each local folder's
files into the stage folder with the same name: `customers/`, `products/`, `orders/`, `payments/`.

**Snowsight (easiest).** Open the stage: *Data* (or *Catalog*) → *Database Explorer* → MEDALLION
→ LANDING → Stages → SOURCE_FILES → **+ Files**. Select the files, type the folder
(e.g. `orders`) in the path box, and upload. Repeat for each folder.

**PUT from the command line** (SnowSQL or `snow sql`). PUT does not run in a Snowsight worksheet.

```sql
PUT 'file://C:/path/to/medallion-project/data/batch_1/customers/*' @medallion.landing.source_files/customers/;
PUT 'file://C:/path/to/medallion-project/data/batch_1/products/*'  @medallion.landing.source_files/products/;
PUT 'file://C:/path/to/medallion-project/data/batch_1/orders/*'    @medallion.landing.source_files/orders/;
PUT 'file://C:/path/to/medallion-project/data/batch_1/payments/*'  @medallion.landing.source_files/payments/;
```

Then `LIST @landing.source_files;` should show 15 files.

## Expected numbers after step 6

| | Bronze | Silver | Why they differ |
|---|---|---|---|
| Customers | 51,002 | 50,000 | 1,000 updates deduplicated, 2 rejected |
| Order lines | 1,085,357 | 1,084,854 | 500 re-sent lines deduplicated, 3 rejected |

The XSMALL warehouse is capped by a 5-credit monthly resource monitor. Step 5 needs Enterprise
edition; 30-day trials are Enterprise.
