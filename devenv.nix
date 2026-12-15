{ pkgs, lib, config, ... }:

let
  # OTP 27 and Elixir 1.20, the newest pairing CI runs. CI also runs the oldest
  # Elixir this package supports.
  beam = pkgs.beam.packages.erlang_27;
  stateDir = config.devenv.state;
in
{
  name = "tandem_source";

  languages.erlang = {
    enable = true;
    package = beam.erlang;
    lsp.enable = false;
  };

  languages.elixir = {
    enable = true;
    package = beam.elixir_1_20;
    lsp.enable = false;
  };

  packages = with pkgs; [
    git
  ];

  # devenv's Elixir module sets `packages` and git-hooks only -- it does NOT
  # manage MIX_HOME/HEX_HOME. Without these, mix and hex write into ~/.mix and
  # ~/.hex and silently leak state between projects.
  env = {
    MIX_HOME = "${stateDir}/mix";
    HEX_HOME = "${stateDir}/hex";
    # MIX_ENV is deliberately NOT set: each task selects its own.
  };

  # What CI runs, in one command. CI calls `mix check`; so does this.
  scripts.check = {
    description = "Run the full local quality gate (what CI runs)";
    exec = ''
      set -euo pipefail
      mix deps.get
      mix check
    '';
  };

  # pre-commit runs hooks in a minimal environment that does NOT inherit the
  # `env` block above, so the stock mix-format hook cannot find the
  # project-local HEX_HOME. Point it back at our state directory, and give it
  # its own build tree so the hook and the interactive toolchain never fight
  # over `_build/dev`.
  git-hooks.hooks.mix-format = {
    enable = true;
    files = "\\.(ex|exs)$";
    pass_filenames = true;
    entry = toString (pkgs.writeShellScript "mix-format-hook" ''
      export MIX_HOME="${stateDir}/mix"
      export HEX_HOME="${stateDir}/hex"
      export MIX_BUILD_ROOT="$PWD/_build/hook"
      exec ${config.languages.elixir.package}/bin/mix format "$@"
    '');
  };
}
