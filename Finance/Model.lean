import Lean
import Std.Time

namespace Finance

open Lean Std.Time

inductive Account where
  | cash | receivables | payable | revenue | cogs | opex
  deriving DecidableEq, Repr

def Account.code : Account → String
  | .cash => "1000"
  | .receivables => "1200"
  | .payable => "2100"
  | .revenue => "4000"
  | .cogs => "5000"
  | .opex => "6000"

def accounts : List Account := [.cash, .receivables, .payable, .revenue, .cogs, .opex]

structure Event where
  event_id : String
  day : String
  product : String
  kind : String
  quantity : Int
  deriving FromJson

structure EntryRule where
  debit : Account
  credit : Account
  rate : Nat

structure ProductRules where
  product : String
  price : Nat
  unitCost : Nat

def tariffs : List ProductRules := [⟨"api", 125, 45⟩, ⟨"storage", 170, 65⟩]

def ProductRules.entries (tariff : ProductRules) : List (String × List EntryRule) :=
  [("usage", [⟨.receivables, .revenue, tariff.price⟩, ⟨.cogs, .payable, tariff.unitCost⟩]),
   ("refund", [⟨.revenue, .receivables, tariff.price⟩]),
   ("payment", [⟨.cash, .receivables, 1⟩]),
   ("overhead", [⟨.opex, .cash, 1⟩])]

def rulesFor (e : Event) : List EntryRule :=
  ((tariffs.find? (·.product == e.product)).bind fun tariff =>
    (tariff.entries.find? (·.1 == e.kind)).map Prod.snd).getD []

structure Posting where
  event_id : String
  entry_no : Nat
  day : String
  product : String
  account : String
  debit_minor : Int
  credit_minor : Int
  deriving FromJson, ToJson, DecidableEq

structure Leg where
  number : Nat
  account : Account
  debitRate : Nat
  creditRate : Nat

def EntryRule.legs (rule : EntryRule) (index : Nat) : List Leg :=
  [⟨2 * index + 1, rule.debit, rule.rate, 0⟩, ⟨2 * index + 2, rule.credit, 0, rule.rate⟩]

def EntryRule.post (rule : EntryRule) (e : Event) (index : Nat) : List Posting :=
  (rule.legs index).map fun leg =>
    ⟨e.event_id, leg.number, e.day, e.product, leg.account.code,
      e.quantity * (leg.debitRate : Int), e.quantity * (leg.creditRate : Int)⟩

def bill (e : Event) : List Posting :=
  (rulesFor e).zipIdx.flatMap fun (rule, index) => rule.post e index

def debits (rows : List Posting) : Int := (rows.map (·.debit_minor)).sum
def credits (rows : List Posting) : Int := (rows.map (·.credit_minor)).sum

theorem rule_balanced (rule : EntryRule) (e : Event) (index : Nat) :
    debits (rule.post e index) = credits (rule.post e index) := by
  simp [debits, credits, EntryRule.post, EntryRule.legs]

theorem event_balanced (e : Event) : debits (bill e) = credits (bill e) := by
  unfold bill
  induction (rulesFor e).zipIdx with
  | nil => rfl
  | cons pair rest ih =>
    simp only [List.flatMap_cons, debits, credits, List.map_append, List.sum_append] at *
    have h := rule_balanced pair.1 e pair.2
    unfold debits credits at h
    omega

theorem ledger_balanced (events : List Event) :
    debits (events.flatMap bill) = credits (events.flatMap bill) := by
  induction events with
  | nil => rfl
  | cons e rest ih =>
    have h := event_balanced e
    simp only [List.flatMap_cons, debits, credits, List.map_append, List.sum_append] at *
    omega

theorem tariff_rules_positive :
    tariffs.all (fun tariff => tariff.entries.all fun (_, rules) =>
      rules.all fun rule => 0 < rule.rate) = true := by decide

