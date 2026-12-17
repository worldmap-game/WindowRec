#!/bin/bash
cd "$(dirname "$0")"
pkill -x WindowRec && sleep 1
bash build.sh > build.log 2>&1
code=$?
cat build.log
if [ $code -eq 0 ]; then
  # 署名方式を切り替えた最初の1回だけ、古い許可の記録を消す
  if [ ! -f .tcc-reset-done ] && grep -q "signed: WindowRec Local Signing" build.log; then
    tccutil reset ScreenCapture local.windowrec >/dev/null 2>&1
    tccutil reset AudioCapture local.windowrec >/dev/null 2>&1
    touch .tcc-reset-done
  fi
  open build/WindowRec.app
fi
