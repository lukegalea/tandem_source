defmodule TandemSource.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/lukegalea/tandem_source"

  def project do
    [
      app: :tandem_source,
      version: @version,
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      description:
        "A client and decoder for Tandem Source, the cloud that holds a Tandem t:slim X2 pump's data.",
      package: package(),
      source_url: @source_url,
      dialyzer: [plt_local_path: "_build/plts", plt_core_path: "_build/plts"],
      docs: [
        main: "readme",
        extras: ["README.md", "CHANGELOG.md", "NOTICE.md", "LICENSE"],
        source_ref: "v#{@version}"
      ]
    ]
  end

  def cli, do: [preferred_envs: [precommit: :test, check: :test]]

  def application do
    [extra_applications: [:logger, :crypto]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:req, "~> 0.5"},
      {:jose, "~> 1.11"},
      {:decimal, "~> 2.0 or ~> 3.0"},
      # Tooling and test doubles only: nothing here reaches a consumer.
      {:plug, "~> 1.16", only: :test},
      {:tz, "~> 0.28", only: :test},
      {:stream_data, "~> 1.1", only: [:dev, :test]},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.34", only: [:dev, :test], runtime: false}
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib mix.exs README.md CHANGELOG.md LICENSE NOTICE.md)
    ]
  end

  # `check` is the whole gate and is what CI runs, so a green `check` locally
  # is a green CI. `precommit` is the quick loop and rewrites rather than only
  # checks.
  defp aliases do
    [
      credo: "credo --strict",
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "credo --strict",
        "test"
      ],
      check: [
        "format --check-formatted",
        "compile --force --warnings-as-errors",
        "credo --strict",
        "test --max-cases 2",
        "cmd env MIX_ENV=dev mix dialyzer",
        "cmd env MIX_ENV=dev mix docs --warnings-as-errors"
      ]
    ]
  end
end
