# Count DirectSound activity in a headless run: how many buffers the game
# creates, and whether it ever starts one. A run with bufs > 0 and plays == 0
# means the game reached its sound engine but had nothing it wanted to play,
# so a silent dump is not a mixer bug.
#
# Usage:
#   gdb -batch -x tools/ds_probe.gdb --args ./daytona_recomp <game-dir>
set confirm off
set pagination off
set $bufs = 0
set $plays = 0
set $locks = 0

break d_CreateSoundBuffer
commands
  silent
  set $bufs = $bufs + 1
  continue
end

break b_Play
commands
  silent
  set $plays = $plays + 1
  continue
end

break b_Lock
commands
  silent
  set $locks = $locks + 1
  continue
end

run
printf "=== dsound probe: buffers=%d plays=%d locks=%d ===\n", $bufs, $plays, $locks
