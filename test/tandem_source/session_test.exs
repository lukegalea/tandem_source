defmodule TandemSource.SessionTest do
  use ExUnit.Case, async: false

  alias TandemSource.Session
  alias TandemSource.Test.FakeTandem

  setup {Req.Test, :set_req_test_to_shared}

  setup context do
    calls = FakeTandem.start()
    {:ok, agent} = Agent.start_link(fn -> base_settings() end)
    name = :"session_#{System.unique_integer([:positive])}"
    start_supervised!({Session, name: name, settings: fn -> Agent.get(agent, & &1) end})
    {:ok, calls: calls, settings: agent, session: name, context: context}
  end

  defp base_settings,
    do: [
      email: "patient@example.test",
      password: "pw-for-tests-only",
      cooldown_s: 900,
      req_options: [plug: {Req.Test, FakeTandem}]
    ]

  defp logins(calls),
    do: calls |> FakeTandem.calls() |> Enum.count(&(&1.path == "/accounts/api/login"))

  test "concurrent callers share one login", %{calls: calls, session: session} do
    FakeTandem.stub(delay: 50)

    results =
      1..8
      |> Task.async_stream(fn _ -> Session.token(session) end, timeout: 10_000)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(results, &match?({:ok, %{access_token: "access-1"}}, &1))
    assert logins(calls) == 1
  end

  test "a token with under five minutes left is replaced; one with more is reused", %{
    calls: calls,
    session: session
  } do
    FakeTandem.stub(expires_in: 200)
    assert {:ok, %{access_token: "access-1"}} = Session.token(session)
    assert {:ok, %{access_token: "access-2"}} = Session.token(session)

    Session.reset(session)
    Agent.update(calls, fn _ -> [] end)
    FakeTandem.stub(expires_in: 3_600)
    assert {:ok, _} = Session.token(session)
    assert {:ok, _} = Session.token(session)
    assert logins(calls) == 1
  end

  test "after a failed login every ask is refused for the cool-down and sends nothing", %{
    calls: calls,
    session: session
  } do
    FakeTandem.stub(login: {:status, 401, %{}})

    assert {:error, {:login_failed, :login_post, 401}} = Session.token(session)
    sent = Agent.get(calls, &length/1)

    for _ <- 1..5, do: assert({:error, :login_cooling_down} = Session.token(session))
    assert Agent.get(calls, &length/1) == sent
  end

  test "the cool-down ends: a zero cool-down tries again", %{settings: settings, session: session} do
    FakeTandem.stub(login: {:status, 401, %{}})
    Agent.update(settings, &Keyword.put(&1, :cooldown_s, 0))

    assert {:error, {:login_failed, :login_post, 401}} = Session.token(session)
    assert {:error, {:login_failed, :login_post, 401}} = Session.token(session)

    FakeTandem.stub()
    assert {:ok, _} = Session.token(session)
  end

  test "reset forgets a cool-down", %{session: session} do
    FakeTandem.stub(login: {:status, 401, %{}})
    assert {:error, {:login_failed, _, _}} = Session.token(session)
    assert {:error, :login_cooling_down} = Session.token(session)

    FakeTandem.stub()
    Session.reset(session)
    assert {:ok, _} = Session.token(session)
  end

  test "unset or empty credentials send nothing", %{
    calls: calls,
    settings: settings,
    session: session
  } do
    FakeTandem.stub()

    for creds <- [
          [],
          [email: "a@b.test"],
          [email: "", password: "x"],
          [email: "a@b.test", password: ""]
        ] do
      Agent.update(settings, fn _ -> creds end)
      assert {:error, :not_configured} = Session.token(session)
    end

    assert FakeTandem.calls(calls) == []
  end

  test "settings are read on every ask, so a rotated credential needs no restart", %{
    settings: settings,
    session: session
  } do
    FakeTandem.stub()
    assert {:ok, _} = Session.token(session)

    Agent.update(settings, &Keyword.put(&1, :password, ""))
    assert {:error, :not_configured} = Session.token(session)
  end

  test "start_link refuses settings that are not a function" do
    assert_raise ArgumentError, fn -> Session.start_link(settings: [email: "x"]) end
  end
end
