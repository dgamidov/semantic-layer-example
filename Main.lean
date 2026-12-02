import Finance

open Lean Finance

abbrev Path := System.FilePath

structure Snapshot where
  postings : List Posting
  trial_balance : List Balance
  daily_pnl : List PnlRow
  monthly_product_pnl : List PnlRow
  monthly_company_pnl : List PnlRow
  monthly_product_metrics : List PnlRow
  monthly_company_metrics : List PnlRow
  deriving FromJson

structure MonthlyMargin where
  period : String
  gross_margin_bps : Option Int
  deriving FromJson, ToJson, DecidableEq

structure QuerySnapshot where
  daily_pnl : List PnlRow
  result : List Json
  deriving FromJson

def loadEvents (path : Path) : IO (List Event) := do
  let lines ← IO.FS.lines path
  let mut events := []
  for (line, idx) in lines.toList.zipIdx do
    unless line.trimAscii.isEmpty do
      match Json.parse line >>= fromJson? with
      | .ok event => events := event :: events
      | .error msg => throw (IO.userError s!"{path}:{idx + 1}: {msg}")
  return events.reverse

def ioOfExcept (result : Except String α) : IO α :=
  match result with
  | .ok value => pure value
  | .error msg => throw (IO.userError msg)

def rowText [ToJson α] (row : α) : String := (toJson row).compress

/-- Success carries a proof that the actual rows are exactly the expected multiset. -/
def checkRows [ToJson α] [DecidableEq α] (stage : String) (actual expected : List α)
    (sortKey : α → String := rowText) :
    Except String (PLift (actual.Perm expected)) := do
  let le (a b : α) : Bool := decide (sortKey a ≤ sortKey b)
  let observed := actual.mergeSort le
  let predicted := expected.mergeSort le
  if equal : observed = predicted then
    have perm : actual.Perm expected := by
      have h : actual.Perm observed := (List.mergeSort_perm actual le).symm
      rw [equal] at h
      exact h.trans (List.mergeSort_perm expected le)
    return ⟨perm⟩
  if actual.length != expected.length then
    throw s!"{stage}: expected {expected.length} rows, observed {actual.length}"
  for (a, e) in observed.zip predicted do
    if a ≠ e then
      throw s!"{stage}: row mismatch\nexpected {rowText e}\nobserved {rowText a}"
  throw s!"{stage}: rows differ"

def verifyData (events : List Event) (snapshot : Snapshot) : Except String Unit := do
  let days := calendar (← validateEvents events)
  let activeProducts := products events
  let postings := events.flatMap bill
  let trialBalance := balances days activeProducts postings
  let daily := dailyPnl days activeProducts trialBalance
  let monthlyProducts := monthlyPnl true days activeProducts daily
  let monthlyCompany := monthlyPnl false days activeProducts daily
  let _ ← checkRows "L1 postings" snapshot.postings postings
  let _ ← checkRows "L2 trial balance" snapshot.trial_balance trialBalance
  let _ ← checkRows "L3 daily P&L" snapshot.daily_pnl daily
  let _ ← checkRows "L3 monthly product P&L" snapshot.monthly_product_pnl monthlyProducts
  let _ ← checkRows "L3 monthly company P&L" snapshot.monthly_company_pnl monthlyCompany
  let _ ← checkRows "semantic layer, by month and product" snapshot.monthly_product_metrics monthlyProducts
  let _ ← checkRows "semantic layer, by month" snapshot.monthly_company_metrics monthlyCompany

def verifyQuery (snapshot : QuerySnapshot) : Except String Unit := do
  let actual ← snapshot.result.mapM fun row =>
    (fromJson? row : Except String MonthlyMargin).mapError fun error =>
      s!"[MONTHLY_MARGIN_COLUMNS] period must be a string and gross_margin_bps an integer or NULL. \
        {error}\nobserved {row.compress}"
  let days := snapshot.daily_pnl.map (·.period)
  let company := monthlyPnl false days [] snapshot.daily_pnl
  let expected := company.map fun row => MonthlyMargin.mk row.period row.gross_margin_bps
  let _ ← checkRows "[MONTHLY_MARGIN_GRAIN] Return one row for each month in daily_pnl"
    (actual.map (·.period)) (expected.map (·.period))
  let formula := marginRateSql fun field => s!"SUM({field.column})"
  let rule := s!"[MONTHLY_MARGIN_RATE] Compute gross_margin_bps from monthly revenue and COGS totals. \
    Expected expression: {formula}"
  let _ ← checkRows rule actual expected (sortKey := (·.period))

def generateSql (dir : Path) : IO Unit := do
  IO.FS.createDirAll dir
  for (name, expected) in sqlFiles do
    IO.FS.writeFile (dir / name) expected
  IO.println s!"Generated {sqlFiles.length} Spark SQL files in {dir}"

def verifySql (dir : Path) : IO Unit := do
  for (name, expected) in sqlFiles do
    let path := dir / name
    unless (← IO.FS.readBinFile path) == expected.toUTF8 do
      throw (IO.userError s!"SQL drift in {path}. Run mise run generate-sql after editing the Lean contract.")
  IO.println s!"Lean contract matched all {sqlFiles.length} Spark SQL files"

def run : List String → IO Unit
  | ["generate-sql"] => generateSql "sql"
  | ["generate-sql", dir] => generateSql dir
  | ["verify-sql"] => verifySql "sql"
  | ["verify-sql", dir] => verifySql dir
  | ["verify-events", path] => do
    let events ← loadEvents path
    let _ ← ioOfExcept (validateEvents events)
    IO.println s!"Lean validated {events.length} product events"
  | ["verify-data", eventsFile, snapshotFile] => do
    let events ← loadEvents eventsFile
    let raw ← IO.FS.readFile snapshotFile
    let snapshot : Snapshot ← ioOfExcept (Json.parse raw >>= fromJson?)
    ioOfExcept (verifyData events snapshot)
    IO.println s!"Lean verified {events.length} events, {snapshot.postings.length} postings, \
      {snapshot.trial_balance.length} balances, {snapshot.daily_pnl.length} daily P&L rows, \
      {snapshot.monthly_product_pnl.length} monthly product P&L rows, \
      {snapshot.monthly_company_pnl.length} monthly company P&L rows and both semantic queries"
  | ["verify-query", snapshotFile] => do
    let raw ← IO.FS.readFile snapshotFile
    let snapshot : QuerySnapshot ← ioOfExcept (Json.parse raw >>= fromJson?)
    ioOfExcept (verifyQuery snapshot)
    IO.println s!"Lean verified {snapshot.result.length} monthly company gross margin rows"
  | _ => throw (IO.userError
    "usage: finance generate-sql [dir] | verify-sql [dir] | verify-events <events.jsonl> | verify-data <events.jsonl> <snapshot.json> | verify-query <snapshot.json>")

def main (args : List String) : IO UInt32 := do
  try
    run args
    return 0
  catch error =>
    IO.eprintln s!"Verification failed: {error}"
    return 1
