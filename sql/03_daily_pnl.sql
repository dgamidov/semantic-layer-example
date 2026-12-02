WITH amounts AS (
  SELECT day, product,
    SUM(CASE WHEN account = '4000' THEN net_minor * (-1L) ELSE 0L END) AS revenue_minor,
    SUM(CASE WHEN account = '5000' THEN net_minor * (1L) ELSE 0L END) AS cogs_minor,
    SUM(CASE WHEN account = '6000' THEN net_minor * (1L) ELSE 0L END) AS opex_minor
  FROM trial_balance
  GROUP BY day, product
)
SELECT day AS period, product,
       revenue_minor AS revenue_minor,
       cogs_minor AS cogs_minor,
       opex_minor AS opex_minor,
       (revenue_minor - cogs_minor) AS gross_margin_minor,
       ((revenue_minor - cogs_minor) - opex_minor) AS pnl_minor,
       CASE WHEN revenue_minor > 0 THEN ((revenue_minor - cogs_minor) * 10000L) DIV revenue_minor END AS gross_margin_bps
FROM amounts
