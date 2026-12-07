.PHONY: all proto generate open test clean run

IPHONE = 00008160-0002238122700036
TEAM = Q6W6298W5W
APP = $(shell find $(HOME)/Library/Developer/Xcode/DerivedData -maxdepth 5 -path '*PiApp*/Build/Products/Debug-iphoneos/pi.app' 2>/dev/null | head -1)

all: generate

# Swift-Proto-Typen aus Proto/ neu erzeugen
proto:
	scripts/generate-proto.sh

# Xcode-Projekt aus project.yml erzeugen
generate:
	xcodegen

# Projekt in Xcode öffnen
open:
	open PiApp.xcodeproj

# Tests des Kerns (Packages/PiKit)
test:
	cd Packages/PiKit && swift test

# Auf dem iPhone bauen und installieren
run:
	xcodebuild build -project PiApp.xcodeproj -scheme PiApp \
	  -destination "id=$(IPHONE)" DEVELOPMENT_TEAM=$(TEAM) -allowProvisioningUpdates
	xcrun devicectl device install app --device $(IPHONE) $(APP)

clean:
	rm -rf PiApp.xcodeproj