SELECT date_format(period, 'yyyy-MM') AS period,
       CASE WHEN SUM(revenue_minor) > 0
         THEN ((SUM(revenue_minor) - SUM(cogs_minor)) * 10000L) DIV SUM(revenue_minor)
       END AS gross_margin_bps
FROM daily_pnl
GROUP BY date_format(period, 'yyyy-MM');
