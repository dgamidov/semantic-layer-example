# Витрины биллинга со сверкой в Lean 4

Локальный пример на PySpark 4.2.1 и Lean 4.36.0. Spark записывает витрины в Parquet и публикует единое определение метрик через Spark Metric View. Lean проверяет бухгалтерские свойства модели, генерирует расчётный SQL и сверяет данные перед публикацией.

## Запуск

На macOS и Linux понадобятся `mise` и системный C-компилятор для сборки проверяющей программы Lean. `mise install` загружает фиксированные версии Java и Lean и доступную версию Python из ветки 3.14. Lean загружается из официального GitHub-релиза напрямую. Настройки находятся в [mise.toml](mise.toml), версии PySpark и Py4J — в [requirements.txt](requirements.txt).

```bash
mise trust
mise install
mise run setup
mise run build
mise run report
```

`build` без аргументов генерирует 17 событий для продуктов `api` и `storage`. Данные проходят через границу месяца и содержат день без событий, возвраты и день с положительной выручкой и отрицательной валовой маржой.

```bash
mise run generate                  # записать отдельный out/events.jsonl
mise run build out/events.jsonl    # собрать витрины из указанного JSONL
mise run verify-sql                # проверить доказательства и расчётные SQL-файлы
mise run verify-data               # перечитать Parquet и повторить запросы к Metric View
mise run verify-negative           # проверить отклонение испорченных копий SQL и данных
```

Для изменения формул сначала отредактируйте Lean-контракт, затем выполните `mise run generate-sql`, `mise run verify-sql` и `mise run build`. Команды `verify-data` и `report` также принимают путь к конкретному запуску в `out/runs/`.

## Данные и витрины

Входная строка JSONL содержит `event_id`, дату `day` в формате `yyyy-MM-dd`, `product`, `kind` и положительное целое `quantity`. Биллинг использует одну валюту, USD, и ведёт суммы в центах.

| Событие | Что означает `quantity` | Проводки (дебет → кредит) |
|---|---|---|
| `usage` | Число потреблённых единиц | Дебиторская задолженность → выручка по цене тарифа. Себестоимость → кредиторская задолженность по ставке затрат |
| `refund` | Число возвращённых единиц | Выручка → дебиторская задолженность по цене тарифа. Себестоимость сохраняется |
| `payment` | Центы оплаты | Денежные средства → дебиторская задолженность |
| `overhead` | Центы операционных расходов | Операционные расходы → денежные средства |

| Уровень | Parquet в каталоге запуска | Гранулярность и смысл |
|---|---|---|
| L1 | `l1/postings` | Событие × номер строки. Счёт, дебет и кредит |
| L2 | `l2/trial_balance` | День × продукт × счёт. Входящий остаток, дебетовый и кредитовый оборот, чистый оборот и исходящий остаток |
| L3 | `l3/daily_pnl`, `l3/monthly_product_pnl`, `l3/monthly_company_pnl` | P&L за день по продукту и за месяц по продукту или по компании |

L2 использует календарь от первого до последнего события включительно. Начальные остатки равны нулю, знак остатка — дебет минус кредит. В дни без оборота исходящий остаток переносится на следующий день. P&L строится по оборотам. Валовая маржа равна выручке за вычетом себестоимости, операционный P&L дополнительно вычитает операционные расходы.

В [Metric View](sql/04_finance_metrics.sql) заданы измерения `day`, `month`, `product` и шесть мер. Например, месячный отчёт по продукту запрашивает меры так:

```sql
SELECT month, product,
       MEASURE(revenue_minor) AS revenue_minor,
       MEASURE(gross_margin_bps) AS gross_margin_bps,
       MEASURE(pnl_minor) AS pnl_minor
FROM spark_catalog.default.finance_metrics
GROUP BY month, product;
```

Процент валовой маржи рассчитывается заново из сумм в выбранной группе. `gross_margin_bps` хранит целые базисные пункты с округлением к нулю. Значение `6400` означает 64,00%, а при выручке ≤ 0 возвращается `NULL`. Metric View регистрируется в локальном каталоге каждой Spark-сессии из дневного Parquet. Компания в месячной витрине обозначена `product = NULL`.

Результат примера по компании в долларах USD.

| Месяц | Выручка | Валовая маржа | Доля валовой маржи | Операционный P&L |
|---|---:|---:|---:|---:|
| 2026-01 | 33,50 | 19,95 | 59,55% | 16,05 |
| 2026-02 | 26,80 | 8,70 | 32,46% | −3,80 |

## Чтение данных в PySpark REPL

