.PHONY: build test unit fixture

build:
	spin build

unit:
	@set -e; for test in test/*.rb; do \
		ruby -I. "$$test"; \
		spinel -I. -E "$$test"; \
	done

fixture:
	mkdir -p build/bin
	spinel $$(spin flags) test/fixtures/mount.rb -o build/bin/fixture
	spinel $$(spin flags) test/fixtures/writable.rb -o build/bin/writable

test: build unit fixture
	SPINEL_WORKERS=1 python3 test/integration.py
	SPINEL_WORKERS=3 python3 test/integration.py
	PATH="$$PWD/build/bin:$$PATH" sh test/mount.sh
