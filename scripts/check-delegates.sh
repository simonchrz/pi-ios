#!/bin/sh
# Delegate-Methoden von UIKit, UserNotifications und VisionKit dürfen in der
# App nicht `async` sein. Für eine async-Variante ruft der von Swift erzeugte
# Objective-C-Thunk den Completion-Handler aus einem Task im Cooperative
# Pool auf; UIKit verlangt den Main Thread und bricht mit SIGABRT ab
# (Absturz beim Antippen einer Mitteilung, 09.12.). Stattdessen die Variante
# mit Completion-Handler nehmen und mit `NotificationRouter.runOnMain` auf
# den Main Thread bringen.
#
# Erkannt wird eine Methode, deren erster Parameter ein solches Framework-
# Objekt ist (`_ center: UNUserNotificationCenter`, `_ scene: UIScene`, …)
# und deren Signatur `async` enthält, auch über mehrere Zeilen.
set -eu
cd "$(dirname "$0")/.."
found=$(find App ShareExtension -name '*.swift' -print0 | xargs -0 perl -0777 -ne '
    while (/func\s+\w+\s*\(\s*_\s+\w+\s*:\s*(?:UI|UN|DataScanner)\w*[^{]*?\)\s*async\b/g) {
        my $line = 1 + (substr($_, 0, $-[0]) =~ tr/\n//);
        print "$ARGV:$line\n";
    }')
if [ -n "$found" ]; then
    echo "async-Delegate-Methoden gefunden (Completion-Handler-Variante nehmen, siehe scripts/check-delegates.sh):"
    echo "$found"
    exit 1
fi
echo "Delegate-Methoden: keine async-Varianten."
