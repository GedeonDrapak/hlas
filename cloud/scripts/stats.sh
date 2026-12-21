#!/usr/bin/env bash
# Hlas Cloud numbers from the live D1 database: funnel, customers, usage.
#   bash cloud/scripts/stats.sh [days]   (default 14)
set -euo pipefail
cd "$(dirname "$0")/.."
DAYS="${1:-14}"
[[ "$DAYS" =~ ^[0-9]+$ ]] || exit 2
q() { npx wrangler d1 execute hlas-cloud --remote --command "$1" 2>/dev/null | python3 -c '
import sys, json
raw = sys.stdin.read(); rows = json.loads(raw[raw.index("["):])[0]["results"]
if not rows: print("  (nothing yet)"); sys.exit()
cols = list(rows[0]); w = [max(len(str(c)), *(len(str(r[c])) for r in rows)) for c in cols]
print("  " + "  ".join(str(c).ljust(x) for c, x in zip(cols, w)))
for r in rows: print("  " + "  ".join(str(r[c]).ljust(x) for c, x in zip(cols, w)))'; }

echo "Funnel, last $DAYS days"
q "SELECT name, SUM(count) AS total FROM events WHERE day >= date('now','-$DAYS days') AND name NOT LIKE '%:%' GROUP BY name ORDER BY total DESC"
echo; echo "Downloads and checkouts by page language"
q "SELECT name, SUM(count) AS total FROM events WHERE day >= date('now','-$DAYS days') AND name LIKE '%:%' GROUP BY name ORDER BY total DESC LIMIT 20"
echo; echo "Customers"
q "SELECT SUM(stripe_customer_id NOT LIKE 'trial_%' AND entitled=1) AS paying, SUM(stripe_customer_id NOT LIKE 'trial_%' AND entitled=0) AS lapsed, SUM(stripe_customer_id LIKE 'trial_%' AND period_end > unixepoch()) AS trials_running, SUM(stripe_customer_id LIKE 'trial_%') AS trials_total FROM customers"
echo; echo "Estimated transcription cost by provider and plan (USD)"
q "SELECT day, provider, tier, requests, round(seconds/3600.0,2) hours, round(seconds/3600.0*CASE provider WHEN 'gemini' THEN 0.245 WHEN 'scribe' THEN 0.25 ELSE 0.04 END,4) usd FROM provider_usage WHERE day>=date('now','-$DAYS days') ORDER BY day DESC"
echo; echo "Cloud activity from successful requests by first UTC day, including trials"
q "WITH active AS (SELECT stripe_customer_id id,day FROM usage WHERE requests>0), firsts AS (SELECT id,min(day) first_day FROM active GROUP BY id) SELECT first_day,COUNT(*) first_use,SUM(EXISTS (SELECT 1 FROM active a WHERE a.id=f.id AND a.day=date(first_day,'+1 day'))) d1,CASE WHEN first_day<date('now','-7 days') THEN SUM(EXISTS (SELECT 1 FROM active a WHERE a.id=f.id AND a.day=date(first_day,'+7 days'))) END d7 FROM firsts f WHERE first_day>=date('now','-$DAYS days') GROUP BY first_day ORDER BY first_day DESC"
echo; echo "Trials and later paid use on the same install (aggregate, not web attribution)"
q "SELECT date(t.created_at,'unixepoch') started, COUNT(*) trials, SUM(EXISTS(SELECT 1 FROM usage u WHERE u.stripe_customer_id=t.customer_id AND u.requests>0)) activated, SUM(EXISTS(SELECT 1 FROM license_devices d JOIN licenses l USING(key_hash) JOIN usage u ON u.stripe_customer_id=l.stripe_customer_id WHERE d.device_hash=t.device_hash AND l.stripe_customer_id NOT LIKE 'trial_%' AND l.created_at>=t.created_at AND u.requests>0)) paid_use FROM trials t WHERE t.created_at>=unixepoch('now','-$DAYS days') GROUP BY started ORDER BY started DESC"
