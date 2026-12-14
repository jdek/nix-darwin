# nix-darwin port of the NixOS `services.restic.backups` module
# (nixpkgs:nixos/modules/services/backup/restic.nix).
#
# The option interface is identical to upstream, with two documented
# deviations:
#
#   * `timerConfig` takes launchd scheduling attributes (`StartInterval`,
#     `StartCalendarInterval`) instead of systemd timer options.
#   * `inhibitsSleep` is implemented via `/usr/bin/caffeinate -s` instead of
#     systemd-inhibit.
{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.services.restic;

  launchdTypes = import ../launchd/types.nix {inherit config lib;};

  # launchd opens StandardOutPath/StandardErrorPath after dropping to
  # UserName, so a non-root job cannot create its logs in root-owned
  # /var/log and fails to spawn (EX_CONFIG) without running at all.
  logDir = backup: let
    home = config.users.users.${backup.user}.home or null;
  in
    if backup.user == "root"
    then "/var/log"
    else "${
      if home != null
      then home
      else "/Users/${backup.user}"
    }/Library/Logs";
in {
  meta.maintainers = [lib.maintainers.jdek or "jdek"];

  options.services.restic.backups = mkOption {
    description = ''
      Periodic backups to create with Restic, run as launchd daemons.

      This is a port of the NixOS module of the same name; see
      {manpage}`launchd.plist(5)` for the scheduling semantics of
      `timerConfig`.
    '';
    type = types.attrsOf (types.submodule ({name, ...}: {
      options = {
        passwordFile = mkOption {
          type = with types; nullOr str;
          default = null;
          description = ''
            Read the repository password from a file.
          '';
          example = "/etc/nixos/restic-password";
        };

        environmentFile = mkOption {
          type = with types; nullOr str;
          default = null;
          description = ''
            File containing the credentials to access the repository, in the
            format of an EnvironmentFile as described by
            {manpage}`systemd.exec(5)`. The file is sourced by a POSIX shell,
            so simple `KEY=VALUE` assignments work on both platforms.
          '';
        };

        rcloneOptions = mkOption {
          type = with types;
            nullOr (attrsOf (oneOf [
              str
              bool
            ]));
          default = null;
          description = ''
            Options to pass to rclone to control its behavior.
            See <https://rclone.org/docs/#options> for
            available options. When specifying option names, strip the
            leading `--`. To set a flag such as
            `--drive-use-trash`, which does not take a value,
            set the value to the Boolean `true`.
          '';
          example = {
            bwlimit = "10M";
            drive-use-trash = "true";
          };
        };

        rcloneConfig = mkOption {
          type = with types;
            nullOr (attrsOf (oneOf [
              str
              bool
            ]));
          default = null;
          description = ''
            Configuration for the rclone remote being used for backup.
            See the remote's specific options under rclone's docs at
            <https://rclone.org/docs/>. When specifying
            option names, use the "config" name specified in the docs.
            For example, to set `--b2-hard-delete` for a B2
            remote, use `hard_delete = true` in the
            attribute set.
            Warning: Secrets set in here will be world-readable in the Nix
            store! Consider using the `rcloneConfigFile`
            option instead to specify secret values separately. Note that
            options set here will override those set in the config file.
          '';
          example = {
            type = "b2";
            account = "xxx";
            key = "xxx";
            hard_delete = true;
          };
        };

        rcloneConfigFile = mkOption {
          type = with types; nullOr path;
          default = null;
          description = ''
            Path to the file containing rclone configuration. This file
            must contain configuration for the remote specified in this backup
            set and also must be readable by the user the backup runs as.
            Options set in `rcloneConfig` will override those set in this
            file.
          '';
        };

        inhibitsSleep = mkOption {
          default = false;
          type = types.bool;
          example = true;
          description = ''
            Prevents the system from sleeping while backing up (via
            {command}`caffeinate -s`).
          '';
        };

        repository = mkOption {
          type = with types; nullOr str;
          default = null;
          description = ''
            repository to backup to.
          '';
          example = "sftp:backup@192.168.1.100:/backups/${name}";
        };

        repositoryFile = mkOption {
          type = with types; nullOr path;
          default = null;
          description = ''
            Path to the file containing the repository location to backup to.
          '';
        };

        paths = mkOption {
          # This is nullable for parity with the NixOS module.
          type = types.nullOr (types.listOf types.str);
          default = [];
          description = ''
            Which paths to backup, in addition to ones specified via
            `dynamicFilesFrom`.  If null or an empty array and
            `dynamicFilesFrom` is also null, no backup command will be run.
             This can be used to create a prune-only job.
          '';
          example = [
            "/var/lib/postgresql"
            "/home/user/backup"
          ];
        };

        command = mkOption {
          type = types.listOf types.str;
          default = [];
          description = ''
            Command to pass to --stdin-from-command. If null or an empty array, and `paths`/`dynamicFilesFrom`
            are also null, no backup command will be run.
          '';
          example = [
            "sudo"
            "-u"
            "postgres"
            "pg_dumpall"
          ];
        };

        exclude = mkOption {
          type = types.listOf types.str;
          default = [];
          description = ''
            Patterns to exclude when backing up. See
            https://restic.readthedocs.io/en/latest/040_backup.html#excluding-files for
            details on syntax.
          '';
          example = [
            "/var/cache"
            "/home/*/.cache"
            ".git"
          ];
        };

        timerConfig = mkOption {
          type = types.nullOr (types.submodule {
            options = {
              StartInterval = mkOption {
                type = types.nullOr types.int;
                default = null;
                description = ''
                  Run the job every N seconds. If the system is asleep, the
                  job is started the next time the computer wakes up.
                '';
              };

              StartCalendarInterval = mkOption {
                type = types.nullOr launchdTypes.StartCalendarInterval;
                default = null;
                description = ''
                  Run the job on a calendar schedule, as a list of attrsets
                  with the keys `Minute`, `Hour`, `Day`, `Weekday` and
                  `Month`. Missing attributes are treated as wildcards, much
                  like {manpage}`crontab(5)`. Unlike cron, jobs missed while
                  the computer is asleep are coalesced and run on wake. See
                  {manpage}`launchd.plist(5)` for details.
                '';
                example = [{Hour = 2; Minute = 30;}];
              };
            };
          });
          default = {StartCalendarInterval = [{Hour = 3; Minute = 0;}];};
          description = ''
            When to run the backup. If null, the job is not scheduled and
            will only run when explicitly started, e.g. with
            `sudo launchctl kickstart -k system/org.nixos.restic-backups-<name>`.
          '';
          example = {
            StartCalendarInterval = [{Hour = 0; Minute = 5;}];
          };
        };

        user = mkOption {
          type = types.str;
          default = "root";
          description = ''
            As which user the backup should run. Note that access to
            TCC-protected folders (e.g. `~/Documents`) may require granting
            Full Disk Access to `restic` regardless of this setting.

            Logs go to `/var/log/restic-backups-<name>.{out,err}.log` when
            running as root, otherwise to the user's `~/Library/Logs`.
          '';
          example = "postgresql";
        };

        extraBackupArgs = mkOption {
          type = types.listOf types.str;
          default = [];
          description = ''
            Extra arguments passed to restic backup.
          '';
          example = [
            "--cleanup-cache"
            "--exclude-file=/etc/nixos/restic-ignore"
          ];
        };

        extraOptions = mkOption {
          type = types.listOf types.str;
          default = [];
          description = ''
            Extra extended options to be passed to the restic --option flag.
          '';
          example = [
            "sftp.command='ssh backup@192.168.1.100 -i /home/user/.ssh/id_rsa -s sftp'"
          ];
        };

        initialize = mkOption {
          type = types.bool;
          default = false;
          description = ''
            Create the repository if it doesn't exist.
          '';
        };

        pruneOpts = mkOption {
          type = types.listOf types.str;
          default = [];
          description = ''
            A list of options (--keep-\* et al.) for 'restic forget
            --prune', to automatically prune old snapshots.  The
            'forget' command is run *after* the 'backup' command, so
            keep that in mind when constructing the --keep-\* options.
          '';
          example = [
            "--keep-daily 7"
            "--keep-weekly 5"
            "--keep-monthly 12"
            "--keep-yearly 75"
          ];
        };

        runCheck = mkOption {
          type = types.bool;
          default = builtins.length config.services.restic.backups.${name}.checkOpts > 0;
          defaultText = literalExpression "builtins.length config.services.restic.backups.${name}.checkOpts > 0";
          description = "Whether to run the `check` command with the provided `checkOpts` options.";
          example = true;
        };

        checkOpts = mkOption {
          type = types.listOf types.str;
          default = [];
          description = ''
            A list of options for 'restic check'.
          '';
          example = [
            "--with-cache"
          ];
        };

        dynamicFilesFrom = mkOption {
          type = with types; nullOr str;
          default = null;
          description = ''
            A script that produces a list of files to back up.  The
            results of this command are given to the '--files-from'
            option. The result is merged with paths specified via `paths`.
          '';
          example = "find /home/matt/git -type d -name .git";
        };

        backupPrepareCommand = mkOption {
          type = with types; nullOr str;
          default = null;
          description = ''
            A script that must run before starting the backup process.
          '';
        };

        backupCleanupCommand = mkOption {
          type = with types; nullOr str;
          default = null;
          description = ''
            A script that must run after finishing the backup process.
          '';
        };

        package = mkPackageOption pkgs "restic" {};

        createWrapper = mkOption {
          type = types.bool;
          default = true;
          description = ''
            Whether to generate and add a script to the system path, that has the same environment variables set
            as the launchd daemon. This can be used to e.g. mount snapshots or perform other operations, without
            having to manually specify most options.
          '';
        };

        progressFps = mkOption {
          type = with types; nullOr numbers.nonnegative;
          default = null;
          description = ''
            Controls the frequency of progress reporting.
          '';
          example = 0.1;
        };
      };
    }));
    default = {};
    example = {
      localbackup = {
        paths = ["/home"];
        exclude = ["/home/*/.cache"];
        repository = "/mnt/backup-hdd";
        passwordFile = "/etc/nixos/secrets/restic-password";
        initialize = true;
      };
      remotebackup = {
        paths = ["/home"];
        repository = "sftp:backup@host:/backups/home";
        passwordFile = "/etc/nixos/secrets/restic-password";
        extraOptions = [
          "sftp.command='ssh backup@host -i /etc/nixos/secrets/backup-private-key -s sftp'"
        ];
        timerConfig = {
          StartCalendarInterval = [{Hour = 0; Minute = 5;}];
        };
      };
      commandbackup = {
        command = [
          "''${lib.getExe pkgs.sudo}"
          "-u postgres"
          "''${pkgs.postgresql}/bin/pg_dumpall"
        ];
        extraBackupArgs = ["--tag database"];
        repository = "s3:example.com/mybucket";
        passwordFile = "/etc/nixos/secrets/restic-password";
        environmentFile = "/etc/nixos/secrets/restic-environment";
        pruneOpts = [
          "--keep-daily 14"
          "--keep-weekly 4"
          "--keep-monthly 2"
          "--group-by tags"
        ];
      };
    };
  };

  config = mkIf (cfg.backups != {}) {
    assertions = flatten (mapAttrsToList (name: backup: [
      {
        assertion =
          ((backup.repository == null) != (backup.repositoryFile == null))
          || (backup.environmentFile != null);
        message = "services.restic.backups.${name}: exactly one of repository, repositoryFile or environmentFile should be set";
      }
      {
        assertion = let
          fileBackup = (backup.paths != null && backup.paths != []) || backup.dynamicFilesFrom != null;
          commandBackup = backup.command != [];
        in
          !(fileBackup && commandBackup);
        message = "services.restic.backups.${name}: cannot do both a command backup and a file backup at the same time.";
      }
      {
        assertion = (backup.passwordFile != null) || (backup.environmentFile != null);
        message = "services.restic.backups.${name}: passwordFile or environmentFile must be set";
      }
    ]) cfg.backups);

    launchd.daemons = mapAttrs' (name: backup: let
      extraOptions = concatMapStrings (arg: " -o ${arg}") backup.extraOptions;
      resticCmd = "${optionalString backup.inhibitsSleep "/usr/bin/caffeinate -s "}${getExe backup.package}${extraOptions}";
      excludeFlags = optional (backup.exclude != []) "--exclude-file=${pkgs.writeText "exclude-patterns" (concatStringsSep "\n" backup.exclude)}";
      fileBackup = (backup.dynamicFilesFrom != null) || (backup.paths != null && backup.paths != []);
      commandBackup = backup.command != [];
      doBackup = fileBackup || commandBackup;
      # Helper functions for rclone remotes
      rcloneRemoteName = builtins.elemAt (splitString ":" backup.repository) 1;
      rcloneAttrToOpt = v: "RCLONE_" + toUpper (replaceStrings ["-"] ["_"] v);
      rcloneAttrToConf = v: "RCLONE_CONFIG_" + toUpper (rcloneRemoteName + "_" + v);
      toRcloneVal = v:
        if isBool v
        then boolToString v
        else v;
      jobEnv =
        {
          # Non-root jobs cannot create directories under /var/cache; their
          # cache dir is set to $HOME/Library/Caches in the script instead.
          RESTIC_CACHE_DIR =
            if backup.user == "root"
            then "/var/cache/restic-backups-${name}"
            else null;
          RESTIC_PASSWORD_FILE = backup.passwordFile;
          RESTIC_REPOSITORY = backup.repository;
          RESTIC_REPOSITORY_FILE = backup.repositoryFile;
          RESTIC_PROGRESS_FPS =
            if backup.progressFps != null
            then toString backup.progressFps
            else null;
        }
        // optionalAttrs (backup.rcloneOptions != null) (
          mapAttrs' (n: v: nameValuePair (rcloneAttrToOpt n) (toRcloneVal v)) backup.rcloneOptions
        )
        // optionalAttrs (backup.rcloneConfigFile != null) {
          RCLONE_CONFIG = backup.rcloneConfigFile;
        }
        // optionalAttrs (backup.rcloneConfig != null) (
          mapAttrs' (n: v: nameValuePair (rcloneAttrToConf n) (toRcloneVal v)) backup.rcloneConfig
        );
      environment = mapAttrs (_: toString) (filterAttrs (_: v: v != null) jobEnv);
    in
      nameValuePair "restic-backups-${name}" {
        # launchd jobs get no default PATH beyond what is set here; the
        # script and user hooks need the base system tools (install,
        # mktemp, cat, rm). Use macOS's own: BSD `mktemp -t` semantics.
        path = [backup.package pkgs.openssh "/usr/bin" "/bin" "/usr/sbin" "/sbin"];
        inherit environment;
        script = ''
          set -euo pipefail

          ${optionalString (backup.environmentFile != null) ''
            set -a
            source ${escapeShellArg backup.environmentFile}
            set +a
          ''}

          ${optionalString (backup.user != "root") ''
            export RESTIC_CACHE_DIR="''${RESTIC_CACHE_DIR:-$HOME/Library/Caches/restic-backups-${name}}"
          ''}
          install -d -m 700 "$RESTIC_CACHE_DIR"

          ${optionalString fileBackup ''
            filesFrom=$(mktemp -t restic-backups-${name})
            trap 'rm -f "$filesFrom"' EXIT
          ''}

          ${optionalString (backup.backupPrepareCommand != null) ''
            ${pkgs.writeScript "backupPrepareCommand" backup.backupPrepareCommand}
          ''}

          ${optionalString backup.initialize ''
            ${resticCmd} cat config > /dev/null || ${resticCmd} init
          ''}

          ${optionalString (backup.paths != null && backup.paths != []) ''
            cat ${pkgs.writeText "staticPaths" (concatLines backup.paths)} >> "$filesFrom"
          ''}

          ${optionalString (backup.dynamicFilesFrom != null) ''
            ${pkgs.writeScript "dynamicFilesFromScript" backup.dynamicFilesFrom} >> "$filesFrom"
          ''}

          ${optionalString doBackup ''
            ${resticCmd} backup ${
            concatStringsSep " " (
              backup.extraBackupArgs
              ++ optionals fileBackup (excludeFlags ++ ["--files-from=$filesFrom"])
              ++ optionals commandBackup (["--stdin-from-command=true --"] ++ backup.command)
            )
          }
          ''}

          ${optionalString (builtins.length backup.pruneOpts > 0) ''
            ${resticCmd} unlock
            ${resticCmd} forget --prune ${concatStringsSep " " backup.pruneOpts}
          ''}

          ${optionalString backup.runCheck ''
            ${resticCmd} check ${concatStringsSep " " backup.checkOpts}
          ''}

          ${optionalString (backup.backupCleanupCommand != null) ''
            ${pkgs.writeScript "backupCleanupCommand" backup.backupCleanupCommand}
          ''}
        '';
        serviceConfig =
          {
            LowPriorityIO = true;
            Nice = 10;
            ProcessType = "Background";
            StandardOutPath = "${logDir backup}/restic-backups-${name}.out.log";
            StandardErrorPath = "${logDir backup}/restic-backups-${name}.err.log";
          }
          // optionalAttrs (backup.user != "root") {UserName = backup.user;}
          // optionalAttrs (backup.timerConfig != null) (filterAttrs (_: v: v != null) backup.timerConfig);
      })
    cfg.backups;

    # generate wrapper scripts, as described in the createWrapper option
    environment.systemPackages = mapAttrsToList (name: backup: let
      extraOptions = concatMapStrings (arg: " -o ${arg}") backup.extraOptions;
      resticCmd = "${getExe backup.package}${extraOptions}";
      daemon = config.launchd.daemons."restic-backups-${name}";
    in
      pkgs.writeShellScriptBin "restic-${name}" ''
        set -a  # automatically export variables
        ${optionalString (backup.environmentFile != null) "source ${escapeShellArg backup.environmentFile}"}
        # set same environment variables as the launchd daemon
        ${pipe daemon.environment [
          (filterAttrs (n: v: v != null && n != "PATH"))
          (mapAttrs (_: v: "${v}"))
          toShellVars
        ]}
        ${optionalString (backup.user != "root") ''
          RESTIC_CACHE_DIR="''${RESTIC_CACHE_DIR:-$HOME/Library/Caches/restic-backups-${name}}"
        ''}
        PATH=${makeBinPath [backup.package pkgs.openssh]}:$PATH

        exec ${resticCmd} "$@"
      '')
    (filterAttrs (_: v: v.createWrapper) cfg.backups);
  };
}
