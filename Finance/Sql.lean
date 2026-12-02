import Finance.Model

namespace Finance

def postingSql : String :=
  let rules := tariffs.flatMap fun tariff => tariff.entries.flatMap fun (kind, rules) =>
    rules.zipIdx.flatMap fun (rule, index) => (rule.legs index).map fun leg =>
      s!"    ('{tariff.product}', '{kind}', {leg.number}, '{leg.account.code}', {leg.debitRate}L, {leg.creditRate}L)"
  s!"WITH rules(product, kind, entry_no, account, debit_rate, credit_rate) AS (
  VALUES
{String.intercalate ",\n" rules}
)
SELECT e.event_id, r.entry_no, e.day, e.product, r.account,
       e.quantity * r.debit_rate AS debit_minor,
       e.quantity * r.credit_rate AS credit_minor
FROM events AS e
JOIN rules AS r ON e.product = r.product AND e.kind = r.kind
"

def BalanceField.column : BalanceField → String
  | .opening => "opening_minor"
  | .debit => "debit_minor"
  | .credit => "credit_minor"
  | .net => "net_minor"

def balanceSql : String :=
  let accountValues := String.intercalate ", " (accounts.map fun a => s!"('{a.code}')")
  s!"WITH bounds AS (
  SELECT MIN(day) AS first_day, MAX(day) AS last_day FROM postings
), days AS (
  SELECT EXPLODE(SEQUENCE(first_day, last_day)) AS day FROM bounds
), products AS (
  SELECT DISTINCT product FROM postings
), accounts(account) AS (
  VALUES {accountValues}
), turnover AS (
  SELECT day, product, account, SUM(debit_minor) AS debit_minor, SUM(credit_minor) AS credit_minor
  FROM postings
  GROUP BY day, product, account
), dense AS (
  SELECT d.day, p.product, a.account,
         COALESCE(t.debit_minor, 0L) AS debit_minor,
         COALESCE(t.credit_minor, 0L) AS credit_minor
  FROM days AS d CROSS JOIN products AS p CROSS JOIN accounts AS a
  LEFT JOIN turnover AS t ON d.day = t.day AND p.product = t.product AND a.account = t.account
), movements AS (
  SELECT *, {netMovement.sql BalanceField.column} AS net_minor FROM dense
), opening AS (
  SELECT *, COALESCE(SUM(net_minor) OVER (
    PARTITION BY product, account ORDER BY day
    ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
  ), 0L) AS opening_minor
  FROM movements
)
SELECT day, product, account, opening_minor, debit_minor, credit_minor, net_minor,
       {closingBalance.sql BalanceField.column} AS closing_minor
FROM opening
"

def marginRateSql (env : PnlField → String) : String :=
  let revenue := env .revenue
  s!"CASE WHEN {revenue} > 0 THEN ({grossMargin.sql env} * {basisPoints}L) DIV {revenue} END"

def pnlMeasures (env : PnlField → String) : List (String × String) :=
  (pnlFields.map fun field => (field.column, env field)) ++
  [("gross_margin_minor", grossMargin.sql env), ("pnl_minor", operatingPnl.sql env),
    ("gross_margin_bps", marginRateSql env)]

def dailyPnlSql : String :=
  let amounts := pnlFields.map fun field =>
    let (account, sign) := field.rule
    s!"    SUM(CASE WHEN account = '{account.code}' THEN net_minor * ({sign}L) ELSE 0L END) AS {field.column}"
  let columns := (pnlMeasures PnlField.column).map fun (name, expr) => s!"       {expr} AS {name}"
  s!"WITH amounts AS (
  SELECT day, product,
{String.intercalate ",\n" amounts}
  FROM trial_balance
  GROUP BY day, product
)
SELECT day AS period, product,
{String.intercalate ",\n" columns}
FROM amounts
"

def metricViewSql : String :=
  let measures := pnlMeasures (fun f => s!"SUM({f.column})")
  let yaml := measures.map fun (name, expr) => s!"  - name: {name}\n    expr: \"{expr}\""
  s!"CREATE VIEW spark_catalog.default.finance_metrics WITH METRICS LANGUAGE YAML AS $$
version: \"0.1\"
source: spark_catalog.default.daily_pnl
dimensions:
  - name: day
    expr: period
  - name: month
    expr: date_format(period, 'yyyy-MM')
  - name: product
    expr: product
measures:
{String.intercalate "\n" yaml}
$$
"

def monthlyPnlSql (byProduct : Bool) : String :=
  let productColumn := if byProduct then "product" else "CAST(NULL AS STRING) AS product"
  let grouping := if byProduct then "month, product" else "month"
  let measures := (pnlMeasures PnlField.column).map fun (name, _) => s!"       MEASURE({name}) AS {name}"
  s!"SELECT month AS period, {productColumn},
{String.intercalate ",\n" measures}
FROM spark_catalog.default.finance_metrics
GROUP BY {grouping}
"

def sqlFiles : List (String × String) :=
  [("01_postings.sql", postingSql), ("02_trial_balance.sql", balanceSql),
   ("03_daily_pnl.sql", dailyPnlSql), ("04_finance_metrics.sql", metricViewSql),
   ("05_monthly_product_pnl.sql", monthlyPnlSql true),
   ("06_monthly_company_pnl.sql", monthlyPnlSql false)]

end Finance
