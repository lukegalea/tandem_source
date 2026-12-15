# Changelog

## [Unreleased]

- `TandemSource.Session`, `.Login`, `.CookieJar`, `.Api`: sign in to Tandem
  Source, hold the token under one process, and read the pump list and a pump's
  decoded event log.
- `TandemSource.Events.CgmReading` (event code 399) and
  `TandemSource.Events.BasalDelivery` (code 279): typed decoders with UTC
  instants.
- `TandemSource.Time`: pump wall clock to UTC, with `estimatedDateTime` refused.
