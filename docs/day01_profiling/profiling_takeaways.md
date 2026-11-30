# Data profiling: takeaways

## 1. Pandas syntax that does the job

**Read the file two ways**
```python
raw = pd.read_csv(path, dtype="string", keep_default_na=False, na_filter=False)  # as bronze sees it
inferred = pd.read_csv(path)                                                      # what pandas guesses
```
Do every count and key check on `raw`. Use `inferred` only to see what guessing breaks: zips lose leading zeros, dates stay text, "NA" turns into null.

**Size and shape**
```python
df.shape; df.info(); df.describe(include="all").T
df.head(); df.tail(); df.sample(5, random_state=42)
```
`info()` prints by itself, so don't wrap it in `print()`. In a notebook loop, only the last expression shows, so use `display(df.head())`.

**Blanks and nulls**
```python
blank = raw[c].str.strip() == ""            # the raw read has no NaN, only ""
blank.sum(), blank.mean() * 100
inferred.isna().sum()
```

**Distinct values, enums and top values**
```python
s.nunique(); s.value_counts().head(); s.value_counts().to_dict()
```

**Duplicates**
```python
df.duplicated().sum()                        # exact copies of whole rows
df.duplicated(subset=["order_id", "order_item_id"]).sum()   # repeated keys
df[df.duplicated(subset=key, keep=False)]    # see every row in each duplicated group
```
`keep="first"` counts only the extra copies, which is the number that goes to quarantine. `keep=False` marks every row in the group, which is what you want when inspecting.

**Is it a primary key?** It has no blanks and no repeats:
```python
k = df[cols]
ok = not k.apply(lambda s: s.str.strip() == "").any(axis=None) and not k.duplicated().any()
```

**FK orphans, both directions**
```python
orphans = child[~child["order_id"].isin(set(parent["order_id"]))]   # child -> missing parent
childless = set(parent["order_id"]) - set(child["order_id"])         # parent -> no child
child["order_id"].value_counts().max()                               # max children per parent
parent["zip"].value_counts().max() > 1                               # parent key not unique: join fans out
```

**Safe type casts: count failures instead of crashing**
```python
pd.to_numeric(s, errors="coerce")
pd.to_datetime(s, format="%Y-%m-%d %H:%M:%S", errors="coerce")   # NaT = parse failure
```
Always give `format=`, so a wrong format fails loudly and doesn't get guessed.

**Rule checks are boolean masks**
```python
(to_num(items["price"]) <= 0).sum()
(delivered < purchase).sum()        # a comparison with NaT is False, so blanks aren't counted
```

**Totals across tables**
```python
items.groupby("order_id")["price"].sum()
pd.concat([a.rename("a"), b.rename("b")], axis=1)   # outer-aligns on the index
```

## 2. Profiling checklist

1. **File:** size, encoding, BOM, line endings, and physical lines vs parsed rows. A difference means line breaks inside quoted fields.
2. **Schema:** column names, raw text vs inferred types, leading zeros, ints that became floats.
3. **Volume:** row count per file and per month. Look for gaps, thin edges and peaks.
4. **Completeness:** blanks per column. Separate "not yet happened" (delivery date) from "missing" (category).
5. **Keys:** prove the grain. Test the expected PK and the keys that should fail, such as `customer_unique_id` and `review_id`.
6. **Duplicates:** exact copies vs same key with different values. They go to different reason codes.
7. **Relationships:** orphans child → parent, parents with no child, cardinality, and whether the parent key is unique.
8. **Domains:** enum values, numeric ranges, date ranges, values after the dataset ends (`shipping_limit_date` in 2020), coordinates outside the country.
9. **Cross-field rules:** timestamp order, status vs dates.
10. **Text:** accents, case and spacing variants of the same value.
11. **Cross-table totals:** do the money sources agree? (Here they don't for 303 orders.)
12. **Map every finding to an action:** the bronze type, a silver rule, a reason_code, or "expected, no action".

## 3. Important notes

- **Profile the raw text, not pandas' guess.** Bronze sees text, so the profile must too.
- **Distinct counts reveal the grain.** If `customer_unique_id` has fewer distinct values than rows while `customer_id` is 1:1 with orders, `customer_id` belongs to the order and is not a customer key.
- **A failed key test is a finding, not a bug.** `review_id` repeating told us the grain is review per order.
- **Never count rows with line counts** (`wc -l`) when quoted fields can contain line breaks. The reviews file has 5,495 extra lines.
- **"Too many violations" means the rule is wrong, or it's a warning.** 1,359 orders handed to the carrier before approval is how the source behaves, so quarantining them would empty gold.
- **Dedup is also row removal.** Each removed row needs a reason_code, or reconciliation breaks (geolocation: 981,148 rows).
- **Joining on a non-unique key multiplies rows.** Check `value_counts().max()` on the parent side before any join.
- **The pyarrow pitfall that broke section 8:** with pyarrow installed, pandas stores strings as Arrow arrays, so `groupby().agg(list)` gives arrays, not lists, and `.str.len()` fails. Use `.map(len)`, or convert to plain Python objects first (`astype(object)`).
- **Keep the notebook re-runnable:** read `raw_data/` only, and overwrite outputs instead of appending.
