set +e
./scripts/build-app.sh > b.log 2>&1; grep -E "error|warning:|Built" b.log | sort -u | head -40
[ -d build/JoyBridge.app ] || exit 0
cat > /tmp/win.swift <<'S'
import CoreGraphics
for w in CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as! [[String: Any]] where w["kCGWindowOwnerName"] as? String == "JoyBridge" && w["kCGWindowLayer"] as? Int == 0 {
  let b = w["kCGWindowBounds"] as! [String: Double]
  if b["Height"]! > 200, b["Width"]! > 500 { print(w["kCGWindowNumber"]!); break } }
S
swiftc -o /tmp/win /tmp/win.swift
cat > /tmp/ev.swift <<'S'
import CoreGraphics
import Foundation
let a = CommandLine.arguments, src = CGEventSource(stateID: .hidSystemState)
if a[1] == "click" { let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
  for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap); usleep(80000) } }
if a[1] == "drag" { let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!), q = CGPoint(x: Double(a[4])!, y: Double(a[5])!)
  func go(_ t: CGEventType, _ at: CGPoint) { CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: at, mouseButton: .left)!.post(tap: .cghidEventTap); usleep(25000) }
  go(.mouseMoved, p); go(.leftMouseDown, p); for i in 1...40 { let k = Double(i) / 40; go(.leftMouseDragged, CGPoint(x: p.x + (q.x - p.x) * k, y: p.y + (q.y - p.y) * k)) }; go(.leftMouseUp, q) }
if a[1] == "key" { for d in [true, false] { CGEvent(keyboardEventSource: src, virtualKey: UInt16(a[2])!, keyDown: d)!.post(tap: .cghidEventTap); usleep(50000) } }
if a[1] == "cmd" { for (code, down, f) in [(UInt16(55), true, CGEventFlags.maskCommand), (UInt16(a[2])!, true, .maskCommand), (UInt16(a[2])!, false, .maskCommand), (55, false, [])] { let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!; e.flags = f; e.post(tap: .cghidEventTap); usleep(60000) } }
if a[1] == "type" { for c in a[2].utf16 { for d in [true, false] { let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: d)!; var u = c; e.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u); e.post(tap: .cghidEventTap); usleep(30000) } } }
S
swiftc -o /tmp/ev /tmp/ev.swift
ui() { osascript -e "tell application \"System Events\" to tell process \"JoyBridge\" to $1" 2>&1 | cut -c1-400; }
snap() { screencapture -x -o -l $(/tmp/win) $1.png || screencapture -x $1.png; sips -Z ${W:-1100} $1.png >/dev/null; echo "IMG $1"; base64 -i $1.png | fold -w 4000; echo "END $1"; }
snapscreen() { screencapture -x $1.png; echo "IMG $1"; base64 -i $1.png | fold -w 4000; echo "END $1"; }
start() { args=(); for e in "$@"; do args+=(--env "$e"); done; open -n build/JoyBridge.app "${args[@]}"; sleep 5
  osascript -e 'tell application "System Events" to tell process "UserNotificationCenter" to click button "Allow" of window 1' >/dev/null 2>&1; sleep 1; }
film() { # name, frames; runs in the foreground
  id=$(/tmp/win); mkdir -p f; rm -f f/*; for i in $(seq -w 1 $2); do screencapture -x -o -t jpg -l $id f/$i.jpg; done; echo "filmed $(ls f | wc -l) frames"
  sips -Z 900 -s format jpeg -s formatOptions 60 f/*.jpg >/dev/null 2>&1; tar cf f.tar -C f .; echo "IMG $1"; base64 -i f.tar | fold -w 4000; echo "END $1"; }
filmscreen() { mkdir -p f; rm -f f/*; for i in $(seq -w 1 $2); do screencapture -x -t jpg -R0,31,1024,676 f/$i.jpg; done; echo "filmed $(ls f | wc -l) frames"
  sips -Z 900 -s format jpeg -s formatOptions 60 f/*.jpg >/dev/null 2>&1; tar cf f.tar -C f .; echo "IMG $1"; base64 -i f.tar | fold -w 4000; echo "END $1"; }
stop() { pkill -x JoyBridge; sleep 1; }
shot() { n=$1; shift; start "$@"; echo "$n $(ui 'get {position, size} of window 1') cpu $(ps -o %cpu= -p $(pgrep -x JoyBridge | head -1))"; snap $n; stop; }
defaults write com.apple.dock autohide -bool true; killall Dock; sleep 2
swift test 2>&1 | grep -E 'error|failed|Executed' | sort -u | tail -30
