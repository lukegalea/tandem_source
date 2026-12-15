defmodule TandemSource.CookieJarTest do
  use ExUnit.Case, async: true

  alias TandemSource.CookieJar

  test "a Domain cookie reaches the domain and its subdomains, never a sibling or a suffix" do
    jar =
      CookieJar.store(CookieJar.new(), "sso.example.test", ["a=1; Domain=.example.test; Path=/"])

    assert CookieJar.header(jar, "sso.example.test") == "a=1"
    assert CookieJar.header(jar, "api.example.test") == "a=1"
    assert CookieJar.header(jar, "example.test") == "a=1"
    assert CookieJar.header(jar, "evilexample.test") == nil
    assert CookieJar.header(jar, "example.test.evil.test") == nil
  end

  test "a cookie without Domain is host-only" do
    jar = CookieJar.store(CookieJar.new(), "sso.example.test", ["b=2; Path=/; HttpOnly"])

    assert CookieJar.header(jar, "sso.example.test") == "b=2"
    assert CookieJar.header(jar, "api.example.test") == nil
    assert CookieJar.header(jar, "example.test") == nil
  end

  test "a host-only cookie and a Domain cookie of the same name are different cookies" do
    jar =
      CookieJar.new()
      |> CookieJar.store("sso.example.test", ["n=host"])
      |> CookieJar.store("sso.example.test", ["n=shared; Domain=.example.test"])

    assert CookieJar.header(jar, "sso.example.test") == "n=host; n=shared"
    assert CookieJar.header(jar, "api.example.test") == "n=shared"
  end

  test "Max-Age=0 or an empty value removes a cookie; a later value replaces it" do
    jar = CookieJar.store(CookieJar.new(), "h.test", ["b=2"])

    assert jar |> CookieJar.store("h.test", ["b=; Max-Age=0"]) |> CookieJar.header("h.test") ==
             nil

    assert jar |> CookieJar.store("h.test", ["b="]) |> CookieJar.header("h.test") == nil
    assert jar |> CookieJar.store("h.test", ["b=3"]) |> CookieJar.header("h.test") == "b=3"
  end

  test "several cookies come out sorted and joined, and no cookie is nil" do
    assert CookieJar.header(CookieJar.new(), "h.test") == nil

    jar = CookieJar.store(CookieJar.new(), "h.test", ["z=1", "a=2", "m=3"])
    assert CookieJar.header(jar, "h.test") == "a=2; m=3; z=1"
  end

  test "host matching ignores case" do
    jar = CookieJar.store(CookieJar.new(), "SSO.Example.Test", ["a=1"])
    assert CookieJar.header(jar, "sso.example.test") == "a=1"
  end

  test "a malformed Set-Cookie is ignored, not raised" do
    jar = CookieJar.store(CookieJar.new(), "h.test", ["nonsense", "", ";;;", "ok=1"])
    assert CookieJar.header(jar, "h.test") == "ok=1"
  end
end
