# Zone names need a time-zone database; Elixir's default knows only Etc/UTC.
Calendar.put_time_zone_database(Tz.TimeZoneDatabase)

ExUnit.start()
