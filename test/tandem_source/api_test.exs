defmodule TandemSource.ApiTest do
  use ExUnit.Case, async: false

  alias TandemSource.{Api, Session}
  alias TandemSource.Test.{Events, FakeTandem}

  setup {Req.Test, :set_req_test_to_shared}

  setup do
    calls = FakeTandem.start()
    name = :"api_session_#{System.unique_integer([:positive])}"

    start_supervised!(
      {Session,
       name: name,
       settings: fn ->
         [
           email: "patient@example.test",
           password: "pw-for-tests-only",
           req_options: [plug: {Req.Test, FakeTandem}]
         ]
       end}
    )

    {:ok, calls: calls, opts: [session: name, req_options: [plug: {Req.Test, FakeTandem}]]}
  end

  defp api_call(calls, path_prefix),
    do: calls |> FakeTandem.calls() |> Enum.filter(&String.starts_with?(&1.path, path_prefix))

  test "pumper/2 sends the bearer and the headers Tandem's firewall requires", %{
    calls: calls,
    opts: opts
  } do
    FakeTandem.stub()

    assert {:ok, %{"pumps" => [%{"assignmentId" => _}]}} =
             Api.pumper(FakeTandem.pumper_id(), opts)

    [request] = api_call(calls, "/api/reports/bff/pumper/")
    assert request.authorization == "Bearer access-1"
    assert request.origin == "https://source.tandemdiabetes.com"
    assert request.referer == "https://source.tandemdiabetes.com/"
  end

  test "pump_logs/6 sends the window and joins the codes with one unencoded comma", %{
    calls: calls,
    opts: opts
  } do
    FakeTandem.stub()

    assert {:ok, %{"events" => [], "clockChanges" => []}} =
             Api.pump_logs(
               FakeTandem.assignment_id(),
               FakeTandem.pumper_id(),
               ~D[2026-12-13],
               ~D[2026-12-14],
               [399, 279],
               opts
             )

    [request] = api_call(calls, "/api/reports/bff/pump-logs/")
    assert request.raw_query =~ "eventCodes=399,279"
    assert request.query["pumperId"] == FakeTandem.pumper_id()
    assert request.query["startDate"] == "2026-12-13T00:00:00Z"
    assert request.query["endDate"] == "2026-12-14T23:59:59Z"
  end

  test "a window longer than 27 days is refused before anything is sent", %{
    calls: calls,
    opts: opts
  } do
    FakeTandem.stub()

    assert {:error, :window_too_long} =
             Api.pump_logs(
               FakeTandem.assignment_id(),
               FakeTandem.pumper_id(),
               ~D[2026-01-01],
               ~D[2026-03-01],
               [399],
               opts
             )

    assert FakeTandem.calls(calls) == []
  end

  test "an access token that Tandem rejects is replaced once, and the call retried once", %{
    calls: calls,
    opts: opts
  } do
    {:ok, seen} = Agent.start_link(fn -> 0 end)

    FakeTandem.stub(
      api: fn conn ->
        if Agent.get_and_update(seen, &{&1, &1 + 1}) == 0,
          do: Plug.Conn.resp(conn, 401, ""),
          else: Req.Test.json(conn, %{"pumps" => []})
      end
    )

    assert {:ok, %{"pumps" => []}} = Api.pumper(FakeTandem.pumper_id(), opts)

    tokens = calls |> api_call("/api/reports/bff/pumper/") |> Enum.map(& &1.authorization)
    assert tokens == ["Bearer access-1", "Bearer access-2"]
  end

  test "a second 401 is returned, not looped on", %{calls: calls, opts: opts} do
    FakeTandem.stub(api: &Plug.Conn.resp(&1, 401, ""))

    assert {:error, {:http, 401}} = Api.pumper(FakeTandem.pumper_id(), opts)
    assert calls |> api_call("/api/reports/bff/pumper/") |> length() == 2
  end

  test "a 429 reports the wait Tandem asked for", %{opts: opts} do
    FakeTandem.stub(
      api: fn conn ->
        conn |> Plug.Conn.put_resp_header("retry-after", "30") |> Plug.Conn.resp(429, "")
      end
    )

    assert {:error, {:rate_limited, 30_000}} = Api.pumper(FakeTandem.pumper_id(), opts)

    FakeTandem.stub(api: &Plug.Conn.resp(&1, 429, ""))
    assert {:error, :rate_limited} = Api.pumper(FakeTandem.pumper_id(), opts)
  end

  test "a failed sign-in is returned and nothing reaches the API", %{calls: calls, opts: opts} do
    FakeTandem.stub(login: {:status, 401, %{}})

    assert {:error, {:login_failed, :login_post, 401}} = Api.pumper(FakeTandem.pumper_id(), opts)
    assert api_call(calls, "/api/reports") == []
  end

  test "a body that is not JSON is a typed error, never a crash", %{opts: opts} do
    FakeTandem.stub(
      api: fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.resp(200, "<html>nope</html>")
      end
    )

    assert {:error, {:http, :unexpected_body}} = Api.pumper(FakeTandem.pumper_id(), opts)
  end

  test "an error never contains the bearer token", %{opts: opts} do
    FakeTandem.stub(api: &Plug.Conn.resp(&1, 500, "access-1 leaked"))
    assert {:error, error} = Api.pumper(FakeTandem.pumper_id(), opts)
    refute inspect(error) =~ "access-1"
  end

  describe "windows/2 and pump_logs_between/6" do
    test "a long range is cut into windows that cover it exactly once" do
      assert Api.windows(~D[2026-01-01], ~D[2026-01-10]) == [{~D[2026-01-01], ~D[2026-01-10]}]

      windows = Api.windows(~D[2026-01-01], ~D[2026-04-01])
      assert hd(windows) |> elem(0) == ~D[2026-01-01]
      assert List.last(windows) |> elem(1) == ~D[2026-04-01]

      for [{_, last}, {next, _}] <- Enum.chunk_every(windows, 2, 1, :discard),
          do: assert(Date.add(last, 1) == next)

      assert Enum.all?(windows, fn {a, b} -> Date.diff(b, a) <= 27 end)
      assert Api.windows(~D[2026-02-01], ~D[2026-01-01]) == []
    end

    test "events repeated at a window edge are kept once", %{opts: opts} do
      edge = Events.cgm(~N[2026-01-28 12:00:00], 100, %{group: 1, number: 99})

      FakeTandem.stub(
        api: fn conn ->
          Req.Test.json(conn, %{
            "events" => [
              edge,
              Events.cgm(~N[2026-01-28 12:05:00], 101, %{
                number: :erlang.unique_integer([:positive])
              })
            ],
            "clockChanges" => []
          })
        end
      )

      assert {:ok, %{"events" => events}} =
               Api.pump_logs_between(
                 FakeTandem.assignment_id(),
                 FakeTandem.pumper_id(),
                 ~D[2026-01-01],
                 ~D[2026-03-01],
                 [399],
                 opts
               )

      assert events |> Enum.filter(&(&1["sequenceNumber"] == 99)) |> length() == 1
    end

    test "it stops at the first error", %{calls: calls, opts: opts} do
      FakeTandem.stub(api: &Plug.Conn.resp(&1, 500, ""))

      assert {:error, {:http, 500}} =
               Api.pump_logs_between(
                 FakeTandem.assignment_id(),
                 FakeTandem.pumper_id(),
                 ~D[2026-01-01],
                 ~D[2026-06-01],
                 [399],
                 opts
               )

      assert calls |> api_call("/api/reports/bff/pump-logs/") |> length() == 1
    end
  end
end