/-- The same expressions are evaluated over integers in Lean and rendered into Spark SQL. -/
inductive Expr (Field : Type) where
  | field (name : Field)
  | add (left right : Expr Field)
  | sub (left right : Expr Field)

def Expr.eval (env : Field → Int) : Expr Field → Int
  | .field name => env name
  | .add a b => a.eval env + b.eval env
  | .sub a b => a.eval env - b.eval env

def Expr.sql (env : Field → String) : Expr Field → String
  | .field name => env name
  | .add a b => s!"({a.sql env} + {b.sql env})"
  | .sub a b => s!"({a.sql env} - {b.sql env})"

inductive BalanceField where
  | opening | debit | credit | net

def netMovement : Expr BalanceField := .sub (.field .debit) (.field .credit)
def closingBalance : Expr BalanceField := .add (.field .opening) (.field .net)

def balanceStep (opening debit credit : Int) : Int × Int :=
  let net := netMovement.eval fun
    | .debit => debit
    | .credit => credit
    | _ => 0
  (net, closingBalance.eval fun
    | .net => net
    | .opening => opening
    | _ => 0)

theorem closing_reconciles (opening debit credit : Int) :
    (balanceStep opening debit credit).2 + credit = opening + debit := by
  simp [balanceStep, closingBalance, netMovement, Expr.eval]
  omega

theorem closing_over_period (opening : Int) (turnovers : List (Int × Int)) :
    turnovers.foldl (fun balance (debit, credit) => (balanceStep balance debit credit).2) opening =
      opening + (turnovers.map Prod.fst).sum - (turnovers.map Prod.snd).sum := by
  induction turnovers generalizing opening with
  | nil => simp
  | cons day rest ih =>
    simp only [List.foldl_cons, List.map_cons, List.sum_cons]
    rw [ih]
    have h := closing_reconciles opening day.1 day.2
    omega

structure Balance where
  day : String
  product : String
  account : String
  opening_minor : Int
  debit_minor : Int
  credit_minor : Int
  net_minor : Int
  closing_minor : Int
  deriving FromJson, ToJson, DecidableEq

def dayText (day : Int) : String := (PlainDate.ofEpochDay (.ofInt day)).toSQLDateString

def inputDay (e : Event) : Except String Int := do
  let .ok date := PlainDate.fromSQLDateString e.day
    | throw s!"{e.event_id}: invalid day {e.day}"
  unless e.day.length == 10 && date.toSQLDateString == e.day && date.year > 0 do
    throw s!"{e.event_id}: expected a canonical yyyy-MM-dd date"
  return date.toEpochDay.toInt

def validateEvents (events : List Event) : Except String (List Int) := do
  if events.isEmpty then throw "events: expected at least one product event"
  let mut seen : Std.HashSet String := {}
  let mut days := []
  for e in events do
    if e.event_id.trimAscii.isEmpty || seen.contains e.event_id then
      throw s!"events: empty or duplicate event_id {e.event_id}"
    if e.quantity <= 0 || e.quantity > 9223372036854775807 then
      throw s!"{e.event_id}: quantity must be a positive Spark BIGINT"
    if (rulesFor e).isEmpty then
      throw s!"{e.event_id}: no billing rule for {e.product}/{e.kind}"
    days := (← inputDay e) :: days
    seen := seen.insert e.event_id
  return days.reverse

def calendar (days : List Int) : List String :=
  match days with
  | [] => []
  | first :: rest =>
    let lo := rest.foldl min first
    let hi := rest.foldl max first
    (List.range (hi - lo + 1).toNat).map fun i => dayText (lo + Int.ofNat i)

def products (events : List Event) : List String :=
  (events.map (·.product)).eraseDups

def balances (days products : List String) (postings : List Posting) : List Balance := Id.run do
  let mut result := []
  for product in products do
    for account in accounts do
      let mut opening := 0
      for day in days do
        let rows := postings.filter fun p =>
          p.day == day && p.product == product && p.account == account.code
        let debit := debits rows
        let credit := credits rows
        let (net, closing) := balanceStep opening debit credit
        result := ⟨day, product, account.code, opening, debit, credit, net, closing⟩ :: result
        opening := closing
  return result.reverse

