# SPDX-FileCopyrightText: 2025 Jonatan Männchen
# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
if Code.ensure_loaded?(Igniter) do
  defmodule VintageNet.Generator do
    @moduledoc """
    Igniter helpers for VintageNet

    `mix vintage_net.install` and the installers of the VintageNet technology
    libraries use these to write VintageNet's configuration. This module is
    only available when [Igniter](https://hex.pm/packages/igniter) is.

    The configuration goes in `config/target.exs` when the project has one and
    in `config/config.exs` otherwise. Nothing that's already configured is
    changed unless asked for, and nothing is written when `:vintage_net` is
    configured in a way that can't be edited safely. For example, when the
    interface list is computed, is inside an `if` or is set in more than one
    place. A warning says what to add manually then.
    """

    alias Igniter.Code.List, as: CodeList
    alias Igniter.Project.Config

    @files ["config.exs", "target.exs", "runtime.exs"]

    @doc """
    Return the name of the config file that VintageNet's configuration goes in

    The name is relative to the `config` directory.
    """
    @spec config_file(Igniter.t()) :: String.t()
    def config_file(igniter) do
      if Igniter.exists?(igniter, "config/target.exs"), do: "target.exs", else: "config.exs"
    end

    @doc """
    Add an empty network interface list if the project doesn't have a list
    """
    @spec add_base_config(Igniter.t()) :: Igniter.t()
    def add_base_config(igniter) do
      case existing(igniter, :config) do
        {:ok, nil} -> configure(igniter, :config, [])
        _ -> igniter
      end
    end

    @doc """
    Add a network interface if it's not already configured

    This appends `{ifname, config}` to the `:config` list of `:vintage_net`.
    `:type` is written first and the other keys follow in sorted order.

    ```elixir
    VintageNet.Generator.add_interface(igniter, "eth0", %{type: VintageNetEthernet, ipv4: %{method: :dhcp}})
    ```
    """
    @spec add_interface(Igniter.t(), VintageNet.ifname(), map()) :: Igniter.t()
    def add_interface(igniter, ifname, config) when is_binary(ifname) and is_map(config) do
      entry = entry(ifname, config)

      with {:ok, list} <- existing(igniter, :config),
           {:ok, ifnames} <- ifnames(list) do
        if ifname in ifnames do
          igniter
        else
          configure(igniter, :config, {:code, [entry]}, &CodeList.append_to_list(&1, entry))
        end
      else
        :error ->
          manual_warning(igniter, "add #{inspect(ifname)} to the network interfaces", entry)
      end
    end

    @doc """
    Set the WiFi regulatory domain if the project doesn't set one

    Options:

    * `:overwrite?` - set to `true` to replace a regulatory domain that's
      already configured. Defaults to `false`.
    """
    @spec add_regulatory_domain(Igniter.t(), String.t(), keyword()) :: Igniter.t()
    def add_regulatory_domain(igniter, regulatory_domain, opts \\ [])
        when is_binary(regulatory_domain) do
      overwrite? = opts[:overwrite?] == true

      case existing(igniter, :regulatory_domain) do
        {:ok, nil} ->
          configure(igniter, :regulatory_domain, regulatory_domain)

        {:ok, other} when overwrite? and other != regulatory_domain ->
          configure(igniter, :regulatory_domain, regulatory_domain)

        :error when overwrite? ->
          manual_warning(igniter, "set the regulatory domain", regulatory_domain)

        _ ->
          igniter
      end
    end

    defp configure(igniter, key, value, updater \\ nil) do
      opts = if updater, do: [updater: updater], else: []
      Config.configure(igniter, config_file(igniter), :vintage_net, [key], value, opts)
    end

    defp manual_warning(igniter, what, code) do
      Igniter.add_warning(igniter, """
      vintage_net: could not #{what} since `config :vintage_net` isn't
      one literal list in config/#{config_file(igniter)}. Please add this manually if needed:

          #{Sourceror.to_string(code)}
      """)
    end

    # Igniter edits the first top-level `config :vintage_net` in the config
    # file, so that's the only place that `key` may be set. Returns
    # `{:ok, quoted}` when it is, `{:ok, nil}` when nothing sets it and `:error`
    # when it's set anywhere else, since the two would override each other.
    defp existing(igniter, key) do
      keys = if key == :config, do: [:config, :default_config], else: [key]
      sets? = fn call -> call == :unknown or Enum.any?(keys, &Keyword.has_key?(call, &1)) end

      {first, others} =
        Enum.reduce(@files, {nil, []}, fn file, {first, others} ->
          {top, rest} = calls(igniter, file)

          if file == config_file(igniter),
            do: {List.first(top), others ++ Enum.drop(top, 1) ++ rest},
            else: {first, others ++ top ++ rest}
        end)

      cond do
        Enum.any?(others, sets?) -> :error
        first == nil or not sets?.(first) -> {:ok, nil}
        first == :unknown -> :error
        true -> Keyword.fetch(first, key)
      end
    end

    # The `config :vintage_net` calls in a config file: those at the top level
    # and the rest
    defp calls(igniter, file) do
      path = "config/#{file}"

      with true <- Igniter.exists?(igniter, path),
           igniter = Igniter.include_existing_file(igniter, path),
           {:ok, source} <- Rewrite.source(igniter.rewrite, path),
           {:ok, quoted} <- Code.string_to_quoted(Rewrite.Source.get(source, :content)) do
        top =
          case quoted do
            {:__block__, _, exprs} -> Enum.flat_map(exprs, &call/1)
            expr -> call(expr)
          end

        {_quoted, all} = Macro.prewalk(quoted, [], &{&1, call(&1) ++ &2})
        {top, all -- top}
      else
        _ -> {[], []}
      end
    end

    defp call({:config, _, [:vintage_net, opts]}) when is_list(opts) do
      if Keyword.keyword?(opts), do: [opts], else: [:unknown]
    end

    defp call({:config, _, [:vintage_net, key, value]}) when is_atom(key), do: [[{key, value}]]
    defp call({:config, _, [:vintage_net | _]}), do: [:unknown]
    defp call(_other), do: []

    # The interface names when all of them are plain strings
    defp ifnames(nil), do: {:ok, []}

    defp ifnames(list) when is_list(list) do
      ifnames = for {ifname, _config} when is_binary(ifname) <- list, do: ifname
      if length(ifnames) == length(list), do: {:ok, ifnames}, else: :error
    end

    defp ifnames(_not_a_list), do: :error

    # Built as source code and parsed with Sourceror so that it has the same
    # shape as code that's read from a config file. `=>` pairs have to come
    # before `key: value` ones.
    defp entry(ifname, config) do
      pairs =
        config
        |> Enum.sort_by(fn {key, _value} -> {is_atom(key), key != :type, key} end)
        |> Enum.map_join(", ", fn
          {key, value} when is_atom(key) -> Macro.inspect_atom(:key, key) <> " " <> code(value)
          {key, value} -> code(key) <> " => " <> code(value)
        end)

      Sourceror.parse_string!("{#{inspect(ifname)}, %{#{pairs}}}")
    end

    defp code(term), do: inspect(term, limit: :infinity, printable_limit: :infinity)
  end
end
