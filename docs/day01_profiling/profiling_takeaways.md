# Day 1 notes: profiling the Olist data

The results are in `profiling.md`. This file is about what I learned while getting there.

## Where I started, and what was missing

My first notebook did these things for a few of the files:

- looked at file metadata (size, extension, modified time), reading everything as text
- printed some raw rows
- compared the raw file with what pandas infers with a default `read_csv`
- ran `head()`, `tail()`, `info()`, `describe()` and `shape`
- looked for empty and mostly-empty columns, duplicates and low-cardinality columns

What I knew was missing: I hadn't tested how the files relate to each other, I hadn't checked candidate keys or orphans in code, and I hadn't written `profiling.md`.

What I didn't know was broken: every file in my draft showed the customers file's metadata. The rewritten notebook loops over all 9 files from one config, so that can't happen again.

## Read the file twice

```python
raw = pd.read_csv(path, dtype="string", keep_default_na=False, na_filter=False)  # what bronze will see
inferred = pd.read_csv(path)                                                      # what pandas guesses
```

I do every count and key check on `raw`. I only use `inferred` to see what guessing breaks: zip codes lose their leading zeros, dates stay as text, and the string "NA" turns into null. Bronze will read text too, so the profile has to describe text, not pandas' guess.

## The pandas I actually used

**Shape and a first look**
```python
df.shape; df.info(); df.describe(include="all").T
df.head(); df.tail(); df.sample(5, random_state=42)
```
`info()` prints by itself, so wrapping it in `print()` adds a stray `None`. In a notebook loop only the last expression shows, so I use `display(df.head())`.

**Blanks.** The raw read has no NaN, only empty strings:
```python
blank = raw[c].str.strip() == ""
blank.sum(), blank.mean() * 100
```

**Distinct values**
```python
s.nunique(); s.value_counts().head()
```

**Duplicates**
```python
df.duplicated().sum()                                      # exact copies of whole rows
df.duplicated(subset=["order_id", "order_item_id"]).sum()  # repeated keys
df[df.duplicated(subset=key, keep=False)]                  # every row in each duplicated group
```
`keep="first"` counts only the extra copies, which is the number that would go to quarantine. `keep=False` marks the whole group, which is what I want when I'm looking at them.

**Is it a primary key?** No blanks and no repeats:
```python
k = df[cols]
ok = not k.apply(lambda s: s.str.strip() == "").any(axis=None) and not k.duplicated().any()
```

**Orphans, in both directions**
```python
orphans   = child[~child["order_id"].isin(set(parent["order_id"]))]  # child points to a missing parent
childless = set(parent["order_id"]) - set(child["order_id"])          # parent with no child
child["order_id"].value_counts().max()                                # most children per parent
parent["zip"].value_counts().max() > 1                                # parent key not unique: a join would fan out
```

**Casting without crashing**
```python
pd.to_numeric(s, errors="coerce")
pd.to_datetime(s, format="%Y-%m-%d %H:%M:%S", errors="coerce")  # NaT = failed to parse
```
Giving `format=` means a wrong format fails loudly instead of being guessed.

**Rules are boolean masks**
```python
(to_num(items["price"]) <= 0).sum()
(delivered < purchase).sum()  # comparing with NaT gives False, so blanks aren't counted
```

## Things that tripped me up

- **pyarrow broke section 8.** With pyarrow installed, pandas stores strings as Arrow arrays, so `groupby().agg(list)` gives arrays, not lists, and `.str.len()` fails on them. The fix was `.map(len)`, or converting to plain Python objects first with `astype(object)`.
- **Counting lines is not counting rows.** The reviews file has comments with line breaks inside quotes, so it has 5,495 more physical lines than rows. `wc -l` would give the wrong answer.
- **A failed key test is a finding, not a bug.** `review_id` alone isn't unique (789 ids repeat), and that's how I found out the grain is one review per order.
- **Distinct counts show the grain.** `customer_id` is 1:1 with orders, but `customer_unique_id` has only 96,096 values. So `customer_id` belongs to the order, and the real person is `customer_unique_id`.
- **Dedup is also row removal.** Collapsing geolocation to one row per zip removes 981,148 rows, and only 261,831 of them are exact copies. Every removed row needs a reason code or the counts won't reconcile.
- **Lots of violations can mean the rule is wrong.** 1,359 orders were handed to the carrier before they were approved. That's 1.37% of orders, so I'm treating it as how the source behaves and making it a warning instead of quarantining real orders. I still don't know why it happens.

## Q&A with myself

**Q: Should profiling include information about the source system, or do I just work it out from the data?**
Both. In a real job you'd get the basics from the source owner first: what one row means, the keys, how changes and deletes arrive, the time zone, allowed code values, known issues, expected volume. Then profiling checks whether that's true. For Olist, the Kaggle data card and schema diagram stand in for the source owner. I put them in `dataset_overview.ipynb`.

**Q: The Kaggle diagram already shows the relationships. Why profile them?**
Because it leaves out what matters for the pipeline. It doesn't say which joins are one-to-many, that zip prefix joins fan out (and 285 zips are missing from geolocation), that the translation file exists, or that `customer_id` is one per order.

## My profiling checklist

1. **File:** size, encoding, BOM, line endings; physical lines vs parsed rows.
2. **Schema:** column names; raw text vs inferred types; leading zeros; ints that became floats.
3. **Volume:** rows per file and per month; gaps, thin edges, peaks.
4. **Completeness:** blanks per column. "Hasn't happened yet" (no delivery date) is different from "missing" (no category).
5. **Keys:** prove the grain. Test the expected PK and the keys that should fail.
6. **Duplicates:** exact copies vs same key with different values. They get different reason codes.
7. **Relationships:** orphans both ways, childless parents, cardinality, whether the parent key is unique.
8. **Domains:** allowed values, number ranges, date ranges, dates after the dataset ends, coordinates outside the country.
9. **Cross-field rules:** timestamp order; status vs dates.
10. **Text:** accents, case and spacing variants of the same value.
11. **Cross-table totals:** do the money sources agree? Here they don't, for 303 orders.
12. **Every finding gets an action:** a bronze type, a silver rule, a reason code, or "expected, no action".

## How this changes the project

- Bronze reads everything as text with an explicit schema, and zips stay strings.
- The reviews file needs a multi-line CSV read in Spark.
- `dim_customer` is keyed on `customer_unique_id`.
- The reviews grain is `review_id` + `order_id`, so I must not dedupe on `review_id` alone.
- Geolocation needs a reason code for the rows collapsed per zip (still open for Day 12).

## Still open

- verify: Spark reads the translation file's header as `product_category_name` and not with the BOM in front.
- verify: a Glue job reads exactly 99,224 rows from the reviews file.
- Why do 1,359 orders reach the carrier before approval? Is `order_approved_at` recorded late?
