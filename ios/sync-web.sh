#!/bin/sh
# 저장소 루트의 웹앱 파일을 iOS 앱 번들 폴더로 복사한다.
# index.html 등을 고친 뒤 이 스크립트를 돌리고 Xcode에서 다시 빌드하면 된다.
cd "$(dirname "$0")/.." || exit 1
cp index.html manifest.webmanifest icon-*.png apple-touch-icon.png ios/Study1471/web/
echo "웹 자산을 ios/Study1471/web/ 으로 복사했습니다."
