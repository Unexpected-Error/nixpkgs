{
  pkgs,
  lib,
  ...
}:
{
  name = "portmaster";

  meta = {
    maintainers = [ ];
  };

  nodes = {
    # A simple HTTP server that client connections can target.
    server = {
      networking.firewall.allowedTCPPorts = [ 80 ];
      services.caddy = {
        enable = true;
        virtualHosts."localhost".extraConfig = ''
          respond "Hello, world!"
        '';
      };
    };

    # A client node running Portmaster.
    client =
      { ... }:
      {
        imports = [ ];

        # Portmaster takes over port 53; disable resolved's stub listener.
        services.resolved.extraConfig = "DNSStubListener=no";

        services.portmaster.enable = true;

        # Ensure the nfnetlink_queue module is available.
        boot.kernelModules = [ "nfnetlink_queue" ];
      };
  };

  testScript = ''
    start_all()

    server.wait_for_unit("caddy.service")
    server.wait_for_open_port(80)

    # ── Portmaster service ───────────────────────────────────────────────────

    # Wait for the daemon to fully start; it may take a moment to load
    # eBPF programs and set up iptables chains.
    client.wait_for_unit("portmaster.service", timeout=120)
    client.succeed("systemctl is-active portmaster.service")

    # ── API reachability ─────────────────────────────────────────────────────

    # The daemon exposes a local REST/WebSocket API on port 817.
    client.wait_for_open_port(817, timeout=60)

    # Basic health check against the core info endpoint.
    client.succeed(
        "${pkgs.curl}/bin/curl --silent --fail --max-time 10 "
        "http://localhost:817/api/v1/core/info"
    )

    # ── DNS interception ─────────────────────────────────────────────────────

    # Portmaster binds to :53 to intercept and resolve DNS queries.
    client.succeed("ss -tlnp | grep -q ':53 '")

    # ── Binary metadata ──────────────────────────────────────────────────────

    # Verify that the version string was injected correctly at build time.
    output = client.succeed("portmaster-core version")
    assert "2.1.7" in output, f"unexpected version output: {output!r}"
  '';
}
