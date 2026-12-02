WITH bounds AS (
  SELECT MIN(day) AS first_day, MAX(day) AS last_day FROM postings
), days AS (
  SELECT EXPLODE(SEQUENCE(first_day, last_day)) AS day FROM bounds
), products AS (
  SELECT DISTINCT product FROM postings
), accounts(account) AS (
  VALUES ('1000'), ('1200'), ('2100'), ('4000'), ('5000'), ('6000')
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
  SELECT *, (debit_minor - credit_minor) AS net_minor FROM dense
), opening AS (
  SELECT *, COALESCE(SUM(net_minor) OVER (
    PARTITION BY product, account ORDER BY day
    ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
  ), 0L) AS opening_minor
  FROM movements
)
SELECT day, product, account, opening_minor, debit_minor, credit_minor, net_minor,
       (opening_minor + net_minor) AS closing_minor
FROM opening
