CREATE VIEW spark_catalog.default.finance_metrics WITH METRICS LANGUAGE YAML AS $$
version: "0.1"
source: spark_catalog.default.daily_pnl
dimensions:
  - name: day
    expr: period
  - name: month
    expr: date_format(period, 'yyyy-MM')
  - name: product
    expr: product
measures:
  - name: revenue_minor
    expr: "SUM(revenue_minor)"
  - name: cogs_minor
    expr: "SUM(cogs_minor)"
  - name: opex_minor
    expr: "SUM(opex_minor)"
  - name: gross_margin_minor
    expr: "(SUM(revenue_minor) - SUM(cogs_minor))"
  - name: pnl_minor
    expr: "((SUM(revenue_minor) - SUM(cogs_minor)) - SUM(opex_minor))"
  - name: gross_margin_bps
    expr: "CASE WHEN SUM(revenue_minor) > 0 THEN ((SUM(revenue_minor) - SUM(cogs_minor)) * 10000L) DIV SUM(revenue_minor) END"
$$
