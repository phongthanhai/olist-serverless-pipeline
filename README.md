# Olist serverless pipeline on AWS

This is my first end-to-end data engineering project. I'm building a serverless pipeline on AWS that replays the public Olist e-commerce dataset as if it were live data, moves it through raw → bronze → silver → gold, and proves with tests that no row gets lost along the way.

I'm following a 30-day plan at about 2–3 hours a day. The repo is meant to show how I learn and decide things as I go, so the notes include my mistakes, open questions and the reasons behind each choice.

## Where I am

Day 5 of 30. Design and contracts are done, and the Terraform for the AWS foundation is written and tested offline. I haven't applied it to AWS or written pipeline code yet.

| Day | What | Status |
| --- | --- | --- |
| 1 | Profile the 9 Olist CSVs | Done |
| 2 | Source ERD and bus matrix | Done |
| 3 | Gold model: dims, facts, SCD2, special members | Done (star diagram still to draw) |
| 4 | Layer contracts: schemas, reason codes, silver rules, reconciliation | Done |
| 5 | AWS foundation with Terraform | Code written, apply pending |

Details are in [docs/progress.md](docs/progress.md), and the full roadmap is in [docs/plan.md](docs/plan.md).

## The idea in one paragraph

A simulator drops one Olist day at a time into S3 (raw). A Glue job checks the structure and types and writes bronze. Silver cleans, dedupes and applies business rules. Gold is a Kimball star schema with SCD2 dimensions. Any row that fails a check goes to a quarantine table with a reason code instead of being dropped, so for every batch I can check that the row counts add up across the layers.

Planned stack: S3, Lambda, EventBridge, Step Functions, Glue (PySpark and Data Quality), Glue Data Catalog, Athena, Iceberg, CloudWatch, Terraform. I run it in a shared sandbox AWS account, which shapes a few choices (one region, name prefixes, no SNS or budgets). Everything is serverless, with nothing running all the time.

## What's in the repo

```
contracts/                schemas and rules every job reads (Day 4)
infra/                    Terraform (bootstrap + foundation) and the Athena smoke test (Day 5)
tests/contracts/          tests that the contracts are consistent
tests/infra/              checks that no account IDs, state or tfvars get committed
docs/
  plan.md                 30-day plan
  progress.md             where I am, what's next, open questions
  review_assistant_setup.md   how I set up Claude as my reviewer
  day01_profiling/        profiling notebook, results, notes
  day02_source_model/     source ERD, bus matrix, notes
  day03_gold_model/       gold model workbook, notes
  day04_contracts/        notes on the contracts
  day05_foundation/       notes on the AWS foundation and the stale-record definition
requirements-dev.txt      local test dependencies
.gitignore
```

Folders I expect to add later, as each one gets real content: `glue_jobs/`, `simulator/`, `lambdas/`, `step_functions/`, `tests/`, `.github/workflows/`.

## Data

The data is the [Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce) on Kaggle. It's about 100k orders from 2016 to 2018, spread over 9 CSV files. I don't commit the CSVs. To run the profiling notebook, download them from Kaggle into `raw_data/`, which git ignores.

Licence: the Kaggle page lists the licence. I still need to check it and add it here, since `dataset_overview.ipynb` copies text and images from the dataset page.

## How I work on this

I use Claude as a reviewer: I draft something, ask for a review, fix it, and write down what I learned. The setup is in [docs/review_assistant_setup.md](docs/review_assistant_setup.md). The notes in each day folder are my own summaries of that back-and-forth.
