defmodule TandemSource.TimeTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias TandemSource.Time

  describe "from_tandem_seconds/1" do
    test "counts from 2008-01-01 00:00:00, with no zone" do
      assert Time.from_tandem_seconds(0) == ~N[2008-01-01 00:00:00]
      assert Time.from_tandem_seconds(86_400) == ~N[2008-01-02 00:00:00]
      assert Time.from_tandem_seconds(1_000_000_000) == ~N[2039-09-09 01:46:40]
    end

    test "is the inverse of the test helper's own conversion" do
      naive = ~N[2026-12-13 09:15:30]
      seconds = NaiveDateTime.diff(naive, Time.tandem_epoch(), :second)
      assert Time.from_tandem_seconds(seconds) == naive
    end
  end

  describe "parse_pump_time/1" do
    test "accepts a wall-clock value" do
      assert {:ok, ~N[2026-12-09 00:03:32]} = Time.parse_pump_time("2026-12-09T00:03:32")
    end

    test "refuses a value that carries a zone: that is the estimatedDateTime trap" do
      for value <- [
            "2026-12-09T00:03:32Z",
            "2026-12-09T00:03:32+00:00",
            "2026-12-09T00:03:32-0500"
          ] do
        assert {:error, :bad_timestamp} = Time.parse_pump_time(value), "accepted #{value}"
      end
    end

    test "refuses what is not a timestamp" do
      for value <- [nil, 12, "", "yesterday", "2026-13-40T00:00:00"] do
        assert {:error, :bad_timestamp} = Time.parse_pump_time(value)
      end
    end
  end

  describe "local_to_utc/2" do
    test "winter Toronto is five hours behind UTC" do
      assert {:ok, utc, :unique} = Time.local_to_utc(~N[2026-12-09 00:03:32], "America/Toronto")
      assert utc == ~U[2026-12-09 05:03:32Z]
    end

    test "summer Toronto is four hours behind UTC" do
      assert {:ok, ~U[2026-07-01 16:00:00Z], :unique} =
               Time.local_to_utc(~N[2026-07-01 12:00:00], "America/Toronto")
    end

    test "the hour the clocks go back happens twice; the first is taken, and it is said so" do
      # 2026-11-01 01:30 in Toronto happens at 05:30Z (EDT) and again at 06:30Z (EST).
      assert {:ok, ~U[2026-11-01 05:30:00Z], :ambiguous} =
               Time.local_to_utc(~N[2026-11-01 01:30:00], "America/Toronto")
    end

    test "the hour the clocks jump over never happens, and no instant is invented" do
      # 2026-03-08 02:30 in Toronto does not exist.
      assert {:error, :nonexistent_local_time} =
               Time.local_to_utc(~N[2026-03-08 02:30:00], "America/Toronto")
    end

    test "an unknown zone is refused" do
      assert {:error, :unknown_time_zone} =
               Time.local_to_utc(~N[2026-12-09 00:00:00], "Mars/Olympus")
    end

    test "the zone changes the answer: a reading is never read as UTC by default" do
      naive = ~N[2026-12-09 12:00:00]
      {:ok, toronto, _} = Time.local_to_utc(naive, "America/Toronto")
      {:ok, utc, _} = Time.local_to_utc(naive, "Etc/UTC")
      {:ok, london, _} = Time.local_to_utc(naive, "Europe/London")

      assert DateTime.diff(toronto, utc) == 5 * 3600
      assert DateTime.diff(london, utc) == 0
    end

    property "every wall clock that exists converts, and converts back to itself" do
      check all(
              seconds <- StreamData.integer(0..600_000_000),
              zone <-
                StreamData.member_of(["America/Toronto", "Europe/London", "Australia/Sydney"])
            ) do
        naive = Time.from_tandem_seconds(seconds)

        case Time.local_to_utc(naive, zone) do
          {:ok, utc, _how} ->
            back = utc |> DateTime.shift_zone!(zone) |> DateTime.to_naive()
            assert back == naive

          {:error, :nonexistent_local_time} ->
            # a spring-forward gap: the only legitimate refusal
            assert {:gap, _, _} = DateTime.from_naive(naive, zone)
        end
      end
    end
  end
end