inductive PnlField where
  | revenue | cogs | opex

def PnlField.column : PnlField → String
  | .revenue => "revenue_minor"
  | .cogs => "cogs_minor"
  | .opex => "opex_minor"

def grossMargin : Expr PnlField := .sub (.field .revenue) (.field .cogs)
def operatingPnl : Expr PnlField := .sub grossMargin (.field .opex)
def basisPoints : Int := 10000

structure Amounts where
  revenue : Int
  cogs : Int
  opex : Int

def Amounts.get (a : Amounts) : PnlField → Int
  | .revenue => a.revenue
  | .cogs => a.cogs
  | .opex => a.opex

def Amounts.add (a b : Amounts) : Amounts :=
  ⟨a.revenue + b.revenue, a.cogs + b.cogs, a.opex + b.opex⟩

def marginBps (a : Amounts) : Option Int :=
  if a.revenue > 0 then some ((grossMargin.eval a.get * basisPoints).tdiv a.revenue)
  else none

theorem pnl_reconciles (a : Amounts) :
    operatingPnl.eval a.get + a.opex = grossMargin.eval a.get := by
  simp [operatingPnl, Expr.eval, Amounts.get]

theorem pnl_additive (a b : Amounts) :
    operatingPnl.eval (a.add b).get = operatingPnl.eval a.get + operatingPnl.eval b.get := by
  simp [operatingPnl, grossMargin, Expr.eval, Amounts.get, Amounts.add]
  omega

theorem margin_additive (a b : Amounts) :
    grossMargin.eval (a.add b).get = grossMargin.eval a.get + grossMargin.eval b.get := by
  simp [grossMargin, Expr.eval, Amounts.get, Amounts.add]
  omega

theorem margin_rate_undefined (a : Amounts) (h : a.revenue ≤ 0) : marginBps a = none := by
  simp [marginBps, Int.not_lt.mpr h]

structure PnlRow where
  period : String
  product : Option String
  revenue_minor : Int
  cogs_minor : Int
  opex_minor : Int
  gross_margin_minor : Int
  pnl_minor : Int
  gross_margin_bps : Option Int
  deriving FromJson, ToJson, DecidableEq

def pnlRow (period : String) (product : Option String) (a : Amounts) : PnlRow :=
  ⟨period, product, a.revenue, a.cogs, a.opex, grossMargin.eval a.get,
    operatingPnl.eval a.get, marginBps a⟩

def pnlFields : List PnlField := [.revenue, .cogs, .opex]

def PnlField.rule : PnlField → Account × Int
  | .revenue => (.revenue, -1)
  | .cogs => (.cogs, 1)
  | .opex => (.opex, 1)

def dailyPnl (days products : List String) (rows : List Balance) : List PnlRow :=
  days.flatMap fun day => products.map fun product =>
    let sameDay := rows.filter fun row => row.day == day && row.product == product
    let amount (field : PnlField) :=
      let (account, sign) := field.rule
      ((sameDay.filter (·.account == account.code)).map (·.net_minor)).sum * sign
    pnlRow day (some product) ⟨amount .revenue, amount .cogs, amount .opex⟩

def monthOf (day : String) : String := String.ofList (day.toList.take 7)

def monthlyPnl (byProduct : Bool) (days products : List String) (daily : List PnlRow) :
    List PnlRow :=
  let months := (days.map monthOf).eraseDups
  let groups := if byProduct then products.map some else [none]
  months.flatMap fun month => groups.map fun product =>
    let rows := daily.filter fun row =>
      monthOf row.period == month && (!byProduct || row.product == product)
    let sum := rows.foldl (fun acc r => acc.add ⟨r.revenue_minor, r.cogs_minor, r.opex_minor⟩)
      ⟨0, 0, 0⟩
    pnlRow month product sum

end Finance
