{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.portmaster;
in
{
  meta.maintainers = [ ];

  options.services.portmaster = {
    enable = lib.mkEnableOption "Portmaster application firewall";

    package = lib.mkPackageOption pkgs "portmaster" { };

    dataDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/portmaster";
      description = ''
        Directory for Portmaster's runtime state: SQLite databases,
        downloaded intel/filter lists, and connection history.
      '';
    };

    logLevel = lib.mkOption {
      type = lib.types.enum [
        "trace"
        "debug"
        "info"
        "warning"
        "error"
        "critical"
      ];
      default = "info";
      description = "Log verbosity level for the Portmaster daemon.";
    };

    logToStdout = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether to write logs to stdout (captured by journald) rather than
        to files under {option}`logDir`.  Recommended on NixOS.
      '';
    };

    logDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/log/portmaster";
      description = ''
        Directory for log files when {option}`logToStdout` is false.
      '';
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to open TCP port 817 (Portmaster's local API) in the
        system firewall.  Only needed when accessing the web UI from
        another host; localhost access works without this.
      '';
    };

    extraFlags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "--print-stack-on-exit" ];
      description = "Additional flags passed to {command}`portmaster-core`.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        # Portmaster binds to 0.0.0.0:53 for DNS interception.
        # systemd-resolved's stub listener also binds :53 by default.
        assertion =
          !config.services.resolved.enable
          || lib.hasInfix "DNSStubListener=no" config.services.resolved.extraConfig;
        message = ''
          services.portmaster: Portmaster binds to port 53 for DNS interception,
          which conflicts with systemd-resolved's stub listener.
          Either disable systemd-resolved entirely:
            services.resolved.enable = false;
          Or disable only its stub listener:
            services.resolved.extraConfig = "DNSStubListener=no";
        '';
      }
    ];

    # Expose the portmaster-core binary on PATH for manual use.
    environment.systemPackages = [ cfg.package ];

    # nfnetlink_queue is required for Portmaster's nfqueue-based
    # packet interception on Linux.
    boot.kernelModules = [ "nfnetlink_queue" ];

    systemd.services.portmaster = {
      description = "Portmaster Application Firewall";
      documentation = [
        "https://docs.safing.io"
        "https://safing.io/portmaster"
      ];

      # Start before DNS resolution is available so Portmaster can take over.
      wantedBy = [ "multi-user.target" ];
      wants = [ "nss-lookup.target" ];
      before = [
        "nss-lookup.target"
        "network.target"
        "shutdown.target"
      ];
      after = [ "systemd-networkd.service" ];
      conflicts = [
        "shutdown.target"
        "firewalld.service"
      ];

      serviceConfig = {
        Type = "simple";

        ExecStart = lib.concatStringsSep " " (
          [
            (lib.getExe' cfg.package "portmaster-core")
            # Point to the Nix store path where the UI/asset zips live (read-only).
            "--bin-dir ${cfg.package}/lib/portmaster"
            "--data-dir ${cfg.dataDir}"
            "--log ${cfg.logLevel}"
          ]
          ++ lib.optional cfg.logToStdout "--log-stdout"
          ++ lib.optional (!cfg.logToStdout) "--log-dir ${cfg.logDir}"
          ++ cfg.extraFlags
        );

        # Attempt to restore iptables rules to a clean state on service stop.
        # The leading '-' causes systemd to ignore a non-zero exit code.
        ExecStopPost = "-${lib.getExe' cfg.package "portmaster-core"} --recover-iptables";

        Restart = "on-failure";
        RestartSec = 10;
        # Exit code 24 means "update applied, restart not needed immediately".
        RestartPreventExitStatus = 24;

        WorkingDirectory = cfg.dataDir;
        PIDFile = "${cfg.dataDir}/core-lock.pid";

        # ── Security hardening ───────────────────────────────────────────────
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        # Reserve 2 GiB of memory priority for Portmaster (not a hard limit).
        MemoryLow = "2G";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectControlGroups = true;
        ProtectHome = "read-only";
        ProtectKernelLogs = true;
        ProtectKernelTunables = true;
        # strict mode also protects /srv; the Nix store is already read-only.
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_NETLINK"
          "AF_INET"
          "AF_INET6"
        ];
        RestrictNamespaces = true;

        # ── Capabilities ─────────────────────────────────────────────────────
        # Keep this set minimal but complete (matches upstream packaging).
        AmbientCapabilities = [
          "CAP_BPF" # load eBPF programs for traffic interception
          "CAP_CHOWN"
          "CAP_DAC_OVERRIDE"
          "CAP_FOWNER"
          "CAP_FSETID"
          "CAP_KILL"
          "CAP_NET_ADMIN" # iptables / nfqueue
          "CAP_NET_BIND_SERVICE" # bind port 53 for DNS
          "CAP_NET_BROADCAST"
          "CAP_NET_RAW" # raw sockets
          "CAP_PERFMON" # eBPF perf events
          "CAP_SYS_MODULE" # load kernel modules
          "CAP_SYS_PTRACE" # inspect process memory maps
          "CAP_SYS_RESOURCE"
        ];
        CapabilityBoundingSet = [
          "CAP_BPF"
          "CAP_CHOWN"
          "CAP_DAC_OVERRIDE"
          "CAP_FOWNER"
          "CAP_FSETID"
          "CAP_KILL"
          "CAP_NET_ADMIN"
          "CAP_NET_BIND_SERVICE"
          "CAP_NET_BROADCAST"
          "CAP_NET_RAW"
          "CAP_PERFMON"
          "CAP_SYS_MODULE"
          "CAP_SYS_PTRACE"
          "CAP_SYS_RESOURCE"
        ];

        # ── State & log directories ───────────────────────────────────────────
        # systemd creates /var/lib/portmaster automatically with correct perms.
        StateDirectory = "portmaster";
      }
      # Create the log directory when writing to files rather than stdout.
      // lib.optionalAttrs (!cfg.logToStdout) { LogsDirectory = "portmaster"; };

      # Don't stop+start on nixos-rebuild switch; restart instead, to avoid
      # a window where no firewall is running (mirrors the Tailscale pattern).
      stopIfChanged = false;
    };

    # ── Firewall ───────────────────────────────────────────────────────────────
    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts = [ 817 ];
    };
  };
}
