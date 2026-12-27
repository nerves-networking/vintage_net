# SPDX-FileCopyrightText: 2025 Jonatan Männchen
# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule VintageNet.GeneratorTest do
  use ExUnit.Case, async: true

  import Igniter.Test

  alias VintageNet.Generator

  @eth0 %{type: VintageNetEthernet, ipv4: %{method: :dhcp}}

  @nerves_new_config """
  import Config

  # Configure the network using vintage_net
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

  config :mdns_lite, hosts: [:hostname, "nerves"]
  """

  defp nerves_project(target_exs \\ "import Config\n", files \\ %{}) do
    test_project(files: Map.put(files, "config/target.exs", target_exs))
  end

  defp content(igniter, path) do
    igniter.rewrite |> Rewrite.source!(path) |> Rewrite.Source.get(:content)
  end

  defp vintage_net_env(igniter, path \\ "config/target.exs") do
    path |> Config.Reader.eval!(content(igniter, path)) |> Keyword.get(:vintage_net)
  end

  test "config_file/1" do
    assert Generator.config_file(nerves_project()) == "target.exs"
    assert Generator.config_file(test_project()) == "config.exs"
  end

  describe "add_base_config/1" do
    test "adds an empty interface list" do
      igniter = nerves_project() |> Generator.add_base_config() |> apply_igniter!()

      assert vintage_net_env(igniter) == [config: []]
      igniter |> Generator.add_base_config() |> assert_unchanged()
    end

    test "falls back to config.exs" do
      igniter = test_project() |> Generator.add_base_config() |> apply_igniter!()

      assert vintage_net_env(igniter, "config/config.exs") == [config: []]
    end

    test "keeps existing configuration" do
      nerves_project(@nerves_new_config) |> Generator.add_base_config() |> assert_unchanged()

      nerves_project("import Config\n\nconfig :vintage_net, default_config: []\n")
      |> Generator.add_base_config()
      |> assert_unchanged()

      nerves_project("import Config\n", %{
        "config/config.exs" => "import Config\n\nconfig :vintage_net, config: []\n"
      })
      |> Generator.add_base_config()
      |> assert_unchanged()
    end
  end

  describe "add_interface/3" do
    test "adds the interface with the type first" do
      nerves_project()
      |> Generator.add_interface("eth0", @eth0)
      |> assert_has_patch("config/target.exs", """
      + |config :vintage_net, config: [{"eth0", %{type: VintageNetEthernet, ipv4: %{method: :dhcp}}}]
      """)
    end

    test "appends in order and is idempotent" do
      igniter =
        nerves_project()
        |> Generator.add_base_config()
        |> Generator.add_interface("eth0", @eth0)
        |> Generator.add_interface("wlan0", %{type: VintageNetWiFi})
        |> apply_igniter!()

      assert vintage_net_env(igniter) == [
               config: [{"eth0", @eth0}, {"wlan0", %{type: VintageNetWiFi}}]
             ]

      igniter
      |> Generator.add_interface("eth0", @eth0)
      |> Generator.add_interface("wlan0", %{type: VintageNetWiFi})
      |> assert_unchanged()
    end

    test "doesn't change mix nerves.new projects" do
      nerves_project(@nerves_new_config)
      |> Generator.add_interface("eth0", %{type: VintageNetEthernet})
      |> Generator.add_interface("usb0", %{type: VintageNetDirect})
      |> assert_unchanged()
    end

    test "keeps other interfaces and keys" do
      igniter =
        nerves_project(@nerves_new_config)
        |> Generator.add_interface("wlan1", %{type: VintageNetWiFi})
        |> apply_igniter!()

      env = vintage_net_env(igniter)
      assert env[:regulatory_domain] == "00"
      assert Enum.map(env[:config], &elem(&1, 0)) == ["usb0", "eth0", "wlan0", "wlan1"]
    end

    test "works with the three argument form of config" do
      igniter =
        nerves_project("import Config\n\nconfig :vintage_net, :config, []\n")
        |> Generator.add_interface("eth0", @eth0)
        |> apply_igniter!()

      assert content(igniter, "config/target.exs") =~ "config :vintage_net, :config, [{\"eth0\""
    end

    test "writes maps with keys that aren't atoms" do
      igniter =
        nerves_project()
        |> Generator.add_interface("eth0", %{:type => VintageNetEthernet, "x" => 1})
        |> apply_igniter!()

      assert vintage_net_env(igniter) == [
               config: [{"eth0", %{:type => VintageNetEthernet, "x" => 1}}]
             ]
    end

    for {name, target_exs, files} <- [
          {"isn't a literal list", "config :vintage_net, config: interfaces()", %{}},
          {"has computed names", ~S|config :vintage_net, config: [{"eth#{0}", %{}}]|, %{}},
          {"is default_config", "config :vintage_net, default_config: []", %{}},
          {"isn't in the first config", ~S|config :vintage_net, regulatory_domain: "US"
              config :vintage_net, config: [{"wlan0", %{type: VintageNetWiFi}}]|, %{}},
          {"is in an if", ~S|if Mix.target() == :rpi4 do
                config :vintage_net, config: [{"wlan0", %{type: VintageNetWiFi}}]
              end|, %{}},
          {"is in config.exs", "",
           %{"config/config.exs" => "import Config\n\nconfig :vintage_net, config: []\n"}},
          {"is in runtime.exs", "",
           %{"config/runtime.exs" => "import Config\n\nconfig :vintage_net, config: []\n"}}
        ] do
      test "warns and writes nothing when the interface list #{name}" do
        igniter =
          nerves_project("import Config\n\n" <> unquote(target_exs), unquote(Macro.escape(files)))
          |> Generator.add_interface("eth0", @eth0)
          |> assert_unchanged()

        assert [warning] = igniter.warnings
        assert warning =~ ~S|{"eth0", %{type: VintageNetEthernet, ipv4: %{method: :dhcp}}}|
      end
    end
  end

  describe "add_regulatory_domain/3" do
    test "adds the regulatory domain" do
      igniter = nerves_project() |> Generator.add_regulatory_domain("SE") |> apply_igniter!()

      assert vintage_net_env(igniter) == [regulatory_domain: "SE"]
      igniter |> Generator.add_regulatory_domain("SE") |> assert_unchanged()
    end

    test "only replaces an existing regulatory domain when asked" do
      project = nerves_project(@nerves_new_config)

      project |> Generator.add_regulatory_domain("SE") |> assert_unchanged()

      project
      |> Generator.add_regulatory_domain("SE", overwrite?: true)
      |> assert_has_patch("config/target.exs", """
      - |  regulatory_domain: "00",
      + |  regulatory_domain: "SE",
      """)
    end

    test "leaves a regulatory domain that's set elsewhere alone" do
      project =
        nerves_project("import Config\n", %{
          "config/config.exs" =>
            "import Config\n\nconfig :vintage_net, regulatory_domain: \"US\"\n"
        })

      igniter = project |> Generator.add_regulatory_domain("00") |> assert_unchanged()
      assert igniter.warnings == []

      igniter =
        project |> Generator.add_regulatory_domain("SE", overwrite?: true) |> assert_unchanged()

      assert [warning] = igniter.warnings
      assert warning =~ "regulatory domain"
    end
  end
end
