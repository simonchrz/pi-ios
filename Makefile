.PHONY: all proto generate open test apptest lint clean run signing

# Gerät und Signing-Team stehen nicht im Repo, sondern in der ignorierten
# Makefile.local (Vorlage: Makefile.local.example).
-include Makefile.local

# Xcode 27.3 liegt als Xcode-beta neben dem Release-Xcode: ohne eigene
# Vorgabe nehmen make test und make run dieses, xcode-select bleibt, wie es ist.
XCODE_BETA := /Applications/Xcode-beta.app/Contents/Developer
ifneq ($(wildcard $(XCODE_BETA)),)
DEVELOPER_DIR ?= $(XCODE_BETA)
endif
ifdef DEVELOPER_DIR
export DEVELOPER_DIR
endif

all: generate

# Swift-Proto-Typen aus Proto/ neu erzeugen
proto:
	scripts/generate-proto.sh

# Xcode-Projekt aus project.yml erzeugen
generate: signing
	xcodegen

# TEAM aus Makefile.local in die ignorierte Config/Signing.local.xcconfig
# schreiben, damit auch Xcode selbst (Run-Knopf, Archive) signieren kann.
# Ohne TEAM passiert nichts; geschrieben wird nur bei einer Änderung.
signing:
ifneq ($(strip $(TEAM)),)
	@line='DEVELOPMENT_TEAM = $(TEAM)'; f=Config/Signing.local.xcconfig; \
	  test "$$(cat $$f 2>/dev/null)" = "$$line" || { echo "$$line" > $$f; echo "$$f geschrieben"; }
endif

# Projekt in Xcode öffnen
open:
	open PiApp.xcodeproj

# Tests des Kerns (Packages/PiKit)
test: lint
	cd Packages/PiKit && swift test

# Statische Prüfungen am App-Code (ohne Build): keine async-Delegate-Methoden
lint:
	scripts/check-delegates.sh

# Render-Tests der App (AppTests) im Simulator. SIMULATOR (UDID) in
# Makefile.local wählt ein Gerät, sonst das erste verfügbare iPhone.
apptest:
	@sim="$(SIMULATOR)"; test -n "$$sim" || sim=$$(xcrun simctl list devices available -j \
	  | python3 -c 'import json, sys; d = json.load(sys.stdin)["devices"]; print(next(x["udid"] for r in d.values() for x in r if x["name"].startswith("iPhone")))'); \
	xcodebuild test -project PiApp.xcodeproj -scheme PiApp -destination "id=$$sim" -only-testing:PiAppTests

# Auf dem iPhone bauen und installieren. Der Pfad der .app kommt aus den
# Build-Einstellungen und wird erst nach dem Build bestimmt: make expandiert
# ein Rezept vor dem ersten Befehl, ein $(shell find …) fände den alten Build.
run: signing
	@test -n "$(IPHONE)" -a -n "$(TEAM)" || { echo "IPHONE und TEAM in Makefile.local setzen (siehe Makefile.local.example)"; exit 1; }
	xcodebuild build -project PiApp.xcodeproj -scheme PiApp \
	  -destination "id=$(IPHONE)" DEVELOPMENT_TEAM=$(TEAM) -allowProvisioningUpdates
	app=$$(xcodebuild -showBuildSettings -project PiApp.xcodeproj -scheme PiApp \
	    -destination "id=$(IPHONE)" DEVELOPMENT_TEAM=$(TEAM) 2>/dev/null \
	  | awk '/^ *TARGET_BUILD_DIR = / { sub(/^[^=]*= /, ""); d = $$0 } /^ *WRAPPER_NAME = / { sub(/^[^=]*= /, ""); w = $$0 } END { print d "/" w }') \
	  && test -d "$$app" \
	  && xcrun devicectl device install app --device $(IPHONE) "$$app"

clean:
	rm -rf PiApp.xcodeproj