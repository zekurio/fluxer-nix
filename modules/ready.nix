# A failed main process must not leave the unit stuck in ExecStartPost
# until TimeoutStartSec expires.
{ pkgs, lib }:
name: url:
pkgs.writeShellScript "${name}-ready" ''
  until ${lib.getExe pkgs.curl} --noproxy '*' -fs --max-time 2 -o /dev/null ${lib.escapeShellArg url}; do
    kill -0 "$MAINPID" 2>/dev/null || exit 1
    sleep 1
  done
''
