{ config, pkgs, ... }:

{
  services.restic.backups = {
    localbackup = {
      paths = [ "/Users/test/Documents" ];
      exclude = [ "/Users/test/.cache" ];
      repository = "/mnt/backup-hdd";
      passwordFile = "/etc/nixos/secrets/restic-password";
      initialize = true;
      pruneOpts = [ "--keep-daily 7" ];
      user = "testuser";
    };

    manual = {
      paths = [ "/var/lib/foo" ];
      repository = "s3:example.com/mybucket";
      environmentFile = "/etc/nixos/secrets/restic-environment";
      timerConfig = null;
    };
  };

  test = ''
    plist=${config.out}/Library/LaunchDaemons/org.nixos.restic-backups-localbackup.plist
    test -f $plist
    echo "checking localbackup plist" >&2
    grep '<key>UserName</key>' $plist
    grep '<string>testuser</string>' $plist
    grep '<key>StartCalendarInterval</key>' $plist
    grep '<key>RESTIC_PASSWORD_FILE</key>' $plist
    grep '<key>LowPriorityIO</key>' $plist
    grep -E '<string>[^<]*:/usr/bin:/bin:/usr/sbin:/sbin</string>' $plist
    grep '<string>/Users/testuser/Library/Logs/restic-backups-localbackup.err.log</string>' $plist
    ! grep -q /var/log $plist

    script=$(grep -o '/nix/store/[a-z0-9]*-restic-backups-localbackup-start' $plist | head -1)
    echo "checking localbackup script $script" >&2
    grep 'restic cat config' $script
    grep 'restic init' $script
    grep 'restic backup .*--files-from=' $script
    grep 'restic unlock' $script
    grep 'restic forget --prune --keep-daily 7' $script
    grep 'Library/Caches/restic-backups-localbackup' $script

    manual=${config.out}/Library/LaunchDaemons/org.nixos.restic-backups-manual.plist
    test -f $manual
    echo "checking manual plist has no schedule and no UserName" >&2
    ! grep -q -e StartCalendarInterval -e StartInterval $manual
    ! grep -q UserName $manual
    grep '<string>/var/log/restic-backups-manual.err.log</string>' $manual

    manualscript=$(grep -o '/nix/store/[a-z0-9]*-restic-backups-manual-start' $manual | head -1)
    echo "checking manual script" >&2
    grep 'source /etc/nixos/secrets/restic-environment' $manualscript
    grep '<string>/var/cache/restic-backups-manual</string>' $manual
    grep '<string>s3:example.com/mybucket</string>' $manual

    echo "checking wrapper scripts in system path" >&2
    test -x ${config.out}/sw/bin/restic-localbackup
    test -x ${config.out}/sw/bin/restic-manual
  '';
}
