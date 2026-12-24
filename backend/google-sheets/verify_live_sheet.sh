#!/usr/bin/env bash
set -euo pipefail

# Live verification script for the private IL Timesheet Google Spreadsheet.
# Usage: IL_SPREADSHEET_ID="<your_sheet_id>" bash backend/google-sheets/verify_live_sheet.sh
# Requires authenticated `gsheets` CLI. Never hardcode private Spreadsheet IDs here.

SHEET_ID="${IL_SPREADSHEET_ID:-}"
if [[ -z "$SHEET_ID" ]]; then
  echo "ERROR: Set IL_SPREADSHEET_ID environment variable." >&2
  exit 1
fi

echo "==> 1. Verifying spreadsheet settings (locale & timezone)..."
gsheets readonly get-settings "$SHEET_ID" --json

echo "==> 2. Verifying required tabs exist..."
SHEETS_JSON="$(gsheets readonly list-sheets "$SHEET_ID" --json)"
echo "$SHEETS_JSON"
for tab in "Chấm công tuần" "Báo cáo tuần" "_Workers" "_Equipment" "_EquipmentAssignments" "_Sites" "_Sessions" "_Payments" "_Settings" "_AuditLog"; do
  if ! grep -q "\"$tab\"" <<< "$SHEETS_JSON"; then
    echo "ERROR: Missing required tab: $tab" >&2
    exit 1
  fi
done
echo "All 10 required tabs present."

echo "==> 3. Verifying default payroll rule in _Settings..."
gsheets readonly read "$SHEET_ID" "'_Settings'!A1:I2" --json

echo "==> 4. Verifying unauthorized/unauthenticated access is rejected (HTTP 401/403)..."
STATUS="$(curl -s -o /dev/null -w "%{http_code}" "https://sheets.googleapis.com/v4/spreadsheets/$SHEET_ID")"
echo "Unauthenticated HTTP status: $STATUS"
if [[ "$STATUS" != "401" && "$STATUS" != "403" ]]; then
  echo "ERROR: Expected HTTP 401 or 403 for unauthenticated access, got $STATUS" >&2
  exit 1
fi

echo "==> SUCCESS: Live Google Sheets backend verified!"