После `mise run setup` и `mise run build` запустите интерактивную оболочку из корня проекта. Она создаст локальную Spark-сессию и предоставит объект `spark`. [Документация Spark 4.2.1](https://spark.apache.org/docs/4.2.1/quick-start.html#interactive-analysis-with-the-spark-shell)

```bash
PYSPARK_PYTHON="$PWD/.venv/bin/python" mise exec -- .venv/bin/pyspark \
  --master 'local[2]' \
  --conf spark.sql.catalogImplementation=in-memory \
  --conf spark.sql.session.timeZone=UTC \
  --conf spark.sql.shuffle.partitions=2
```

В REPL откройте исходный JSONL и витрины Parquet. Замените `out/current` на путь в `out/runs/`, чтобы прочитать конкретный запуск.

```python
from pathlib import Path

run = Path("out/current").resolve(strict=True)
events = spark.read.schema(
    "event_id STRING, day DATE, product STRING, kind STRING, quantity BIGINT"
).json(str(run / "events.jsonl"))
postings = spark.read.parquet(str(run / "l1/postings"))
balances = spark.read.parquet(str(run / "l2/trial_balance"))
daily = spark.read.parquet(str(run / "l3/daily_pnl"))
monthly_by_product = spark.read.parquet(str(run / "l3/monthly_product_pnl"))
monthly_company = spark.read.parquet(str(run / "l3/monthly_company_pnl"))

events.orderBy("event_id").show(5, truncate=False)
postings.orderBy("event_id", "entry_no").show(8, truncate=False)
balances.where("account = '1200' AND product = 'api'").orderBy("day").show()
monthly_company.orderBy("period").show()
```

Чтобы выполнить запрос к семантическому слою, зарегистрируйте дневную витрину и Metric View в этой же сессии. SQL берётся из каталога проверенного запуска.

```python
daily_location = (run / "l3/daily_pnl").as_uri()
spark.sql(
    "CREATE TABLE spark_catalog.default.daily_pnl USING PARQUET "
    f"LOCATION '{daily_location}'"
)
spark.sql((run / "sql/04_finance_metrics.sql").read_text(encoding="utf-8"))
query = (run / "sql/05_monthly_product_pnl.sql").read_text(encoding="utf-8")
spark.sql(query).orderBy("period", "product").show()
```

## Проверка стороннего SQL

`verify-query` проверяет контракт **валовой маржи компании по месяцу**. Передайте файл с одним запросом `SELECT` или `WITH … SELECT`. Запрос получает витрину `daily_pnl` и возвращает одну строку на месяц с колонками `period` в формате `yyyy-MM` и `gross_margin_bps` в целых базисных пунктах. При выручке ≤ 0 ожидается `NULL`.

После `mise run setup` запустите оба примера. По умолчанию команда использует [тестовые данные за четыре месяца](examples/external_query/daily_pnl.jsonl) с положительной, нулевой и отрицательной выручкой.

```bash
mise run verify-query examples/external_query/weighted_margin.sql
mise run verify-query examples/external_query/average_margin.sql
```

В январе при выручке 100 и 900 центов с маржой 50% и 10% эталон Lean даёт **1400 б.п. (14%)**. Первый запрос проходит. Второй получает **3000 б.п. (30%)** и завершается с кодом 1, показывая ожидаемую и фактическую строки.

Чтобы выполнить весь набор, запустите `mise run verify-query-examples`. Он проверяет один корректный запрос и код отказа для каждого ошибочного. Тексты запросов собраны в [скрипте примеров](scripts/verify_query_examples.py).

| Код | Правило | Примеры нарушений |
|---|---|---|
| `MONTHLY_MARGIN_COLUMNS` | Ровно две колонки, `period` со строкой месяца и `gross_margin_bps` с целым числом или `NULL` | Пропущенная, лишняя и дублированная колонка, текстовая и дробная ставка, `NULL` вместо месяца |
| `MONTHLY_MARGIN_GRAIN` | Одна строка на каждый месяц из `daily_pnl` | Пропущенный, дублированный и лишний месяцы, месяц в формате `yyyy/MM` |
| `MONTHLY_MARGIN_RATE` | Расчёт из месячных сумм выручки и себестоимости с округлением к нулю. При неположительной выручке ожидается `NULL` | Среднее процентов, `NULL` при положительной выручке, число при нулевой или отрицательной выручке, округление отрицательной маржи вниз |

При ошибке расчёта Lean показывает формулу и ожидаемое и фактическое значения за один месяц. Ошибки синтаксиса и выполнения запроса диагностирует Spark.

Чтобы проверить SQL на дневной витрине после `mise run build`, укажите каталог опубликованного запуска.

```bash
mise run verify-query examples/external_query/weighted_margin.sql --run out/current
```

Spark выполняет переданный запрос, а Lean пересчитывает ожидаемый результат из той же дневной витрины. Успешная сверка подтверждает результат для выбранного набора данных.

## Что проверяет Lean

- [Модель](Finance/Model.lean) доказывает равенство сумм дебета и кредита по правилу, событию и всему журналу, сверку остатков с оборотами, аддитивность денежных сумм валовой маржи и P&L, а также политику `NULL` для относительной маржи. Арифметические выражения для остатков и P&L используются и при вычислении эталона, и при генерации SQL.
- [Генератор](Finance/Sql.lean) связывает правила биллинга, формулы витрин и меры Metric View с шестью Spark SQL-файлами. `verify-sql` компилирует доказательства и сравнивает содержимое этих файлов побайтно. `build` проверяет копии SQL из каталога запуска, которые затем исполняет Spark.
- [Проверяющая программа](Main.lean) независимо пересчитывает ожидаемые строки из исходного JSONL. Успешная сверка в Lean содержит доказательство равенства мультимножеств строк с учётом дубликатов. Проверка охватывает все пять наборов Parquet и живые запросы Metric View на двух уровнях группировки.
- [Запуск](scripts/pipeline.py) обновляет ссылку `out/current` только после успешной сверки. В проверенном каталоге остаются сырой JSONL, исполненный SQL, Parquet и `verification.json` для воспроизведения проверки. `verify-negative` меняет знак в SQL баланса и меняет обе стороны одной проводки на одинаковую сумму в копии снимка. Оба изменения должны быть отклонены.

Доказательства относятся к модели на целых числах Lean. SQL-шаблоны, семантика движка Spark и перенос данных из Spark в Lean входят в доверенную часть. Конкретный запуск проверяется повторным расчётом с учётом этой границы. Spark работает с `BIGINT` в ANSI-режиме и останавливается при переполнении. Сверка выгружает данные на локальный драйвер и рассчитана на небольшие наборы.
