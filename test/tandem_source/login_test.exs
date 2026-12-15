defmodule TandemSource.LoginTest do
  use ExUnit.Case, async: false

  alias TandemSource.Login
  alias TandemSource.Test.FakeTandem

  setup {Req.Test, :set_req_test_to_shared}

  setup do
    {:ok, calls: FakeTandem.start()}
  end

  defp credentials,
    do: %{
      email: "patient@example.test",
      password: "pw-for-tests-only",
      req_options: [plug: {Req.Test, FakeTandem}]
    }

  test "the chain runs in order, and the redirect is read without being followed", %{calls: calls} do
    FakeTandem.stub()

    assert {:ok, %{access_token: "access-1", pumper_id: pumper_id, expires_at: expires_at}} =
             Login.run(credentials())

    assert pumper_id == FakeTandem.pumper_id()
    assert DateTime.diff(expires_at, DateTime.utc_now()) in 3_500..3_600

    assert calls |> FakeTandem.calls() |> Enum.map(&{&1.method, &1.host, &1.path}) == [
             {"GET", "sso.tandemdiabetes.com", "/"},
             {"POST", "tdcservices.tandemdiabetes.com", "/accounts/api/login"},
             {"GET", "tdcservices.tandemdiabetes.com", "/accounts/api/connect/authorize"},
             {"POST", "tdcservices.tandemdiabetes.com", "/accounts/api/connect/token"},
             {"GET", "tdcservices.tandemdiabetes.com",
              "/accounts/api/.well-known/openid-configuration/jwks"}
           ]
  end

  test "the PKCE verifier sent to the token endpoint hashes to the challenge sent to authorize",
       %{calls: calls} do
    FakeTandem.stub()
    assert {:ok, _} = Login.run(credentials())

    all = FakeTandem.calls(calls)
    authorize = Enum.find(all, &(&1.path == "/accounts/api/connect/authorize"))
    token = Enum.find(all, &(&1.path == "/accounts/api/connect/token"))

    assert authorize.query["code_challenge_method"] == "S256"
    assert authorize.query["response_type"] == "code"

    assert Base.url_encode64(:crypto.hash(:sha256, token.form["code_verifier"]), padding: false) ==
             authorize.query["code_challenge"]

    assert token.form["code"] == "auth-code-1"
    assert token.form["grant_type"] == "authorization_code"
  end

  test "each login uses a fresh verifier", %{calls: calls} do
    FakeTandem.stub()
    {:ok, _} = Login.run(credentials())
    {:ok, _} = Login.run(credentials())

    verifiers =
      for %{path: "/accounts/api/connect/token"} = c <- FakeTandem.calls(calls),
          do: c.form["code_verifier"]

    assert length(verifiers) == 2
    assert length(Enum.uniq(verifiers)) == 2
    assert Enum.all?(verifiers, &(byte_size(&1) >= 43))
  end

  test "cookies are carried to the right hosts and no others", %{calls: calls} do
    FakeTandem.stub()
    assert {:ok, _} = Login.run(credentials())

    all = FakeTandem.calls(calls)
    login_post = Enum.find(all, &(&1.path == "/accounts/api/login"))
    authorize = Enum.find(all, &(&1.path == "/accounts/api/connect/authorize"))
    token = Enum.find(all, &(&1.path == "/accounts/api/connect/token"))

    # Domain=.tandemdiabetes.com from the landing page reaches the subdomain
    assert login_post.cookie =~ "shared=s1"
    # a cookie host-only to sso.* never reaches tdcservices.*
    refute login_post.cookie =~ "sso_only"
    # the cookie the login POST set rides on the next two steps
    assert authorize.cookie =~ "login=l1"
    assert token.cookie =~ "login=l1"
  end

  test "the credentials are sent once, in the login body, and nowhere else", %{calls: calls} do
    FakeTandem.stub()
    {:ok, _} = Login.run(credentials())

    for call <- FakeTandem.calls(calls), call.path != "/accounts/api/login" do
      refute inspect(call) =~ "pw-for-tests-only"
    end
  end

  test "an id_token with a bad signature, an expired one, or another issuer is refused" do
    for mutation <- [:bad_signature, :expired, :wrong_issuer] do
      FakeTandem.stub(id_token: mutation)

      assert {:error, {:login_failed, :id_token}} = Login.run(credentials()),
             "accepted #{mutation}"
    end
  end

  test "a failed step is typed by step and status and carries nothing else" do
    FakeTandem.stub(login: {:status, 401, %{"detail" => "pw-for-tests-only is wrong"}})
    assert {:error, {:login_failed, :login_post, 401}} = Login.run(credentials())

    FakeTandem.stub(login: {:ok_body, %{"status" => "FAILURE"}})
    assert {:error, {:login_failed, :login_post}} = Login.run(credentials())
  end

  test "an error never contains the password, the email or a token" do
    FakeTandem.stub(login: {:status, 500, %{"echo" => "pw-for-tests-only patient@example.test"}})
    assert {:error, error} = Login.run(credentials())
    refute inspect(error) =~ "pw-for-tests-only"
    refute inspect(error) =~ "patient@example.test"
  end

  test "a connection that fails is a typed error, not an exception" do
    Req.Test.stub(FakeTandem, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)
    assert {:error, {:login_failed, :landing}} = Login.run(credentials())
  end
end
