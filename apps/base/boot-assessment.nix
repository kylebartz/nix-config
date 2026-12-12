# Safe automated boots (systemd-boot hosts). A new generation gets 3 boot attempts; a boot only
# marks it good once `dradis-health now` passes (route, gateway, DNS, display manager). If that
# doesn't happen within 10 minutes the watchdog reboots, using up a try; after 3 failed tries
# systemd-boot falls back to the previous generation by itself.
#
# Upstream does the rest: systemd-bless-boot-generator pulls in systemd-bless-boot.service, which
# needs boot-complete.target and then removes the entry's counter, but only when the booted entry
# still has one (LoaderBootCountPath is set). A proven generation is never assessed again, so the
# watchdog can't reboot-loop a known-good system (e.g. during a router or ISP outage).
{
  flake.modules.nixos.base = {
    config,
    lib,
    pkgs,
    ...
  }: let
    # set by systemd-boot only when the booted entry is still being counted
    countedBoot = "/sys/firmware/efi/efivars/LoaderBootCountPath-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f";
  in
    lib.mkIf config.boot.loader.systemd-boot.enable {
      boot.loader.systemd-boot.bootCounting = {
        enable = true;
        tries = 3;
      };

      systemd.services.dradis-boot-health = {
        description = "Mark this boot good once the machine is reachable";
        requiredBy = ["boot-complete.target"];
        before = ["boot-complete.target"];
        wants = ["network-online.target"];
        after = ["network-online.target" "display-manager.service"];
        path = [config.dradis.health pkgs.coreutils];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          for _ in $(seq 1 24); do
            if dradis-health now >/dev/null 2>&1; then
              echo "boot is healthy; marking it good"
              exit 0
            fi
            sleep 5
          done
          echo "boot still unhealthy after 2 minutes:"
          dradis-health now || true
          exit 1
        '';
      };

      systemd.timers.dradis-boot-watchdog = {
        description = "Reboot a new generation that never became healthy";
        wantedBy = ["timers.target"];
        timerConfig.OnBootSec = "10min";
      };
      systemd.services.dradis-boot-watchdog = {
        description = "Reboot if this counted boot never reached boot-complete.target";
        unitConfig.ConditionPathExists = countedBoot;
        path = [config.systemd.package];
        serviceConfig.Type = "oneshot";
        script = ''
          if systemctl -q is-active boot-complete.target; then
            echo "boot was marked good; nothing to do"
            exit 0
          fi
          echo "boot not marked good 10 minutes after boot; rebooting (this counts as a failed try)"
          if [ -n "''${DRADIS_WATCHDOG_DRY_RUN-}" ]; then
            echo "(dry run: not rebooting)"
            exit 0
          fi
          systemctl reboot
        '';
      };
    };
}
