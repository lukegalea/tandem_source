# TandemSource

[![CI](https://github.com/lukegalea/tandem_source/actions/workflows/ci.yml/badge.svg)](https://github.com/lukegalea/tandem_source/actions/workflows/ci.yml)

An Elixir client and decoder for **Tandem Source**, the cloud that holds a Tandem
t:slim X2 insulin pump's data: continuous glucose readings, basal rates, boluses.

- A **client** that signs in, holds the token, and reads the pump's event log.
- A **decoder** that turns the log's JSON events into typed structs with real UTC
  instants, exact `Decimal` insulin rates, and typed errors instead of guesses.

The decoder is pure: give it a saved response and a time zone and it needs no
network and no account.

> **Read [NOTICE.md](NOTICE.md) first.** This is not made or endorsed by Tandem. It
> is not a medical device and must not be used to make a dosing decision.

## What this is, and is not

Tandem publishes no API. This package does what Tandem's own web app does, as the
open-source [tconnectsync](https://github.com/jwoglom/tconnectsync) project
documents it. That has three consequences.

1. **It can stop working without notice.** When Tandem changes its sign-in or its
   endpoints, a call fails with a typed error that names the step. The place to look
   for the fix is tconnectsync.
2. **You sign in as a person.** There is no API key. Use only an account you own or
   are authorised to use, and check that Tandem's terms allow it.
3. **A failed sign-in costs you.** Tandem can lock an account that fails to sign in
   repeatedly. `TandemSource.Session` therefore tries once, then refuses to try again
   for 15 minutes.

This is a **reader**. There is no write API into a pump, and nothing here pretends
otherwise.

### What is decoded today

| Event code | Module | What it is |
|---|---|---|
| `399` | `TandemSource.Events.CgmReading` | A CGM reading (the G7 sensor) |
| `279` | `TandemSource.Events.BasalDelivery` | A change in the basal rate |

Every other event code comes back in `skipped`, counted, never silently dropped.
Boluses, alerts, user modes and cartridge changes are next.

## Installation

```elixir
def deps do
  [{:tandem_source, github: "lukegalea/tandem_source"}]
end
```

The decoder needs a time-zone database to turn a wall clock into UTC. Elixir's default
one knows only `Etc/UTC`. Add [`tz`](https://hex.pm/packages/tz) or `tzdata` and
configure it:

```elixir
config :elixir, :time_zone_database, Tz.TimeZoneDatabase
```

Without one, every conversion returns `{:error, :no_time_zone_database}`.

## Decode a saved response

```elixir
logs = Jason.decode!(File.read!("pump_logs.json"))

report = TandemSource.decode_events(logs, "America/Toronto")

report.decoded   #=> [%TandemSource.Events.CgmReading{glucose_mg_dl: 112, ...}, ...]
report.errors    #=> [{{1, 4521}, {:unknown_status, 9}}]   # sequence, reason
report.skipped   #=> %{20 => 54, 229 => 8}                 # events of codes not decoded
```

A bad event never hides the good ones around it, and nothing disappears: every event
is in exactly one of the three.

## Read from Tandem

Start one session under your supervisor. Settings are a **function**, called on every
ask, so a rotated password needs no restart and nothing is read at compile time:

```elixir
children = [
  {TandemSource.Session,
   settings: fn ->
     [email: System.fetch_env!("TANDEM_EMAIL"), password: System.fetch_env!("TANDEM_PASSWORD")]
   end}
]
```

```elixir
{:ok, %{pumper_id: pumper_id}} = TandemSource.Session.token()
{:ok, %{"pumps" => pumps}} = TandemSource.Api.pumper(pumper_id)

# An account can have several pumps; the current one uploaded last.
pump = Enum.max_by(pumps, & &1["maxDateOfEvents"])

{:ok, logs} =
  TandemSource.Api.pump_logs_between(
    pump["assignmentId"],
    pumper_id,
    ~D[2026-12-01],
    ~D[2026-12-15],
    TandemSource.decodable_codes()
  )

TandemSource.decode_events(logs, "America/Toronto")
```

`pump_logs_between/6` pages a long range, because Tandem caps a window at about four
weeks, and keeps an event repeated at a window edge once.

Errors are plain tuples: `:not_configured`, `:login_cooling_down`,
`{:login_failed, step, status}`, `{:http, status}`, `{:rate_limited, ms}`,
`:transport`. **No error ever contains a token, a password, an email, a body or a
header.**

## The things that will bite you

These are the reasons the decoder is stricter than it needs to look.

**The clock is the pump's wall clock, and Tandem's UTC field is not UTC.** Every
event timestamp is the pump's local wall time with no zone. Tandem also sends
`estimatedDateTime`, which is the same wall-clock value with a `Z` on the end. It looks
like UTC and is not: for a pump in Toronto in winter it is five hours early.
`TandemSource` never reads it. You must say what zone the wearer lives in, and a
value that appears to carry a zone is refused.

**A wall clock can happen twice, or never.** When clocks go back, one hour happens
twice. The first is taken, and the result says it was `:ambiguous`. When they go
forward, an hour never happens, and a reading stamped in it is
`{:error, :nonexistent_local_time}`. No reading is invented for it.

**A CGM reading's time is the sensor's, not the pump's.** The pump can log a reading
long after it was measured, when it backfills after a Bluetooth gap. A reading is
placed at its own `egvTimeStamp`, not at the moment the pump wrote it down.

**Readings outside 40 to 400 mg/dL are sentinels.** Like Tandem's web app, values
below 40 and above 400, and anything Tandem marks special low or high, are `39` and
`401` in `glucose_mg_dl`. The sensor's own number stays in `raw_mg_dl`. A status of "do
not show" gives no number at all.

**Insulin rates are `Decimal`.** Tandem sends milliunits per hour as an integer. A float
would turn 1.19 into 1.1900000000000002 on the way to a database column.

**A rate lasts until the next one.** A basal event says what the rate became, not for
how long. `BasalDelivery.with_durations/2` fills the gap to the next event. The last
event's duration is `nil` unless you pass the end of the period you know the data
covers.

**The cloud runs behind the pump.** `lastUploadDate` is when the pump's data last
reached Tandem, and the newest event can be hours older than the pump's own screen. A
gap in the cloud is usually a delay, and it can heal later. Check `maxDateOfEvents`
before treating an absence as data.

## Development

Everything runs under [devenv](https://devenv.sh). One command is the whole gate, and
it is what CI runs:

```sh
devenv shell -- check
```

That is `mix format --check-formatted`, a forced compile with warnings as errors,
`credo --strict`, the tests, dialyzer and the docs build. `mix precommit` is the quick
loop and rewrites rather than only checks.

The tests use only synthetic data, and no network. `TandemSource.Test.FakeTandem` plays
Tandem's sign-in and API.

**Never commit real pump data.** `.gitignore` excludes `*.snapshot.json` and
`/snapshots/` for the case where you save a response to compare against. Save it
outside the repository when you can.

## Licence

MIT. See [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md).
