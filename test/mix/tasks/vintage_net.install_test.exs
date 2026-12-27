# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.VintageNet.InstallTest do
  use ExUnit.Case, async: true

  import Igniter.Test

  alias Mix.Tasks.VintageNet.Install

  @nerves_new_config """
  import Config

  # Configure the network using vintage_net
  #
  # Update regulatory_domain to your 2-letter country code E.g., "US"
  #
  # See https://github.com/nerves-networking/vintage_net for more information
  config :vintage_net,
    regulatory_domain: "00",
    config: [
      {"usb0", %{type: VintageNetDirect}},
      {"eth0",
       %{
         type: VintageNetEthernet,
         ipv4: %{method: :dhcp}
       }},
      {"wlan0", %{type: VintageNetWiFi}}
    ]
  """

  defp nerves_project(target_exs \\ "import Config\n") do
    test_project(files: %{"config/target.exs" => target_exs})
  end

  defp target_exs(igniter) do
    igniter.rewrite |> Rewrite.source!("config/target.exs") |> Rewrite.Source.get(:content)
  end

  defp install(igniter, argv \\ []) do
    Igniter.compose_task(igniter, "vintage_net.install", argv)
  end

  test "adds the base config to config/target.exs in Nerves projects" do
    nerves_project()
    |> install()
    |> assert_has_patch("config/target.exs", """
    + |config :vintage_net, config: []
    """)
    |> assert_unchanged("config/config.exs")
    |> then(&assert &1.notices == [])
  end

  test "leaves the regulatory domain to vintage_net_wifi.install" do
    igniter = nerves_project() |> install()

    refute target_exs(igniter) =~ "regulatory_domain"
    refute Enum.any?(igniter.notices, &(&1 =~ "regulatory"))

    info = Install.info([], nil)
    assert info.schema == []
  end

  test "falls back to config/config.exs with a notice" do
    igniter =
      test_project()
      |> install()
      |> assert_creates("config/config.exs", """
      import Config
      config :vintage_net, config: []
      """)
      |> refute_creates("config/target.exs")
      |> assert_has_notice(&(&1 =~ "config/target.exs was not found"))

    assert Enum.count(igniter.notices) == 1
  end

  test "is idempotent" do
    nerves_project()
    |> install()
    |> apply_igniter!()
    |> install()
    |> assert_unchanged()

    test_project()
    |> install()
    |> apply_igniter!()
    |> install()
    |> assert_unchanged()
  end

  test "keeps existing config" do
    igniter = nerves_project(@nerves_new_config) |> install() |> assert_unchanged()

    assert igniter.notices == []
  end

  test "adds the interface list when only the regulatory domain is configured" do
    igniter =
      nerves_project("""
      import Config

      config :vintage_net, regulatory_domain: "SE"
      """)
      |> install()
      |> assert_has_patch("config/target.exs", """
      - |config :vintage_net, regulatory_domain: "SE"
      + |config :vintage_net, regulatory_domain: "SE", config: []
      """)

    assert igniter.notices == []
  end

  test "keeps an interface list that has no regulatory domain as it is" do
    igniter =
      nerves_project("""
      import Config

      config :vintage_net,
        config: [
          {"eth0", %{type: VintageNetEthernet, ipv4: %{method: :dhcp}}}
        ]
      """)
      |> install()
      |> assert_unchanged()

    assert igniter.notices == []
  end

  test "uses an existing config/config.exs when there's no config/target.exs" do
    test_project(
      files: %{"config/config.exs" => "import Config\n\nconfig :logger, level: :info\n"}
    )
    |> install()
    |> assert_has_patch("config/config.exs", """
    + |config :vintage_net, config: []
    """)
    |> refute_creates("config/target.exs")
  end
end
