build:
	bash scripts/bundle.sh

# Remove any existing install first: cp -R into an existing bundle merges
# stale files (or nests the app) instead of replacing it.
install: build
	rm -rf /Applications/Pager.app
	cp -R .build/Pager.app /Applications/Pager.app

uninstall:
	rm -rf /Applications/Pager.app

zip: build
	cd .build && zip -ry Pager.zip Pager.app

# Development: build the bundle (ad-hoc signed) and (re)launch the daemon.
dev:
	bash scripts/bundle.sh --identity adhoc
	-killall pager 2>/dev/null
	open .build/Pager.app

dev-stop:
	-killall pager 2>/dev/null

.PHONY: build install uninstall zip dev dev-stop
