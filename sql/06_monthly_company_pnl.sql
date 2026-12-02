SELECT month AS period, CAST(NULL AS STRING) AS product,
       MEASURE(revenue_minor) AS revenue_minor,
       MEASURE(cogs_minor) AS cogs_minor,
       MEASURE(opex_minor) AS opex_minor,
       MEASURE(gross_margin_minor) AS gross_margin_minor,
       MEASURE(pnl_minor) AS pnl_minor,
       MEASURE(gross_margin_bps) AS gross_margin_bps
FROM spark_catalog.default.finance_metrics
GROUP BY month
