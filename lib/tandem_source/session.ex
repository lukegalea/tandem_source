defmodule TandemSource.Session do
  @moduledoc """
  The one place a Tandem login happens and the one place its token is held.

  Start it under your own supervisor with a `:settings` function. Every call to
  `token/1` asks for a bearer. A `GenServer` serialises the asks, so concurrent
  callers share one login instead of each starting their own. The token is
  replaced by logging in again when it has under five minutes left.

      children = [
        {TandemSource.Session,
         settings: fn ->
           [email: System.get_env("TANDEM_EMAIL"), password: System.get_env("TANDEM_PASSWORD")]
         end}
      ]

  `:settings` is called on **every** ask, never at start, so a credential can be
  rotated without a restart and nothing is read at compile time. It returns:

    * `:email`, `:password` (required; either missing or empty answers
      `{:error, :not_configured}` and nothing is sent)
    * `:cooldown_s` (default 900), the time after a failed login during which every
      ask answers `{:error, :login_cooling_down}` without sending anything. A wrong
      password or a changed flow therefore costs one failed login, not one per tick
    * `:req_options`, merged into every request (tests pass `plug: {Req.Test, ...}`)

  The token lives in this process's state only. It is never logged, never
  persisted and never part of an error.
  """

  use GenServer

  alias TandemSource.Login

  @refresh_margin_s 300
  @default_cooldown_s 900

  @type token :: %{access_token: String.t(), pumper_id: String.t()}
  @type settings :: keyword()

  @doc """
  Starts the session.

  Options: `:settings` (a zero-arity function returning the keyword list above;
  required) and `:name` (default `#{inspect(__MODULE__)}`).
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    settings = Keyword.fetch!(opts, :settings)

    unless is_function(settings, 0),
      do: raise(ArgumentError, ":settings must be a zero-arity function")

    GenServer.start_link(__MODULE__, settings, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc false
  def child_spec(opts) do
    %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}
  end

  @doc "A bearer and the pumper id, logging in first when none is held."
  @spec token(GenServer.server()) ::
          {:ok, token()} | {:error, :not_configured | :login_cooling_down | Login.error()}
  def token(server \\ __MODULE__), do: GenServer.call(server, :token, 120_000)

  @doc "Forgets the held token and any cool-down. For tests and for an operator."
  @spec reset(GenServer.server()) :: :ok
  def reset(server \\ __MODULE__), do: GenServer.call(server, :reset)

  @doc "The settings the session would use right now."
  @spec settings(GenServer.server()) :: settings()
  def settings(server \\ __MODULE__), do: GenServer.call(server, :settings)

  @impl GenServer
  def init(settings), do: {:ok, %{settings: settings, session: nil, failed_at: nil}}

  @impl GenServer
  def handle_call(:reset, _from, state),
    do: {:reply, :ok, %{state | session: nil, failed_at: nil}}

  def handle_call(:settings, _from, state), do: {:reply, state.settings.(), state}

  def handle_call(:token, _from, state) do
    settings = state.settings.()

    cond do
      not configured?(settings) ->
        {:reply, {:error, :not_configured}, state}

      fresh?(state.session) ->
        {:reply, {:ok, reply(state.session)}, state}

      cooling_down?(state.failed_at, settings) ->
        {:reply, {:error, :login_cooling_down}, state}

      true ->
        login(settings, state)
    end
  end

  defp login(settings, state) do
    credentials = %{
      email: Keyword.fetch!(settings, :email),
      password: Keyword.fetch!(settings, :password),
      req_options: Keyword.get(settings, :req_options, [])
    }

    case Login.run(credentials) do
      {:ok, session} ->
        {:reply, {:ok, reply(session)}, %{state | session: session, failed_at: nil}}

      {:error, _reason} = error ->
        {:reply, error, %{state | session: nil, failed_at: System.monotonic_time(:second)}}
    end
  end

  defp configured?(settings), do: present?(settings[:email]) and present?(settings[:password])

  defp present?(value), do: is_binary(value) and value != ""

  defp fresh?(nil), do: false

  defp fresh?(%{expires_at: expires_at}),
    do: DateTime.diff(expires_at, DateTime.utc_now()) > @refresh_margin_s

  defp cooling_down?(nil, _settings), do: false

  defp cooling_down?(failed_at, settings) do
    cooldown = Keyword.get(settings, :cooldown_s, @default_cooldown_s)
    System.monotonic_time(:second) - failed_at < cooldown
  end

  defp reply(%{access_token: access_token, pumper_id: pumper_id}),
    do: %{access_token: access_token, pumper_id: pumper_id}
end
