# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.Shoehorn.Install.Docs do
  @moduledoc false

  @spec short_doc() :: String.t()
  def short_doc() do
    "Installs shoehorn in your project."
  end

  @spec example() :: String.t()
  def example() do
    "mix igniter.install shoehorn"
  end

  @spec long_doc() :: String.t()
  def long_doc() do
    """
    #{short_doc()}

    Nerves 2 orders OTP application starts itself and doesn't use Shoehorn, so
    nothing is configured in projects that have a
    `config :nerves, application_sort: [...]`.

    ## Example

    ```bash
    #{example()}
    ```

    ## What it does

    Configures the list of OTP applications that Shoehorn starts first:

    ```elixir
    config :shoehorn, init: [:nerves_runtime, :nerves_pack]
    ```

    Only the ones of `:nerves_runtime` and `:nerves_pack` that are
    dependencies of the project are listed. The configuration is written to
    `config/target.exs` when that file exists and to `config/config.exs`
    otherwise. If the project already has an `:init` list, the missing
    applications are added to it and everything else is kept as is.

    Projects that don't call `&Nerves.Release.init/1` also need
    `&Shoehorn.Release.init/1` in their Mix release steps. See the README.

    ## Options

    * `--shoehorn-init` - An additional OTP application to add to Shoehorn's
      `:init` list. It can be passed more than once and it accepts a comma
      separated list: `--shoehorn-init my_early_app,my_other_app`
    """
  end
end

if Code.ensure_loaded?(Igniter) do
  defmodule Mix.Tasks.Shoehorn.Install do
    @shortdoc "#{__MODULE__.Docs.short_doc()}"

    @moduledoc __MODULE__.Docs.long_doc()

    use Igniter.Mix.Task

    alias Igniter.Code.Common
    alias Igniter.Project.Config
    alias Igniter.Project.Deps

    # Keep this in sync with the `config :shoehorn` line in nerves_bootstrap's
    # 1.x templates/new/config/target.exs
    @template_init_apps [:nerves_runtime, :nerves_pack]

    @impl Igniter.Mix.Task
    def info(_argv, _composing_task) do
      %Igniter.Mix.Task.Info{
        group: :shoehorn,
        example: __MODULE__.Docs.example(),
        schema: [shoehorn_init: :csv]
      }
    end

    @impl Igniter.Mix.Task
    def igniter(igniter) do
      case extra_init_apps(igniter) do
        {:error, invalid} ->
          Igniter.add_issue(igniter, """
          shoehorn: --shoehorn-init expects OTP application names like `my_app`. Got: #{inspect(invalid)}
          """)

        {:ok, extra_apps} ->
          if configured_in(igniter, :nerves, [:application_sort]) do
            Igniter.add_notice(igniter, """
            shoehorn: nothing was configured. This project orders OTP applications
            with `config :nerves, application_sort: [...]` (Nerves 2), which doesn't
            use Shoehorn.
            """)
          else
            configure_init(igniter, extra_apps)
          end
      end
    end

    # Application names are kept as strings and turned into code so that
    # arbitrary user input is never converted to atoms.
    defp extra_init_apps(igniter) do
      apps =
        igniter.args.options[:shoehorn_init]
        |> List.wrap()
        |> Enum.map(&(&1 |> String.trim() |> String.trim_leading(":")))
        |> Enum.reject(&(&1 == ""))
        |> Enum.uniq()

      case Enum.reject(apps, &(&1 =~ ~r/\A[a-z][a-z0-9_]*\z/)) do
        [] -> {:ok, apps}
        invalid -> {:error, invalid}
      end
    end

    defp configure_init(igniter, extra_apps) do
      template_apps =
        @template_init_apps
        |> Enum.filter(&Deps.has_dep?(igniter, &1))
        |> Enum.map(&Atom.to_string/1)

      apps = Enum.uniq(template_apps ++ extra_apps)
      existing = configured_in(igniter, :shoehorn, [:init])

      cond do
        apps == [] ->
          igniter

        existing ->
          configure_init_in(igniter, existing, apps)

        Igniter.exists?(igniter, "config/target.exs") ->
          configure_init_in(igniter, "target.exs", apps)

        true ->
          igniter
          |> configure_init_in("config.exs", apps)
          |> Igniter.add_notice("""
          shoehorn: no config/target.exs found, so the shoehorn configuration was
          written to config/config.exs.
          """)
      end
    end

    defp configure_init_in(igniter, file, apps) do
      new_list = Sourceror.parse_string!("[" <> Enum.map_join(apps, ", ", &":#{&1}") <> "]")

      Config.configure(igniter, file, :shoehorn, [:init], {:code, new_list},
        updater: &{:ok, add_to_init_list(&1, apps)}
      )
    end

    # Returns the first of config/target.exs and config/config.exs that
    # configures the key or nil.
    defp configured_in(igniter, app, path) do
      Enum.find(["target.exs", "config.exs"], fn file ->
        Igniter.exists?(igniter, Path.join("config", file)) and
          Config.configures_key?(igniter, file, app, path)
      end)
    end

    # Adds the missing applications to an existing list. Everything that's
    # already there keeps its position. Anything that isn't a literal list is
    # left alone.
    defp add_to_init_list(zipper, apps) do
      case Common.within(zipper, &add_to_literal_init_list(&1, apps)) do
        {:ok, zipper} -> zipper
        :error -> zipper
      end
    end

    defp add_to_literal_init_list(list, apps) do
      if Igniter.Code.List.list?(list) do
        Enum.reduce_while(apps, {:ok, list}, &add_app_while/2)
      else
        :error
      end
    end

    defp add_app_while(app, {:ok, list}) do
      case add_app(list, app) do
        {:ok, list} -> {:cont, {:ok, list}}
        :error -> {:halt, :error}
      end
    end

    defp add_app(list, app) do
      cond do
        Igniter.Code.List.find_list_item_index(list, &app?(&1, app)) -> {:ok, list}
        app == "nerves_runtime" -> Igniter.Code.List.prepend_to_list(list, app_code(app))
        true -> Igniter.Code.List.append_to_list(list, app_code(app))
      end
    end

    defp app_code(app), do: Sourceror.parse_string!(":" <> app)

    defp app?(zipper, app) do
      case zipper.node do
        {:__block__, _, [atom]} when is_atom(atom) -> Atom.to_string(atom) == app
        atom when is_atom(atom) -> Atom.to_string(atom) == app
        _ -> false
      end
    end
  end
else
  defmodule Mix.Tasks.Shoehorn.Install do
    @shortdoc "#{__MODULE__.Docs.short_doc()} | Install `igniter` to use"

    @moduledoc __MODULE__.Docs.long_doc()

    use Mix.Task

    @impl Mix.Task
    def run(_argv) do
      Mix.shell().error("""
      The task 'shoehorn.install' requires igniter. Please install igniter and try again.

      For more information, see: https://igniter.hexdocs.pm/readme.html#installation
      """)

      exit({:shutdown, 1})
    end
  end
end
