.PHONY: app dmg install run clean

app:
	@scripts/build-app.sh

dmg:
	@scripts/build-app.sh --dmg

install: app
	@pkill -x Vocally || true
	@rm -rf /Applications/Vocally.app
	@# Moved, not copied: a second copy left in dist/ shows up as a second Vocally in Spotlight and Launchpad.
	@mv dist/Vocally.app /Applications/
	@echo "✓ Installed to /Applications/Vocally.app"
	@open /Applications/Vocally.app

run: app
	@pkill -x Vocally || true
	@open dist/Vocally.app

clean:
	@rm -rf .build dist
