.PHONY: app dmg install run clean

app:
	@scripts/build-app.sh

dmg:
	@scripts/build-app.sh --dmg

install: app
	@pkill -x Vocally || true
	@rm -rf /Applications/Vocally.app
	@cp -R dist/Vocally.app /Applications/
	@echo "✓ Installed to /Applications/Vocally.app"
	@open /Applications/Vocally.app

run: app
	@pkill -x Vocally || true
	@open dist/Vocally.app

clean:
	@rm -rf .build dist
