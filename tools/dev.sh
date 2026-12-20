#!/usr/bin/env bash
# Developer helper. It talks to the PhoneDive app on a USB phone through adb.
#   tools/dev.sh task "Open Chrome and search for the weather"   run a request as if it was spoken
#   tools/dev.sh say "no, the second one"                         speak to a running task (steer, answer, "stop")
#   tools/dev.sh dump                                             print the element table of the screen
#   tools/dev.sh set provider deepseek                            change a setting (provider, model, bridge, language)
#   tools/dev.sh log                                              follow the PhoneDive log
#   tools/dev.sh set pause_ms 1200                                silence that ends a sentence (Gemini speech-to-text)
#   tools/dev.sh set stt android                                  speech-to-text engine: gemini or android
#   tools/dev.sh set stt_pcm /data/user/0/app.phonedive/files/a.pcm test the speech-to-text with a 16 kHz mono PCM file
set -euo pipefail
q() { printf "'%s'" "${1//\'/\'\\\'\'}"; }
case "${1:-}" in
  task|say) adb shell "am broadcast -a app.phonedive.DEBUG --es $1 $(q "$2")" >/dev/null ;;
  dump) adb shell am broadcast -a app.phonedive.DEBUG --ez dump true >/dev/null; sleep 1; adb logcat -d -s PhoneDive | tail -80 ;;
  set) adb shell "am broadcast -a app.phonedive.DEBUG --es $2 $(q "$3")" >/dev/null ;;
  speak) adb shell am broadcast -a app.phonedive.DEBUG --ez speak "$2" >/dev/null ;;
  stop) adb shell am broadcast -a app.phonedive.DEBUG --ez stop true >/dev/null ;;
  session) adb shell am broadcast -a app.phonedive.DEBUG --es session "$2" >/dev/null ;;
  log) adb logcat -s PhoneDive ;;
  reverse) adb reverse tcp:8765 tcp:8765 ;;
  *) sed -n 2,11p "$0"; exit 1 ;;
esac
